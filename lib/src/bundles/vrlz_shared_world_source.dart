part of 'vrlz_stream_archive.dart';

/// A build-time storage transform, not an import format. Only mount a pack
/// whose hash is pinned in the application. Ordinary VRLZ/VRLW import and
/// validation are unchanged. Read ranges always refer to the original bytes.
final class VrlzSharedWorldSource implements VrlzRandomAccessSource {
  VrlzSharedWorldSource._(this.length, this._spans, this.originalSha256);

  static const signature = 'VRSHARE1';
  static const maxBytes = 32 * 1024 * 1024;
  static const maxRecords = 16384;
  static const maxModelBytes = 8 * 1024 * 1024;
  static const _cacheLimit = 2 * 1024 * 1024;

  /// The hash of the exact original file, including its ZIP metadata.
  final String originalSha256;
  final List<_Span> _spans;
  final _cache = <int, Uint8List>{};
  int _cachedBytes = 0;
  bool _closed = false;

  @override
  final int length;
  @override
  String get displayName => 'shared-worlds';
  @override
  bool get isClosed => _closed;

  factory VrlzSharedWorldSource.open(
    Uint8List data, {
    required String expectedSha256,
    required String originalSha256,
  }) {
    if (data.length > maxBytes || data.length < 44) {
      throw const FormatException('Invalid shared pack size.');
    }
    final bytes = Uint8List.fromList(data);
    if (crypto.sha256.convert(bytes).toString() != expectedSha256) {
      throw const FormatException('Shared pack hash mismatch.');
    }
    final input = _SharedInput(bytes);
    if (ascii.decode(input.take(8)) != signature ||
        input.hash() != originalSha256) {
      throw const FormatException('Shared pack version or source mismatch.');
    }
    final length = input.size(maxBytes);
    final dictionary = <String, Uint8List>{};
    final spans = <_Span>[];
    var pos = 0;
    var count = 0;
    var refs = 0;
    while (!input.done) {
      if (++count > maxRecords) {
        throw const FormatException('Too many shared records.');
      }
      final op = input.byte();
      if (op == 1) {
        final key = input.hash();
        final image = input.block(maxModelBytes);
        if (dictionary.containsKey(key) ||
            crypto.sha256.convert(image).toString() != key) {
          throw const FormatException('Invalid shared image.');
        }
        dictionary[key] = image;
      } else if (op == 0) {
        final bytes = input.block(length - pos);
        spans.add(_Span(pos, bytes.length, bytes, null));
        pos += bytes.length;
      } else if (op == 2) {
        final packed = input.size(math.min(maxModelBytes, length - pos));
        final expanded = input.size(maxModelBytes);
        final hash = input.hash();
        final n = input.size(256);
        refs += n;
        if (refs > maxRecords) {
          throw const FormatException('Too many image references.');
        }
        final inserts = <(int, Uint8List)>[];
        var end = 0, remaining = expanded;
        for (var i = 0; i < n; i++) {
          final offset = input.u32();
          final image = dictionary[input.hash()];
          if (image == null ||
              offset < end ||
              offset > expanded - image.length) {
            throw const FormatException('Invalid image position or key.');
          }
          inserts.add((offset, image));
          end = offset + image.length;
          remaining -= image.length;
        }
        if (remaining < 1) throw const FormatException('Empty model template.');
        final template = input.block(maxModelBytes);
        spans.add(
          _Span(
            pos,
            packed,
            null,
            _Model(template, remaining, inserts, hash, packed),
          ),
        );
        pos += packed;
      } else {
        throw const FormatException('Unknown shared record.');
      }
    }
    if (pos != length) throw const FormatException('Truncated shared pack.');
    return VrlzSharedWorldSource._(length, spans, originalSha256);
  }

  // Never send the complete backing asset or source state to a worker.
  static Future<List<Uint8List>> _decode(List<_Model> jobs) =>
      worker.run(() => [for (final model in jobs) model.restore()]);

