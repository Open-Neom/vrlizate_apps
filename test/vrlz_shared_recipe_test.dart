import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart' show Deflate;
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vrlizate_apps/vrlizate_apps.dart';
import 'package:vrlizate_apps/vrlizate_apps_shared_assets.dart';
import 'package:vrlizate_world/vrlizate_world.dart';

import 'support/vrlz_world_fixture.dart';
import 'support/vrz_fixture.dart';

String _hash(Uint8List bytes) => sha256.convert(bytes).toString();

({Uint8List raw, Uint8List bundle}) _fixture() {
  final rng = Random(1729);
  final pixels = List.generate(64 * 64 * 4, (_) => rng.nextInt(256));
  final f = worldFixture(
    changeWorld: (world) {
      world['resources'][1].addAll({
        'width': 64,
        'height': 64,
        'data': base64Encode(pixels),
      });
    },
  );
  return (
    raw: f.files['world_garden.vrlw']!,
    bundle: VrlzWorldBundle.encode(f.manifest, f.files),
  );
}

Uint8List _number(int n) =>
    (ByteData(4)..setUint32(0, n, Endian.little)).buffer.asUint8List();

/// Two model templates consume adjacent portions of one geometry object.
({Uint8List original, Uint8List recipe, Map<String, Uint8List> objects})
_models({int expanded = 4, int count = 2}) {
  final image = Uint8List.fromList([8, 9]);
  final template = Uint8List.fromList([7, 10]);
  final residual = Deflate(template).getBytes();
  final geometry = Uint8List.fromList([
    for (var i = 0; i < count; i++) ...residual,
  ]);
  final packed = Deflate(Uint8List.fromList([7, ...image, 10])).getBytes();
  final original = Uint8List.fromList([
    for (var i = 0; i < count; i++) ...packed,
  ]);
  final objects = {_hash(image): image, _hash(geometry): geometry};
  final bytes = BytesBuilder()
    ..add(ascii.encode(VrlzSharedRecipe.signature))
    ..addByte(objects.length);
  for (final data in objects.values) {
    bytes
      ..add(sha256.convert(data).bytes)
      ..add(_number(data.length));
  }
  bytes
    ..add(sha256.convert(original).bytes)
    ..add(_number(original.length))
    ..addByte(0x81)
    ..add(sha256.convert(image).bytes)
    ..add(_number(image.length))
    ..addByte(0);
  for (var i = 0; i < count; i++) {
    bytes
      ..addByte(0x82)
      ..add(_number(packed.length))
      ..add(_number(expanded))
      ..add(sha256.convert(packed).bytes)
      ..add(_number(1))
      ..add(_number(1))
      ..add(sha256.convert(image).bytes)
      ..add(_number(residual.length))
      ..addByte(1);
  }
  return (original: original, recipe: bytes.takeBytes(), objects: objects);
}

// A triangle with an embedded single RGB texel and a real UV0 binding.
Uint8List _texturedScene(Uint8List png) {
  const offset = 36 + 24;
  final binary = (offset + png.length + 3) & ~3;
  final base = triangleGlb(
    changeJson: (json) {
      json['buffers'][0]['byteLength'] = binary;
      json['bufferViews'].addAll([
        {'buffer': 0, 'byteOffset': 36, 'byteLength': 24},
        {'buffer': 0, 'byteOffset': offset, 'byteLength': png.length},
      ]);
      json['accessors'].add({
        'bufferView': 1,
        'componentType': 5126,
        'count': 3,
        'type': 'VEC2',
      });
      json['images'] = [
        {'bufferView': 2, 'mimeType': 'image/png'},
      ];
      json['textures'] = [
        {'source': 0},
      ];
      json['materials'][0]['pbrMetallicRoughness']['baseColorTexture'] = {
        'index': 0,
      };
      json['meshes'][0]['primitives'][0]['attributes']['TEXCOORD_0'] = 1;
    },
  );
  final at = base.length - 36;
  final glb = Uint8List(at + binary)
    ..setAll(0, base)
    ..setAll(at + offset, png);
  ByteData.sublistView(glb)
    ..setUint32(8, glb.length, Endian.little)
    ..setUint32(at - 8, binary, Endian.little);
  return glb;
}

