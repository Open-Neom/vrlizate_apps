import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vrlizate_apps/vrlizate_apps.dart';
import 'package:vrlizate_apps/vrlizate_apps_shared_assets.dart';

import 'support/vrlz_world_fixture.dart';

void main() {
  final catalog = Uri.parse('https://example.org/store/catalog.json');
  final rng = Random(99);
  final fixture = worldFixture(
    changeWorld: (world) {
      world['resources'][1].addAll({
        'width': 64,
        'height': 64,
        'data': base64Encode(
          List.generate(64 * 64 * 4, (_) => rng.nextInt(256)),
        ),
      });
    },
  );
  final raw = fixture.files['world_garden.vrlw']!;
  final archive = VrlzWorldBundle.encode(fixture.manifest, fixture.files);
  final files = <String, Uint8List>{};
  late List<VrlzWebCatalogEntry> entries;
  final requests = <String>[];

  setUpAll(() async {
    final publication = VrlzSharedPublication();
    final packages = <Map<String, String>>[];
    for (final (name, bytes) in [
      ('one/place.vrlw', raw),
      ('two/other.vrlz', archive),
    ]) {
      final package = VrlzPackage.decode(bytes);
      final relative = await publication.add(name, bytes);
      expect(relative, startsWith('$name?vrshare='));
      packages.add({
        'id': package.id,
        'url': relative,
        'title': package.title,
        'sha256': sha256.convert(bytes).toString(),
      });
      files['/store/$name'] = bytes;
    }
    for (final e in publication.files.entries) {
      files['/store/${e.key}'] = e.value;
    }
    entries = VrlzWebCatalog.decode(
      utf8.encode(jsonEncode({'formatVersion': 1, 'packages': packages})),
      source: catalog,
    ).entries;
  });
  setUp(requests.clear);

  VrlzWebCatalogLoader loader({
    int? status,
    bool corrupt = false,
    VrlzWebGameCache? cache,
  }) {
    final l = VrlzWebCatalogLoader(
      openWorldCache: () => cache ?? VrlzWebGameMemoryCache(),
      client: MockClient((request) async {
        final path = request.url.path;
        requests.add(path);
        expect(request.url.origin, catalog.origin);
        final bytes = Uint8List.fromList(files[path]!);
        if (path.endsWith('.chunk')) {
          if (status != null) {
            return http.Response(
              '',
              status,
              headers: {'location': 'https://elsewhere.invalid/'},
            );
          }
          if (corrupt) bytes.last ^= 1;
        }
        return http.Response.bytes(bytes, 200);
      }),
    );
    addTearDown(l.close);
    return l;
  }

  test(
    'raw and packaged worlds share one texture and reopen from cache',
    () async {
      final cache = VrlzWebGameMemoryCache();
      final l = loader(cache: cache);
      for (final entry in entries) {
        final pkg = await l.loadPackage(entry);
        expect(pkg.id, entry.id);
        await pkg.worldBundle!.close();
      }
      // garden alone, then garden + gallery. Two distinct textures and two
      // recipes. The garden texture is referenced twice but fetched once.
      expect(requests, hasLength(4));
      expect(requests.toSet(), hasLength(4));
      expect(
        files.keys.where((k) => k.endsWith('.chunk')),
        unorderedEquals(requests),
      );
      expect(requests.every((p) => p.startsWith('/store/shared/')), isTrue);
      requests.clear();
      final again = loader(cache: cache);
      await again.loadPackage(entries.last);
      expect(requests, isEmpty);
    },
  );
  test('simultaneous requests coalesce', () async {
    final l = loader();
    await Future.wait([
      l.loadPackage(entries.first),
      l.loadPackage(entries.first),
    ]);
    expect(requests, hasLength(2));
  });
  for (final status in [404, 410]) {
    test(
      'missing object $status falls back to the original verified file',
      () async {
        final p = await loader(status: status).loadPackage(entries.first);
        expect(p.id, entries.first.id);
        expect(requests.last, entries.first.url.path);
      },
    );
  }
  test('no fallback for tampering or a redirected object', () async {
    await expectLater(
      loader(corrupt: true).loadPackage(entries.first),
      throwsFormatException,
    );
    await expectLater(
      loader(status: 302).loadPackage(entries.first),
      throwsFormatException,
    );
    expect(requests, hasLength(2));
    expect(requests.every((p) => p.endsWith('.chunk')), isTrue);
  });
  test('offline corrupted cache entries get fetched and repaired', () async {
    final l = loader(cache: _BadCache());
    expect((await l.loadPackage(entries.first)).id, entries.first.id);
    expect(requests, hasLength(2));
  });
  test('validates same origin and quota before any fetch', () async {
    final sd = VrlzSharedDownload(cache: VrlzWebGameMemoryCache());
    final e = entries.first;
    for (final url in [e.url, e.url.replace(host: 'invalid.org')]) {
      await expectLater(
        sd.load(
          url,
          catalog: catalog,
          originalSha256: e.sha256,
          maxBytes: url == e.url ? 1 : VrlzPackage.maxBytes,
          fetch: (_, _) async => fail('Unexpected request'),
        ),
        throwsFormatException,
      );
    }
  });
  test('cache lookup cannot outlive the loader deadline', () async {
    final pending = Completer<VrlzWebGameCache>();
    final l = VrlzWebCatalogLoader(
      timeout: const Duration(milliseconds: 50),
      openWorldCache: () => pending.future,
    );
    addTearDown(l.close);
    await expectLater(
      l.loadPackage(entries.first),
      throwsA(isA<TimeoutException>()),
    );
    pending.complete(VrlzWebGameMemoryCache());
  });
}

class _BadCache implements VrlzWebGameCache {
  @override
  int get maxBytes => 65536;
  @override
  Future<Uint8List?> read(String hash, {required int byteLength}) async =>
      Uint8List(byteLength);
  @override
  Future<void> write(String hash, Uint8List bytes) async =>
      expect(sha256.convert(bytes).toString(), hash);
  @override
  Future<void> remove(String hash) async {}
  @override
  Future<void> clear() async {}
}
