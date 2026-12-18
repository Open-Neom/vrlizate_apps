import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart' show Deflate;
import 'package:crypto/crypto.dart';
import 'package:vrlizate_world/vrlizate_world.dart';

import '../bundles/vrlz_shared_recipe.dart';
import '../bundles/vrlz_stream_archive.dart';
import '../bundles/vrlz_world_bundle.dart';
import '../bundles/vrz_bundle.dart';
import '../bundles/vrz_zip.dart';

/// Offline transform for developer-owned STORE .vrlz or standalone .vrlw.
/// The output is an internal, pinned app asset, never a substitute for a
/// portable package. Non-reproducible DEFLATE blocks remain verbatim.
abstract final class VrlzSharedWorldPacker {
  static Uint8List encode(Uint8List input) => _encode(input, null);

  /// Splits a portable input into a recipe and content-addressed objects.
  /// Keys are independent of the creator, package name and surrounding ZIP.
  static ({Uint8List recipe, Map<String, Uint8List> objects}) share(
    Uint8List input,
  ) {
    final pool = _Pool();
    final pack = _encode(input, pool);
    final recipe = pool.split(pack);
    // Apply the same structural and aggregate limits as the receiver.
    VrlzSharedRecipe.decode(
      recipe,
      originalSha256: sha256.convert(input).toString(),
    );
    return (recipe: recipe, objects: Map.unmodifiable(pool.objects));
  }

  static Uint8List _encode(Uint8List input, _Pool? pool) {
    const cap = VrlzSharedWorldSource.maxBytes;
    if (input.isEmpty || input.length > cap) {
      throw const FormatException('Invalid input size.');
    }
    final raw = VrlzWorldBundle.hasRawVrlwMagic(input);
    final files = raw
        ? null
        : readVrzZip(
            input,
            cap,
            maxEntries: 33,
            allowAdditionalFile: VrlzWorldBundle.isWorldFile,
          );
    final scene = files?['scene.glb'];
    final worlds = <Uint8List>[];
    if (scene != null) {
      // Verify the exact scene profile, file set, GLB and manifest digest.
      // Keep views into the original archive so its headers remain intact.
      VrzBundle.decode(input);
    } else if (files == null) {
      VrlzWorldBundle.fromRawVrlw(
        input,
        allowExtendedProfile: true,
      ).inspectBudgetMetrics();
      worlds.add(input);
    } else {
      VrlzWorldBundle.decode(input).inspectBudgetMetrics();
      worlds.addAll(
        files.entries
            .where((e) => e.key != 'manifest.json')
            .map((e) => e.value),
      );
      worlds.sort((a, b) => a.offsetInBytes.compareTo(b.offsetInBytes));
    }
    final output = BytesBuilder(copy: false);
    void number(int n) => output.add(
      (ByteData(4)..setUint32(0, n, Endian.little)).buffer.asUint8List(),
    );
    void block(Uint8List data) {
      number(data.length);
      output.add(data);
    }

    void literal(int from, int until) {
      if (from == until) return;
      output.addByte(0);
      block(Uint8List.sublistView(input, from, until));
    }

    output.add(ascii.encode(VrlzSharedWorldSource.signature));
    output.add(sha256.convert(input).bytes);
    number(input.length);
    final dictionary = <String>{};
    var cursor = 0;

    // A literal may also be a whole shared object. Everything between
    // objects (manifest, licenses, ZIP headers, small fragments) stays local.
    void detach(Uint8List data, {bool image = false}) {
      if (pool == null || (!image && data.length < _Pool.minBlock)) return;
      final offset = data.offsetInBytes - input.offsetInBytes;
      literal(cursor, offset);
      final record = output.length;
      cursor = offset + data.length;
      literal(offset, cursor);
      pool.add([_Payload(record, output.length, data)]);
    }

    // Uncompressed GLBs can be sliced directly. Their image slices have
    // the same hashes as the images of decoded models. An untextured scene
    // contributes its complete GLB, independent of the publisher's id.
    void detachGlb(Uint8List scene) {
      var start = 0;
      for (final image in _embeddedImages(scene)) {
        final offset = image.offsetInBytes - scene.offsetInBytes;
        if (offset < start) continue;
        detach(Uint8List.sublistView(scene, start, offset));
        detach(image, image: true);
        start = offset + image.length;
      }
      detach(Uint8List.sublistView(scene, start));
    }

    if (scene != null && pool != null) detachGlb(scene);
    for (final bytes in worlds) {
      final header = VrlwBundleCodec.parseHeader(
        Uint8List.sublistView(bytes, 0, VrlwBundleCodec.headerSize),
      );
      final index = VrlwBundleCodec.parseIndex(
        header,
        Uint8List.sublistView(
          bytes,
          VrlwBundleCodec.headerSize,
          header.payloadOffset,
        ),
      );
      final templates = <_Payload>[];
      for (final r in index.resources) {
        final glb = r.type == 'model.glb' && r.codec == 'deflate';
        if (!glb && pool == null) continue;
        final offset =
            bytes.offsetInBytes -
            input.offsetInBytes +
            header.payloadOffset +
            r.offset;
        final packed = Uint8List.sublistView(
          input,
          offset,
          offset + r.packedBytes,
        );
        if (r.type == 'model.glb' && r.codec == 'store') {
          detachGlb(packed);
          continue;
        }
        final model = glb
            ? VrlwBundleCodec.decodeResource(index, r, packed)
            : null;
        final images = model == null
            ? const <Uint8List>[]
            : _embeddedImages(model);
        if (model == null ||
            images.isEmpty ||
            sha256.convert(Deflate(model).getBytes()).toString() != r.sha256) {
          // Keep audio, standalone textures and opaque models byte-identical.
          detach(packed);
          continue;
        }
        if (pool != null) {
          pool.expandedBudget -= model.length;
          if (pool.expandedBudget < 0) {
            throw const VrlzSharedBudgetException('Excessive model expansion.');
          }
        }
        final template = BytesBuilder(copy: false);
        var last = 0;
        final refs = <(int, Digest)>[];
        for (final image in images) {
          final pos = image.offsetInBytes - model.offsetInBytes;
          if (pos < last) continue; // Two material slots can reuse a view.
          final digest = sha256.convert(image);
          if (dictionary.add(digest.toString())) {
            final record = output.length;
            output.addByte(1);
            output.add(digest.bytes);
            block(image);
            pool?.add([_Payload(record, output.length, image)]);
          }
          refs.add((pos, digest));
          template.add(Uint8List.sublistView(model, last, pos));
          last = pos + image.length;
        }
        template.add(Uint8List.sublistView(model, last));
        literal(cursor, offset);
        final record = output.length;
        output.addByte(2);
        number(packed.length);
        number(model.length);
        output.add(sha256.convert(packed).bytes);
        number(refs.length);
        for (final (start, hash) in refs) {
          number(start);
          output.add(hash.bytes);
        }
        final compressed = Deflate(template.takeBytes()).getBytes();
        block(compressed);
        if (pool != null) {
          templates.add(_Payload(record, output.length, compressed));
        }
        cursor = offset + packed.length;
      }
      // One geometry request per world, even across raw and wrapped versions.
      if (pool != null &&
          templates.fold(0, (n, p) => n + p.data.length) >= _Pool.minBlock) {
        pool.add(templates);
      }
    }
    literal(cursor, input.length);
    if (output.length > cap) {
      throw const VrlzSharedBudgetException('Shared output exceeds budget.');
    }
    return output.takeBytes();
  }

