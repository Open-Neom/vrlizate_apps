import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vrlizate_apps/vrlizate_apps.dart';
import 'package:vrlizate_apps/vrlizate_apps_shared_assets.dart';

import 'support/vrlz_world_fixture.dart';

String hash(Uint8List data) => sha256.convert(data).toString();

void main() {
  for (final raw in [true, false]) {
    test(
      'preserves arbitrary ranges and export of ${raw ? "VRLW" : "VRLZ"}',
      () async {
        final input = raw
            ? worldFixture().files['world_garden.vrlw']!
            : fixtureWorlds();
        final data = VrlzSharedWorldPacker.encode(input);
        final source = VrlzSharedWorldSource.open(
          data,
          expectedSha256: hash(data),
          originalSha256: hash(input),
        );
        data.fillRange(0, data.length, 0);
        expect(await source.readRange(2, 13), input.sublist(2, 15));
        expect(await source.readRange(input.length, 0), isEmpty);
        expect(await source.materialize(), input);
        await expectLater(source.readRange(input.length, 1), throwsRangeError);
        await expectLater(source.readRange(-1, 1), throwsRangeError);
        if (!raw) {
          final bundle = await VrlzWorldBundle.openStream(source);
          final opened = await bundle.openWorld('gallery');
          await opened.reader.close();
          await bundle.close();
        }
        await source.close();
        await expectLater(source.readRange(0, 0), throwsStateError);
      },
    );
  }
  test('rejects altered data, wrong revision and malformed records', () {
    final input = fixtureWorlds();
    final data = VrlzSharedWorldPacker.encode(input);
    VrlzSharedWorldSource open(
      Uint8List bytes, {
      String? pack,
      String? original,
    }) => VrlzSharedWorldSource.open(
      bytes,
      expectedSha256: pack ?? hash(bytes),
      originalSha256: original ?? hash(input),
    );
    expect(() => open(data, original: hash(data)), throwsFormatException);
    expect(() => open(data.sublist(0, data.length - 1)), throwsFormatException);
    final expected = hash(data);
    data[44] = 255;
    expect(() => open(data, pack: expected), throwsFormatException);
    expect(() => open(data), throwsFormatException);
  });
}