void main() {
  test('independent scene manifests can share the complete GLB', () async {
    final model = triangleGlb(
      changeJson: (json) => json['nodes'][0]['name'] = 'a' * 4096,
    );
    for (final id in ['alice.demo', 'bob.showcase']) {
      final file = VrzBundle.encode(
        sceneBytes: model,
        id: id,
        title: id,
        extensions: {'org.test.credit': id},
      );
      final parts = VrlzSharedWorldPacker.share(file);
      expect(parts.objects.keys.single, _hash(model));
      final recipe = VrlzSharedRecipe.decode(
        parts.recipe,
        originalSha256: _hash(file),
      );
      expect(await recipe.restore(parts.objects), file);
    }
    final invalid = fixtureBundle(
      scene: model,
      changeManifest: (m) => m['sha256']['scene.glb'] = '0' * 64,
    );
    expect(() => VrlzSharedWorldPacker.share(invalid), throwsFormatException);
  });

  test('a scene reuses a world model texture without another copy', () async {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGMQSHEAAAE8ALWzRrHBAAAAAElFTkSuQmCC',
    );
    final model = _texturedScene(png);
    final scene = VrzBundle.encode(
      sceneBytes: model,
      id: 'other.demo',
      title: 'Showcase',
      capabilities: ['scene.gltf2', 'scene.pbr'],
    );
    late Uint8List stored;
    final f = worldFixture(
      model: model,
      changeWorld: (world) {
        world['resources'].removeAt(1);
        world['prototypeBindings'][0].remove('baseColorTexture');
        stored = VrlwBundleCodec.encode(world, compress: false);
      },
    );
    final raw = f.files['world_garden.vrlw']!;
    final objects = VrlzSharedWorldPacker.share(raw).objects;
    expect(objects[_hash(png)], png);
    final parts = VrlzSharedWorldPacker.share(scene);
    expect(parts.objects, objects);
    final recipe = VrlzSharedRecipe.decode(
      parts.recipe,
      originalSha256: _hash(scene),
    );
    expect(await recipe.restore(objects), scene);
    final uncompressed = VrlzSharedWorldPacker.share(stored);
    expect(uncompressed.objects, objects);
    final uncompressedRecipe = VrlzSharedRecipe.decode(
      uncompressed.recipe,
      originalSha256: _hash(stored),
    );
    expect(await uncompressedRecipe.restore(parts.objects), stored);
  });

  test(
    'raw and packaged worlds reuse identical bytes and preserve their own metadata',
    () async {
      final f = _fixture();
      final raw = VrlzSharedWorldPacker.share(f.raw);
      final bundle = VrlzSharedWorldPacker.share(f.bundle);
      expect(raw.objects, hasLength(1));
      expect(bundle.objects, raw.objects);
      expect(
        bundle.recipe.length + raw.objects.values.single.length,
        lessThan(f.bundle.length),
      );
      expect(VrlzSharedWorldPacker.share(f.bundle).recipe, bundle.recipe);
      final decoded = VrlzSharedRecipe.decode(
        bundle.recipe,
        originalSha256: _hash(f.bundle),
      );
      expect(decoded.objects.values.single, raw.objects.values.single.length);
      expect(decoded.originalLength, f.bundle.length);
      expect(() => decoded.objects.clear(), throwsUnsupportedError);
      bundle.recipe.fillRange(0, bundle.recipe.length, 0);
      expect(await decoded.restore(raw.objects), f.bundle);
      final one = VrlzSharedRecipe.decode(
        raw.recipe,
        originalSha256: _hash(f.raw),
      );
      expect(await one.restore(bundle.objects), f.raw);
    },
  );

  test('small standalone inputs require zero object fetches', () async {
    final data = fixtureWorlds();
    final parts = VrlzSharedWorldPacker.share(data);
    final recipe = VrlzSharedRecipe.decode(
      parts.recipe,
      originalSha256: _hash(data),
    );
    expect(recipe.objects, isEmpty);
    expect(await recipe.restore({}), data);
  });

  test(
    'rejects invalid requests, incomplete data and stale raw content',
    () async {
      final f = _fixture();
      final parts = VrlzSharedWorldPacker.share(f.raw);
      VrlzSharedRecipe decode(Uint8List bytes) =>
          VrlzSharedRecipe.decode(bytes, originalSha256: _hash(f.raw));
      final bytes = parts.recipe;
      for (final bad in [
        bytes.sublist(0, bytes.length - 1),
        Uint8List.fromList(bytes)..[0] ^= 1,
        Uint8List.fromList(bytes)..[8] = VrlzSharedRecipe.maxObjects + 1,
        Uint8List.fromList(bytes)
          ..setAll(41, _number(VrlzSharedRecipe.maxBytes + 1)),
        Uint8List.fromList(bytes)..[45] ^= 1,
        Uint8List.fromList(bytes)..[bytes.length - 1] = 255,
      ]) {
        expect(() => decode(bad), throwsFormatException);
      }
      final decoded = decode(bytes);
      await expectLater(decoded.restore({}), throwsFormatException);
      final key = parts.objects.keys.single;
      final wrongBytes = Uint8List.fromList(parts.objects[key]!)..[0] ^= 1;
      await expectLater(
        decoded.restore({key: wrongBytes}),
        throwsFormatException,
      );
      // A replacement whose own digest matches a tampered recipe must still
      // reproduce the publisher's original hash.
      final changed = Uint8List.fromList(bytes)
        ..setAll(9, sha256.convert(wrongBytes).bytes);
      await expectLater(
        decode(changed).restore({_hash(wrongBytes): wrongBytes}),
        throwsFormatException,
      );
    },
  );

  test(
    'uses grouped geometry and verifies exact model recompression',
    () async {
      final f = _models();
      final recipe = VrlzSharedRecipe.decode(
        f.recipe,
        originalSha256: _hash(f.original),
      );
      expect(await recipe.restore(f.objects), f.original);
      // Changing the object table must not redirect an image reference.
      final forged = Uint8List.fromList(f.recipe)..[9] ^= 1;
      expect(
        () =>
            VrlzSharedRecipe.decode(forged, originalSha256: _hash(f.original)),
        throwsFormatException,
      );
      final bad = _models(expanded: 3);
      final truncated = VrlzSharedRecipe.decode(
        bad.recipe,
        originalSha256: _hash(bad.original),
      );
      await expectLater(truncated.restore(bad.objects), throwsFormatException);
    },
  );

  test('publishers can distinguish budget fallback from malformed data', () {
    final limit = VrlzSharedWorldSource.maxModelBytes;
    final count = VrlzSharedRecipe.maxExpandedBytes ~/ limit;
    final atLimit = _models(expanded: limit, count: count);
    VrlzSharedRecipe.decode(
      atLimit.recipe,
      originalSha256: _hash(atLimit.original),
    );
    for (final f in [
      _models(expanded: limit, count: count + 1),
      _models(count: 1025),
    ]) {
      expect(
        () => VrlzSharedRecipe.decode(
          f.recipe,
          originalSha256: _hash(f.original),
        ),
        throwsA(isA<VrlzSharedBudgetException>()),
      );
    }
    expect(
      () => VrlzSharedWorldPacker.share(Uint8List(0)),
      throwsA(
        allOf(isA<FormatException>(), isNot(isA<VrlzSharedBudgetException>())),
      ),
    );
  });

  test('rejects invalid model lengths before object requests', () {
    for (final f in [
      _models(expanded: VrlzSharedWorldSource.maxModelBytes + 1),
      _models(expanded: 2),
    ]) {
      expect(
        () => VrlzSharedRecipe.decode(
          f.recipe,
          originalSha256: _hash(f.original),
        ),
        throwsFormatException,
      );
    }
  });
}