  // GLB structure and bounds have passed scene or world validation.
  static List<Uint8List> _embeddedImages(Uint8List glb) {
    final end = 20 + ByteData.sublistView(glb).getUint32(12, Endian.little);
    final doc =
        jsonDecode(utf8.decode(Uint8List.sublistView(glb, 20, end))) as Map;
    final images = doc['images'] as List?;
    if (images == null || images.isEmpty || images.length > 256) return [];
    final views = doc['bufferViews'] as List;
    final out = <Uint8List>[];
    for (final image in images) {
      final view = views[image['bufferView'] as int] as Map;
      final start = end + 8 + ((view['byteOffset'] as int?) ?? 0);
      out.add(
        Uint8List.sublistView(glb, start, start + (view['byteLength'] as int)),
      );
    }
    return out..sort((a, b) => a.offsetInBytes.compareTo(b.offsetInBytes));
  }
}

final class _Payload {
  const _Payload(this.record, this.end, this.data);
  final int record, end;
  final Uint8List data;
}

/// Maps only complete VRSHARE1 record payloads to external data. Extra
/// candidates remain inline once the per-package request limit is reached.
final class _Pool {
  static const minBlock = 4 * 1024;
  int expandedBudget = VrlzSharedRecipe.maxExpandedBytes;
  final objects = <String, Uint8List>{};
  final _indices = <Digest, int>{};
  final _slots = <(_Payload, int)>[];

  void add(List<_Payload> group) {
    final buffer = BytesBuilder(copy: false);
    for (final p in group) {
      buffer.add(p.data);
    }
    final bytes = buffer.takeBytes();
    final digest = sha256.convert(bytes);
    if (objects.length >= VrlzSharedRecipe.maxObjects &&
        !_indices.containsKey(digest)) {
      return;
    }
    final index = _indices.putIfAbsent(digest, () => objects.length);
    objects.putIfAbsent(digest.toString(), () => Uint8List.fromList(bytes));
    for (final p in group) {
      _slots.add((p, index));
    }
  }

  Uint8List split(Uint8List pack) {
    final out = BytesBuilder(copy: false)
      ..add(ascii.encode(VrlzSharedRecipe.signature))
      ..addByte(objects.length);
    for (final digest in _indices.keys) {
      final size = objects[digest.toString()]!.length;
      final field = ByteData(4)..setUint32(0, size, Endian.little);
      out
        ..add(digest.bytes)
        ..add(field.buffer.asUint8List());
    }
    _slots.sort((a, b) => a.$1.record.compareTo(b.$1.record));
    var start = VrlzSharedWorldSource.signature.length;
    for (final (payload, index) in _slots) {
      pack[payload.record] |= 0x80;
      out.add(
        Uint8List.sublistView(pack, start, payload.end - payload.data.length),
      );
      out.addByte(index);
      start = payload.end;
    }
    out.add(Uint8List.sublistView(pack, start));
    return out.takeBytes();
  }
}