  @override
  Future<Uint8List> readRange(int offset, int length) async {
    if (_closed) throw StateError('Shared source closed.');
    if (offset < 0 || length < 0 || offset > this.length - length) {
      throw RangeError('Invalid shared asset range.');
    }
    final output = Uint8List(length);
    if (length == 0) return output;
    final stop = offset + length;
    void copy(_Span span, Uint8List bytes) {
      final start = math.max(span.start, offset);
      output.setRange(
        start - offset,
        math.min(stop, span.start + span.length) - offset,
        bytes,
        start - span.start,
      );
    }

    var lo = 0, hi = _spans.length;
    while (lo < hi) {
      final mid = (lo + hi) >>> 1;
      if (_spans[mid].start + _spans[mid].length <= offset) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final missing = <_Span>[];
    for (var i = lo; i < _spans.length && _spans[i].start < stop; i++) {
      final span = _spans[i];
      final hit = span.literal ?? _cache.remove(span.start);
      if (hit == null) {
        missing.add(span);
        continue;
      }
      if (span.literal == null) _cache[span.start] = hit;
      copy(span, hit);
    }
    for (var start = 0; start < missing.length;) {
      final jobs = <_Model>[];
      var budget = 0;
      do {
        final model = missing[start + jobs.length].model!;
        jobs.add(model.detached());
        budget += model.expanded;
      } while (start + jobs.length < missing.length && budget < _cacheLimit);
      // Bound parallelism even on high-core devices. The two independent
      // workers return spans in source order and never share source state.
      final halves = jobs.length >= 4 && budget >= 192 * 1024;
      final mid = jobs.length ~/ 2;
      final decoded = halves
          ? (await Future.wait([
              _decode(jobs.sublist(0, mid)),
              _decode(jobs.sublist(mid)),
            ])).expand((group) => group)
          : await _decode(jobs);
      if (_closed) throw StateError('Shared source closed.');
      for (final data in decoded) {
        final span = missing[start++];
        copy(span, data);
        if (data.length > _cacheLimit) continue;
        _cachedBytes -= _cache.remove(span.start)?.length ?? 0;
        while (_cachedBytes + data.length > _cacheLimit) {
          _cachedBytes -= _cache.remove(_cache.keys.first)!.length;
        }
        _cache[span.start] = data;
        _cachedBytes += data.length;
      }
    }
    return output;
  }

  /// Only for explicit export or integrity checks. Normal playback uses ranges.
  Future<Uint8List> materialize() async {
    final data = await readRange(0, length);
    if (crypto.sha256.convert(data).toString() != originalSha256) {
      throw const FormatException('Restored package hash mismatch.');
    }
    return data;
  }

  @override
  Future<void> close() async {
    _closed = true;
    _cache.clear();
    _spans.clear();
    _cachedBytes = 0;
  }
}

final class _Span {
  const _Span(this.start, this.length, this.literal, this.model);
  final int start, length;
  final Uint8List? literal;
  final _Model? model;
}

final class _Model {
  const _Model(this.template, this.size, this.images, this.hash, this.packed);
  final Uint8List template;
  final int size, packed;
  final List<(int, Uint8List)> images;
  final String hash;
  int get expanded => images.fold<int>(size, (n, i) => n + i.$2.length);
  _Model detached() => _Model(
    Uint8List.fromList(template),
    size,
    [for (final (i, b) in images) (i, Uint8List.fromList(b))],
    hash,
    packed,
  );
  Uint8List restore() {
    final residual = VrlzStreamArchive._inflateBoundedToMemory(template, size);
    final bytes = Uint8List(expanded);
    var i = 0, j = 0;
    for (final (offset, image) in images) {
      bytes.setRange(i, offset, residual, j);
      j += offset - i;
      i = offset + image.length;
      bytes.setRange(offset, i, image);
    }
    bytes.setRange(i, bytes.length, residual, j);
    final result = Deflate(bytes).getBytes();
    if (result.length != packed ||
        crypto.sha256.convert(result).toString() != hash) {
      throw const FormatException('Shared model hash mismatch.');
    }
    return result;
  }
}

final class _SharedInput {
  _SharedInput(this.data);
  final Uint8List data;
  int cursor = 0;
  bool get done => cursor == data.length;
  Uint8List take(int n) {
    if (n < 0 || cursor > data.length - n) {
      throw const FormatException('Truncated shared record.');
    }
    cursor += n;
    return Uint8List.sublistView(data, cursor - n, cursor);
  }

  int byte() => take(1)[0];
  int u32() => ByteData.sublistView(take(4)).getUint32(0, Endian.little);
  String hash() => crypto.Digest(take(32)).toString();
  int size(int max) {
    final n = u32();
    if (n < 1 || n > max) {
      throw const FormatException('Invalid shared record length.');
    }
    return n;
  }

  Uint8List block(int max) => take(size(max));
}
