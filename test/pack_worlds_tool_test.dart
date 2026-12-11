import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vrlizate_apps/vrlizate_apps.dart';
import 'package:vrlizate_world/vrlizate_world.dart';

import '../tool/pack_worlds.dart';
import 'support/vrz_fixture.dart';

Map<String, dynamic> _worldJson(String alias) => <String, dynamic>{
  'schemaVersion': 1,
  'id': 'org.example.$alias',
  'title': 'World $alias',
  'revision': '1.0.0',
  'license': 'Apache-2.0',
  'gridId': 'grid-$alias',
  'cellSizeMeters': 12,
  'origin': {'type': 'local'},
  'prototypes': ['example.floor'],
  'regions': [
    {
      'x': 0,
      'z': 0,
      'entities': [
        {
          'id': 'floor_0',
          'prototypeId': 'example.floor',
          'x': 2,
          'y': 0,
          'z': 2,
        },
      ],
    },
  ],
  'resources': [
    {
      'id': 'floor.model',
      'type': 'model.glb',
      'data': base64Encode(triangleGlb()),
    },
    {
      'id': 'floor.color',
      'type': 'texture.rgba8',
      'width': 1,
      'height': 1,
      'data': base64Encode([255, 255, 255, 255]),
    },
  ],
  'prototypeBindings': [
    {
      'prototypeId': 'example.floor',
      'model': 'floor.model',
      'baseColorTexture': 'floor.color',
    },
  ],
};

void main() {
  late Directory tempDir;

  setUp(() async {
    exitCode = 0;
    tempDir = await Directory.systemTemp.createTemp('pack-worlds-test-');
  });

  tearDown(() async {
    exitCode = 0;
    await tempDir.delete(recursive: true);
  });

  test(
    'packs mixed .vrlw binary and .vrlw.json source into a valid worlds .vrlz',
    () async {
      final gardenVrlw = File('${tempDir.path}/garden.vrlw');
      await gardenVrlw.writeAsBytes(VrlwBundleCodec.encode(_worldJson('garden')));
      final galleryJson = File('${tempDir.path}/gallery.vrlw.json');
      await galleryJson.writeAsString(jsonEncode(_worldJson('gallery')));

      final recipe = File('${tempDir.path}/experience.worlds.json');
      await recipe.writeAsString(
        jsonEncode({
          'id': 'org.example.connected_gardens',
          'title': 'Jardines Conectados',
          'description': 'Prueba CLI pack_worlds',
          'revision': '1.0.0',
          'entrypoint': 'garden',
          'worlds': [
            {
              'alias': 'garden',
              'source': 'garden.vrlw',
              'spawn': [2, 1.6, 2],
              'yaw': 0,
            },
            {
              'alias': 'gallery',
              'source': 'gallery.vrlw.json',
              'spawn': [4, 1.6, 4],
              'yaw': 1.57,
            },
          ],
          'portals': [
            {
              'id': 'to_gallery',
              'from': 'garden',
              'to': 'gallery',
              'position': [6, 1.6, 2],
              'arrival': [4, 1.6, 4],
              'yaw': 0,
              'label': 'Ir a la galería',
            },
            {
              'id': 'to_garden',
              'from': 'gallery',
              'to': 'garden',
              'position': [6, 1.6, 4],
              'arrival': [2, 1.6, 2],
              'yaw': 0,
              'label': 'Volver al jardín',
            },
          ],
        }),
      );

      final output = File('${tempDir.path}/connected_gardens.vrlz');
      await packWorlds([recipe.path, output.path]);
      expect(exitCode, 0);
      expect(await output.exists(), isTrue);

      final decoded = VrlzPackage.decode(await output.readAsBytes());
      expect(decoded.kind, VrlzPackageKind.worlds);
      expect(decoded.id, 'org.example.connected_gardens');
      expect(decoded.worldBundle!.manifest.worlds, hasLength(2));
      expect(decoded.worldBundle!.manifest.portals, hasLength(2));

      final prepared = await decoded.worldBundle!.openWorld('gallery');
      try {
        expect(prepared.reader.index.id, 'org.example.gallery');
      } finally {
        await prepared.reader.close();
      }
    },
  );

  test('refuses to overwrite existing output unless --force is given', () async {
    final worldFile = File('${tempDir.path}/solo.vrlw.json');
    await worldFile.writeAsString(jsonEncode(_worldJson('solo')));
    final recipe = File('${tempDir.path}/solo.worlds.json');
    await recipe.writeAsString(
      jsonEncode({
        'id': 'org.example.solo',
        'title': 'Solo World',
        'entrypoint': 'solo',
        'worlds': [
          {
            'alias': 'solo',
            'source': 'solo.vrlw.json',
            'spawn': [2, 1.6, 2],
          },
        ],
      }),
    );
    final output = File('${tempDir.path}/solo.vrlz');
    await output.writeAsString('existing');

    await packWorlds([recipe.path, output.path]);
    expect(exitCode, 1);
    expect(await output.readAsString(), 'existing');

    exitCode = 0;
    await packWorlds([recipe.path, output.path, '--force']);
    expect(exitCode, 0);
    expect(VrlzPackage.decode(await output.readAsBytes()).id, 'org.example.solo');
  });

  test('rejects unreachable worlds and unsupported options', () async {
    final w1 = File('${tempDir.path}/a.vrlw.json');
    final w2 = File('${tempDir.path}/b.vrlw.json');
    await w1.writeAsString(jsonEncode(_worldJson('a')));
    await w2.writeAsString(jsonEncode(_worldJson('b')));
    final recipe = File('${tempDir.path}/disconnected.worlds.json');
    await recipe.writeAsString(
      jsonEncode({
        'id': 'org.example.disconnected',
        'title': 'Disconnected',
        'entrypoint': 'a',
        'worlds': [
          {'alias': 'a', 'source': 'a.vrlw.json', 'spawn': [2, 1.6, 2]},
          {'alias': 'b', 'source': 'b.vrlw.json', 'spawn': [2, 1.6, 2]},
        ],
        'portals': [],
      }),
    );
    final output = File('${tempDir.path}/disconnected.vrlz');
    await packWorlds([recipe.path, output.path]);
    expect(exitCode, 1);
    expect(await output.exists(), isFalse);
  });
}
