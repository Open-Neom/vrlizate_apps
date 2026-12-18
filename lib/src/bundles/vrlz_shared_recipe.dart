import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:vrlizate_world/vrlizate_world.dart' show VrlwBundleCodec;

import 'vrlz_stream_archive.dart';
import 'vrlz_world_manifest.dart';

/// The shared transport has tighter budgets than portable asset storage.
/// A publisher may retain a validated original when this exception occurs.
final class VrlzSharedBudgetException extends FormatException {
  const VrlzSharedBudgetException(super.message);
}

/// A content-addressed transfer representation of a portable VRLW or VRLZ.
///
/// VRSPLIT1 starts with a one-byte count and a table of SHA-256 + u32 LE
/// length pairs. The remaining bytes use VRSHARE1 without its magic. A set
/// high bit on a record replaces its final payload with a table index.
/// Successive references consume that object's bytes in order, restarting
/// only at an exact boundary. This groups geometry without extra HTTP calls.
final class VrlzSharedRecipe {
  VrlzSharedRecipe._(
    this._bytes,
    this._start,
    this._packedLength,
    this._holes,
    this._originalSha256,
    this.originalLength,
    this.objects,
  );

  static const signature = 'VRSPLIT1';
  static const maxObjects = 64;
  static const maxBytes = VrlzSharedWorldSource.maxBytes;
  static const _maxModel = VrlzSharedWorldSource.maxModelBytes;
  static const _maxModels =
      VrlzWorldManifest.maxWorlds * VrlwBundleCodec.maxResources;
  static const _maxRecords = VrlzSharedWorldSource.maxRecords;
  static const maxExpandedBytes = 64 * 1024 * 1024;

  final Uint8List _bytes;
  final int _start, _packedLength;
  final List<_Hole> _holes;
  final String _originalSha256;
  final int originalLength;
  final Map<String, int> objects;

  /// Checks the complete transfer plan before any object request is issued.
  /// The caller checks the recipe hash from the catalog before decoding.
  factory VrlzSharedRecipe.decode(
    Uint8List bytes, {
    required String originalSha256,
  }) {
    if (bytes.length > maxBytes) {
      throw const VrlzSharedBudgetException('Shared recipe exceeds budget.');
    }
    if (bytes.length < 45) {
      throw const FormatException('Invalid shared recipe size.');
    }
    final input = _Reader(Uint8List.fromList(bytes));
    if (ascii.decode(input.take(8)) != signature) {
      throw const FormatException('Unsupported shared recipe.');
    }
    final count = input.byte();
    if (count > maxObjects) {
      throw const VrlzSharedBudgetException('Too many shared objects.');
    }
    final sizes = <String, int>{};
    var budget = maxBytes;
    for (var i = 0; i < count; i++) {
      final key = input.hash();
      if (sizes.containsKey(key)) {
        throw const FormatException('Duplicate object.');
      }
      final size = input.size(budget);
      sizes[key] = size;
      budget -= size;
    }
    final keys = sizes.keys.toList(growable: false);
    final consumed = List.filled(count, 0);
    final start = input.position;
    if (input.hash() != originalSha256) {
      throw const FormatException('Shared recipe does not match original.');
    }
    final length = input.size(maxBytes);
    var remaining = length;
    var packLength = signature.length + input.data.length - start;
    var records = 0, models = 0, references = 0;
    var expandedBudget = maxExpandedBytes;
    final images = <String, int>{};
    final used = <String>{};
    final holes = <_Hole>[];
    while (input.position < input.data.length) {
      if (++records > _maxRecords) {
        throw const VrlzSharedBudgetException('Too many records.');
      }
      final record = input.position;
      final op = input.byte();
      final int size;
      String? image;
      switch (op & 0x7f) {
        case 0:
          size = input.size(remaining);
          remaining -= size;
        case 1:
          image = input.hash();
          if (images.containsKey(image)) {
            throw const FormatException('Repeated image definition.');
          }
          size = input.size(_maxModel);
          images[image] = size;
        case 2:
          if (++models > _maxModels) {
            throw const VrlzSharedBudgetException('Too many model records.');
          }
          final packed = input.size(_maxModel);
          if (packed > remaining) {
            throw const FormatException('Invalid model size.');
          }
          remaining -= packed;
          final expanded = input.size(_maxModel);
          expandedBudget -= expanded;
          if (expandedBudget < 0) {
            throw const VrlzSharedBudgetException('Excessive model expansion.');
          }
          input.take(32); // Digest of the exact original compressed model.
          final refs = input.size(256);
          references += refs;
          if (references > _maxRecords) {
            throw const VrlzSharedBudgetException(
              'Excessive image references.',
            );
          }
          var end = 0, residual = expanded;
          for (var i = 0; i < refs; i++) {
            final offset = input.u32();
            final key = input.hash();
            final n = images[key];
            if (n == null || offset < end || offset > expanded - n) {
              throw const FormatException('Invalid image range or key.');
            }
            used.add(key);
            end = offset + n;
            residual -= n;
          }
          if (residual < 1) {
            throw const FormatException('Empty model template.');
          }
          size = input.size(_maxModel);
        default:
          throw const FormatException('Invalid shared opcode.');
      }
      if ((op & 0x80) == 0) {
        final bytes = input.take(size);
        if (image != null && sha256.convert(bytes).toString() != image) {
          throw const FormatException('Inline image hash mismatch.');
        }
        continue;
      }
      final index = input.byte();
      if (index >= count) throw const FormatException('Invalid object index.');
      final key = keys[index];
      final limit = sizes[key]!;
      // Only geometry is grouped. Standalone resources consume one whole
      // object and each referenced image must request its declared digest.
      if ((op != 0x82 && size != limit) || (image != null && image != key)) {
        throw const FormatException('Inconsistent object reference.');
      }
      final offset = consumed[index] == limit ? 0 : consumed[index];
      packLength += size - 1;
      if (offset > limit - size) {
        throw const FormatException('Invalid object range.');
      }
      if (packLength > maxBytes) {
        throw const VrlzSharedBudgetException('Shared pack exceeds budget.');
      }
      consumed[index] = offset + size;
      input.data[record] &= 0x7f;
      holes.add(_Hole(input.position - 1, key, offset, size));
    }
    if (remaining != 0 ||
        used.length != images.length ||
        keys.indexed.any((pair) => consumed[pair.$1] != sizes[pair.$2])) {
      throw const FormatException('Incomplete shared recipe.');
    }
    return VrlzSharedRecipe._(
      input.data,
      start,
      packLength,
      holes,
      originalSha256,
      length,
      Map.unmodifiable(sizes),
    );
  }

