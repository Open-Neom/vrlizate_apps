import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vrlizate_apps/vrlizate_apps.dart';
import 'package:vrlizate_apps/vrlizate_apps_shared_assets.dart';

import '../tool/index_vrlz.dart';
import '../tool/pack_worlds.dart';
import 'support/vrlz_world_fixture.dart';

void main() {
  late Directory root;
  late File raw, archive;
  late Uint8List texture;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('vrlz-shared-index-');
    final random = Random(42);
    texture = Uint8List.fromList(
      List.generate(128 * 128 * 4, (_) => random.nextInt(256)),
    );
    final fixture = worldFixture(
      changeWorld: (world) {
        final color = world['resources'][1] as Map<String, dynamic>;
        color['width'] = color['height'] = 128;
        color['data'] = base64Encode(texture);
      },
    );
    raw = File('${root.path}/A #50%.vrlw');
    archive = File('${root.path}/two.vrlz');
    await raw.writeAsBytes(fixture.files['world_garden.vrlw']!);
    await archive.writeAsBytes(
      VrlzWorldBundle.encode(fixture.manifest, fixture.files),
    );
  });

  tearDown(() async {
    await root.delete(recursive: true);
  });

  test(
    'indexes both formats with one copy and restores the exact originals',
    () async {
      final output = File('${root.path}/deploy/catalog.json');
      final before = {
        for (final file in [raw, archive])
          file.uri.pathSegments.last: await file.readAsBytes(),
      };
      await writeVrlzIndex(root.path, outputPath: output.path);
      final index = await output.readAsBytes();
      final catalog = VrlzWebCatalog.decode(
        index,
        source: Uri.parse('https://example.org/vr/catalog.json'),
      );
      expect(
        catalog.entries.map((e) => e.id),
        unorderedEquals(['test.garden', 'test.experience']),
      );
      final shared = Directory('${output.parent.path}/shared');
      File object(String digest) => File('${shared.path}/$digest.chunk');
      final textureHash = sha256.convert(texture).toString();
      expect(await object(textureHash).readAsBytes(), texture);
      for (final entry in catalog.entries) {
        final name = entry.url.pathSegments.last;
        final source = before[name]!;
        expect(entry.sha256, sha256.convert(source).toString());
        expect(await File('${root.path}/$name').readAsBytes(), source);
        final marker = entry.url.queryParameters['vrshare']!.split('.');
        final packed = await object(marker.first).readAsBytes();
        expect(sha256.convert(packed).toString(), marker.first);
        expect(packed.length, int.parse(marker.last));
        final recipe = VrlzSharedRecipe.decode(
          packed,
          originalSha256: entry.sha256,
        );
        expect(recipe.objects[textureHash], texture.length);
        expect(
          await recipe.restore({
            for (final hash in recipe.objects.keys)
              hash: await object(hash).readAsBytes(),
          }),
          source,
        );
      }
      expect(await Directory('${root.path}/shared').exists(), isFalse);
      final files = await shared.list().length;
      await writeVrlzIndex(root.path, outputPath: output.path, force: true);
      expect(await output.readAsBytes(), index);
      expect(await shared.list().length, files);
    },
  );

  test('only host-pinned hashes unlock extended standalone worlds', () async {
    final fixture = worldFixture(
      changeWorld: (world) {
        final list = world['resources'] as List;
        while (list.length <= VrlzWorldBundle.maxWorldResources) {
          list.add(<String, Object>{
            ...Map<String, Object>.from(list.last),
            'id': 'color.${list.length}',
          });
        }
      },
    );
    final bytes = fixture.files['world_garden.vrlw']!;
    await raw.writeAsBytes(bytes);
    await expectLater(writeVrlzIndex(root.path), throwsStateError);
    final decoder = VrlzPackageDecoder.withExtendedRawWorlds({
      sha256.convert(bytes).toString(),
    });
    final output = await writeVrlzIndex(root.path, decoder: decoder);
    expect(await output.exists(), isTrue);
    await expectLater(writeVrlzIndex(root.path, force: true), throwsStateError);
  });

  test(
    'force preserves an invalid object and the last published index',
    () async {
      final output = await writeVrlzIndex(root.path);
      await output.writeAsString('previous index');
      final bad = File('${root.path}/shared/${sha256.convert(texture)}.chunk');
      final broken = Uint8List.fromList(texture);
      broken[0] ^= 1;
      await bad.writeAsBytes(broken);
      await expectLater(
        writeVrlzIndex(root.path, force: true),
        throwsA(isA<FileSystemException>()),
      );
      expect(await output.readAsString(), 'previous index');
      expect(await bad.readAsBytes(), broken);
    },
  );

  test(
    'force cannot replace raw worlds or follow directory or object links',
    () async {
      final original = await raw.readAsBytes();
      await expectLater(
        writeVrlzIndex(root.path, outputPath: raw.path, force: true),
        throwsA(isA<FileSystemException>()),
      );
      expect(await raw.readAsBytes(), original);
      final unrelated = await Directory('${root.path}/unrelated').create();
      final link = await Link('${root.path}/shared').create(unrelated.path);
      await expectLater(
        writeVrlzIndex(root.path, force: true),
        throwsA(isA<FileSystemException>()),
      );
      expect(await unrelated.list().isEmpty, isTrue);
      await link.delete();
      final output = await writeVrlzIndex(root.path);
      final previous = await output.readAsBytes();
      final target = File('${unrelated.path}/texture');
      await target.writeAsBytes(texture);
      final object = File(
        '${root.path}/shared/${sha256.convert(texture)}.chunk',
      );
      await object.delete();
      await Link(object.path).create(target.path);
      await expectLater(
        writeVrlzIndex(root.path, force: true),
        throwsA(isA<FileSystemException>()),
      );
      expect(await target.readAsBytes(), texture);
      expect(await output.readAsBytes(), previous);
    },
    skip: Platform.isWindows,
  );

  test(
    'compilation rejects a corrupt embedded resource before writing',
    () async {
      final payload = await raw.readAsBytes();
      payload.last ^= 1;
      final input = await File(
        '${root.path}/broken.vrlw',
      ).writeAsBytes(payload);
      final recipe = await File('${root.path}/broken.json').writeAsString(
        jsonEncode({
          'id': 'org.example.bad',
          'title': 'Test',
          'entrypoint': 'garden',
          'worlds': [
            {
              'alias': 'garden',
              'source': input.uri.pathSegments.last,
              'spawn': [2, 1.6, 2],
            },
          ],
        }),
      );
      final original = await archive.readAsBytes();
      final previous = exitCode;
      try {
        exitCode = 0;
        await packWorlds([recipe.path, archive.path, '--force']);
        expect(exitCode, 1);
        expect(await archive.readAsBytes(), original);
      } finally {
        exitCode = previous;
      }
    },
  );
}
