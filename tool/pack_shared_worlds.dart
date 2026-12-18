import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:vrlizate_apps/vrlizate_apps_shared_assets.dart';

Future<void> main(List<String> args) async {
  if (args.length != 2 ||
      !RegExp(r'\.vrl[zw]$').hasMatch(args.first) ||
      !args.last.endsWith('.vrsp')) {
    throw ArgumentError(
      'pack_shared_worlds.dart input.vrlz|input.vrlw output.vrsp',
    );
  }
  final file = File(args.first);
  if (await file.length() > VrlzSharedWorldSource.maxBytes) {
    throw const FormatException('Input too large.');
  }
  final source = await file.readAsBytes();
  final bytes = VrlzSharedWorldPacker.encode(source);
  final hash = sha256.convert(bytes).toString();
  final orig = sha256.convert(source).toString();
  final pack = VrlzSharedWorldSource.open(
    bytes,
    expectedSha256: hash,
    originalSha256: orig,
  );
  try {
    await pack.materialize();
  } finally {
    await pack.close();
  }
  final target = File(args.last);
  await target.parent.create(recursive: true);
  await target.writeAsBytes(bytes, flush: true);
  stdout.writeln(
    'source=$orig bytes=${source.length}\npack=$hash bytes=${bytes.length}',
  );
}