  /// Rechecks even cached objects. The bounded VRSHARE1 decoder verifies
  /// images, compressed models and the exact portable SHA-256 on export.
  Future<Uint8List> restore(Map<String, Uint8List> objects) async {
    for (final entry in this.objects.entries) {
      final bytes = objects[entry.key];
      if (bytes == null ||
          bytes.length != entry.value ||
          sha256.convert(bytes).toString() != entry.key) {
        throw const FormatException('Missing or altered shared object.');
      }
    }
    final pack = Uint8List(_packedLength);
    final magic = ascii.encode(VrlzSharedWorldSource.signature);
    pack.setAll(0, magic);
    var dest = magic.length, src = _start;
    for (final hole in _holes) {
      final next = dest + hole.position - src;
      pack.setRange(dest, next, _bytes, src);
      dest = next + hole.size;
      pack.setRange(next, dest, objects[hole.key]!, hole.offset);
      src = hole.position + 1;
    }
    pack.setRange(dest, pack.length, _bytes, src);
    final source = VrlzSharedWorldSource.open(
      pack,
      expectedSha256: sha256.convert(pack).toString(),
      originalSha256: _originalSha256,
    );
    try {
      return await source.materialize();
    } finally {
      await source.close();
    }
  }
}

final class _Hole {
  const _Hole(this.position, this.key, this.offset, this.size);
  final String key;
  final int position, offset, size;
}

final class _Reader {
  _Reader(this.data);
  final Uint8List data;
  int position = 0;

  Uint8List take(int n) {
    if (position > data.length - n) {
      throw const FormatException('Truncated shared recipe.');
    }
    position += n;
    return Uint8List.sublistView(data, position - n, position);
  }

  int byte() => take(1)[0];
  int u32() => ByteData.sublistView(take(4)).getUint32(0, Endian.little);
  String hash() => Digest(take(32)).toString();
  int size(int max) {
    final n = u32();
    if (n < 1 || n > max) {
      throw const FormatException('Invalid shared segment size.');
    }
    return n;
  }
}
