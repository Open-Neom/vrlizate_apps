import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vrlizate_apps/vrlizate_apps.dart';
import 'package:vrlizate_apps/vrlizate_apps_io.dart';

import '../tool/share_webgames.dart';
import 'support/web_game_fixture.dart';

void main() {
  late Directory root, output;
  late WebGameInput a, b;
  final base = Uri.parse('https://pool.example/v1/');
  WebGameInput fixture(String id, String script) {
    final index = File('${root.path}/$id.vrlz');
    final content = Directory('${root.path}/$id')..createSync();
    final files = webGameFiles();
    final json = webGameJson(files: files)
      ..['id'] = id
      ..['contentBaseUrl'] = 'https://$id/source/'
      ..['networkOrigins'] = ['https://$id'];
    (json['units'] as List).first['files'][1]['path'] = script;
    files[script] = files.remove('main.js')!;
    for (final e in files.entries) {
      final f = File('${content.path}/${e.key}');
      f.parent.createSync(recursive: true);
      f.writeAsBytesSync(e.value);
    }
    index.writeAsBytesSync(
      VrlzPackage.encodeWebGame(manifest: VrlzWebGameManifest.fromJson(json)),
    );
    return (index: index, content: content);
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('share-webgames-');
    output = Directory('${root.path}/delivery');
    a = fixture('org.example.alpha', 'main.js');
    b = fixture('org.example.beta', 'js/beta.js');
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('classic indexes keep path transport and reject unknown layouts', () {
    final old = VrlzWebGameManifest.fromJson(webGameJson());
    expect(old.toJson(), isNot(contains('contentLayout')));
    expect(old.urlFor(old.file('main.js')).path, '/build-123/main.js');
    for (final bad in [null, 1, true, 'https://other.example/', 'sha256/..']) {
      expect(
        () => VrlzWebGameManifest.fromJson({
          ...webGameJson(),
          'contentLayout': bad,
        }),
        throwsFormatException,
      );
    }
  });

  test(
    'two creators share verified bytes, not browser paths, IDs or permissions',
    () async {
      final stats = await shareWebGames(
        inputs: [b, a],
        baseUrl: base,
        output: output,
      );
      final dry = await shareWebGames(inputs: [a, b], baseUrl: base);
      expect(dry, {...stats, 'dryRun': true});
      expect(stats['files'], 8);
      expect(stats['uniqueFiles'], 4);
      expect(Directory('${output.path}/objects').listSync(), hasLength(4));
      final catalogBytes = File(
        '${output.path}/catalog.json',
      ).readAsBytesSync();
      expect(sha256.convert(catalogBytes).toString(), stats['catalogSha256']);
      final catalog = VrlzWebCatalog.decode(
        catalogBytes,
        source: base.resolve('catalog.json'),
      );
      final games = [
        for (final entry in catalog.entries)
          () {
            final bytes = File(
              '${output.path}/packages/${entry.sha256}.vrlz',
            ).readAsBytesSync();
            expect(entry.url, base.resolve('packages/${entry.sha256}.vrlz'));
            expect(sha256.convert(bytes).toString(), entry.sha256);
            final game = VrlzPackage.decode(bytes).webGameManifest!;
            expect(game.id, entry.id);
            expect(game.contentAddressed, isTrue);
            expect(game.networkOrigins.single.host, entry.id);
            return game;
          }(),
      ];
      final one = games.first, two = games.last;
      expect(one.id, isNot(two.id));
      final sharedUrl = one.urlFor(one.file('main.js'));
      expect(
        sharedUrl,
        base.resolve('objects/${one.file("main.js").sha256}.chunk'),
      );
      expect(two.urlFor(two.file('js/beta.js')), sharedUrl);
      final cacheDir = '${root.path}/cache';
      var reads = 0;
      VrlzWebGameLoader loader(VrlzWebGameManifest game) => VrlzWebGameLoader(
        game,
        cache: VrlzWebGameFileCache(cacheDir),
        client: MockClient((request) async {
          reads++;
          expect(request.url, sharedUrl);
          return http.Response.bytes(
            File(
              '${output.path}/objects/${request.url.pathSegments.last}',
            ).readAsBytesSync(),
            200,
          );
        }),
      );
      final first = loader(one), second = loader(two);
      addTearDown(first.close);
      addTearDown(second.close);
      final original = await first.readFile('main.js');
      original[0] = 0;
      expect(await second.readFile('js/beta.js'), webGameFiles()['main.js']);
      expect(() => second.readFile('main.js'), throwsFormatException);
      expect(reads, 1);
      expect(await second.isUnitCached('second_area'), isFalse);
    },
  );

  test(
    'aliases coalesce in flight without sharing mutable result buffers',
    () async {
      final data = webGameFiles();
      data['maps/two.json'] = data['maps/one.json']!;
      final m = VrlzWebGameManifest.fromJson({
        ...webGameJson(files: data),
        'contentLayout': 'sha256',
      });
      var requests = 0;
      final loader = VrlzWebGameLoader(
        m,
        client: MockClient((_) async {
          requests++;
          return http.Response.bytes(data['maps/one.json']!, 200);
        }),
      );
      addTearDown(loader.close);
      final results = await Future.wait([
        loader.readFile('maps/one.json'),
        loader.readFile('maps/two.json'),
      ]);
      expect(requests, 1);
      results.first[0] = 0;
      expect(results.last, data['maps/one.json']);
    },
  );

  test(
    'wrong length from a second manifest cannot evict another game',
    () async {
      final bytes = Uint8List.fromList([1, 2, 3]);
      final key = sha256.convert(bytes).toString();
      for (final cache in <VrlzWebGameCache>[
        VrlzWebGameFileCache('${root.path}/cache'),
        VrlzWebGameMemoryCache(),
      ]) {
        await cache.write(key, bytes);
        expect(await cache.read(key, byteLength: 2), isNull);
        expect(await cache.read(key, byteLength: 3), bytes);
      }
    },
  );

  test(
    'rejects corrupt duplicates, duplicate IDs and links without publishing',
    () async {
      Future<void> share() async {
        await shareWebGames(inputs: [a, b], baseUrl: base, output: output);
      }

      await expectLater(
        shareWebGames(inputs: [a, a], baseUrl: base, output: output),
        throwsFormatException,
      );
      final f = File('${b.content.path}/js/beta.js');
      f.writeAsBytesSync(f.readAsBytesSync()..[0] = 0);
      await expectLater(share(), throwsFormatException);
      expect(output.existsSync(), isFalse);
      f.writeAsBytesSync(webGameFiles()['main.js']!);
      final dir = f.parent;
      dir.renameSync('${root.path}/external');
      Link(dir.path).createSync('${root.path}/external');
      await expectLater(share(), throwsA(isA<FileSystemException>()));
      expect(output.existsSync(), isFalse);
      expect(
        root.listSync().where((e) => e.path.contains('.vrlz-share-')),
        isEmpty,
      );
    },
  );

  test('requires production HTTPS and a new output directory', () async {
    await expectLater(
      shareWebGames(
        inputs: [a],
        baseUrl: Uri.parse('http://127.0.0.1:8787/'),
        output: output,
      ),
      throwsFormatException,
    );
    expect(output.existsSync(), isFalse);
    output.createSync();
    await expectLater(
      shareWebGames(inputs: [a], baseUrl: base, output: output),
      throwsA(isA<FileSystemException>()),
    );
  });
}
