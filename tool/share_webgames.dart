import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:vrlizate_apps/vrlizate_apps.dart';

const _usage =
    'Usage: dart --packages=.dart_tool/package_config.json '
    'tool/share_webgames.dart --base-url HTTPS_DIRECTORY/ '
    '(--dry-run | --out NEW_DIRECTORY) GAME.vrlz CONTENT [GAME.vrlz CONTENT ...]\n'
    'Verify and pool local pack_webgame outputs. No upload or game execution.';

typedef WebGameInput = ({File index, Directory content});

Future<void> main(List<String> args) async {
  if (args.contains('--help')) {
    stdout.writeln(_usage);
    return;
  }
  try {
    if (args.length < 5 ||
        args.first != '--base-url' ||
        !const {'--dry-run', '--out'}.contains(args[2])) {
      throw const FormatException('Expected a base URL and one output mode.');
    }
    final dry = args[2] == '--dry-run';
    final paths = args.skip(dry ? 3 : 4).toList();
    if (paths.length.isOdd ||
        paths.any((s) => s.startsWith('--')) ||
        (!dry && args[3].startsWith('--'))) {
      throw const FormatException('Expected pairs of index and content paths.');
    }
    final result = await shareWebGames(
      baseUrl: Uri.parse(args[1]),
      output: dry ? null : Directory(args[3]),
      inputs: [
        for (var i = 0; i < paths.length; i += 2)
          (index: File(paths[i]), content: Directory(paths[i + 1])),
      ],
    );
    stdout.writeln(jsonEncode(result));
  } on FormatException catch (error) {
    stderr.writeln('${error.message}\n$_usage');
    exitCode = 64;
  } on Object catch (error) {
    stderr.writeln('Cannot stage web games: $error');
    exitCode = 1;
  }
}

/// Local publication step, after authors have built their independent games.
/// [output] must be a fresh, operator-controlled directory. Omitting it runs
/// the same integrity and catalog checks without writing any files.
Future<Map<String, Object>> shareWebGames({
  required List<WebGameInput> inputs,
  required Uri baseUrl,
  Directory? output,
}) async {
  if (inputs.isEmpty || inputs.length > VrlzWebCatalog.maxEntries) {
    throw const FormatException('Supply 1 to 128 web games.');
  }
  if (!baseUrl.path.endsWith('/') ||
      baseUrl.hasQuery ||
      baseUrl.hasFragment ||
      (output != null && baseUrl.scheme != 'https')) {
    throw const FormatException('Use an HTTPS directory URL for publication.');
  }
  final games = <String, ({VrlzWebGameManifest manifest, Directory root})>{};
  for (final input in inputs) {
    if (!input.index.path.endsWith('.vrlz') ||
        _type(input.index) != FileSystemEntityType.file ||
        input.index.lengthSync() > VrlzWebGameManifest.maxIndexBytes ||
        _type(input.content) != FileSystemEntityType.directory) {
      throw const FileSystemException(
        'Expected a regular web index and directory.',
      );
    }
    final original = VrlzPackage.decode(
      input.index.readAsBytesSync(),
    ).webGameManifest;
    if (original == null || games.containsKey(original.id)) {
      throw const FormatException('Expected web games with distinct IDs.');
    }
    games[original.id] = (
      manifest: original,
      root: Directory(input.content.resolveSymbolicLinksSync()),
    );
  }

  Directory? staging;
  try {
    if (output != null) {
      if (_type(output) != FileSystemEntityType.notFound) {
        throw const FileSystemException('Output already exists.');
      }
      await output.parent.create(recursive: true);
      staging = await output.parent.createTemp('.vrlz-share-');
      final path = staging.resolveSymbolicLinksSync();
      if (games.values.any(
        (g) => path.startsWith('${g.root.path}${Platform.pathSeparator}'),
      )) {
        throw const FileSystemException(
          'Stage outside the input content directories.',
        );
      }
      await Directory.fromUri(staging.uri.resolve('objects/')).create();
      await Directory.fromUri(staging.uri.resolve('packages/')).create();
    }
    var files = 0, bytes = 0, uniqueBytes = 0;
    final hashes = <String>{};
    final entries = <Map<String, String>>[];
    for (final id in games.keys.toList()..sort()) {
      final game = games[id]!;
      final original = game.manifest;
      final shared = VrlzWebGameManifest.fromJson({
        ...original.toJson(),
        'contentBaseUrl': baseUrl.resolve('objects/').toString(),
        'contentLayout': 'sha256',
      });
      final index = VrlzPackage.encodeWebGame(manifest: shared);
      final digest = crypto.sha256.convert(index).toString();
      final url = 'packages/$digest.vrlz';
      entries.add({
        'id': id,
        'title': shared.title,
        'url': url,
        'sha256': digest,
      });
      if (staging != null) {
        await File.fromUri(staging.uri.resolve(url)).writeAsBytes(index);
      }
      for (final file in original.files) {
        // Check every author's copy, even when another game already supplied
        // this hash. A missing or corrupt duplicate must fail the build.
        final path = original.contentPathFor(file);
        final data = await _readResource(game.root, path, file);
        files++;
        bytes += file.byteLength;
        if (hashes.add(file.sha256)) {
          uniqueBytes += file.byteLength;
          if (staging != null) {
            final target = staging.uri.resolve(
              'objects/${shared.contentPathFor(file)}',
            );
            await File.fromUri(target).writeAsBytes(data);
          }
        }
      }
    }
    final catalog = Uint8List.fromList(
      utf8.encode(jsonEncode({'formatVersion': 1, 'packages': entries})),
    );
    VrlzWebCatalog.decode(
      catalog,
      source: baseUrl.resolve('catalog.json'),
      allowPrivateLanHttp: output == null,
    );
    if (staging != null && output != null) {
      await File.fromUri(
        staging.uri.resolve('catalog.json'),
      ).writeAsBytes(catalog);
      if (_type(output) != FileSystemEntityType.notFound) {
        throw const FileSystemException('Output appeared while staging.');
      }
      await staging.rename(output.path);
      staging = null;
    }
    return {
      'dryRun': output == null,
      'packages': inputs.length,
      'files': files,
      'uniqueFiles': hashes.length,
      'contentBytes': bytes,
      'uniqueBytes': uniqueBytes,
      'savedBytes': bytes - uniqueBytes,
      'catalogSha256': crypto.sha256.convert(catalog).toString(),
    };
  } finally {
    await staging?.delete(recursive: true);
  }
}

FileSystemEntityType _type(FileSystemEntity entity) {
  // A trailing separator forces POSIX to follow even a final directory link.
  // Directory.fromUri adds one, and CLI callers may supply one too.
  var path = entity.absolute.path;
  while (path.length > 1 && path.endsWith(Platform.pathSeparator)) {
    path = path.substring(0, path.length - 1);
  }
  return FileSystemEntity.typeSync(path, followLinks: false);
}

// Only the manifest's canonical paths or validated hashes are used. Refuse
// symlinks even at intermediate segments of a creator's content tree.
Future<Uint8List> _readResource(
  Directory root,
  String path,
  VrlzWebGameFile expected,
) async {
  final segments = path.split('/');
  var dir = root;
  for (final segment in segments.take(segments.length - 1)) {
    dir = Directory.fromUri(dir.uri.resolve('$segment/'));
    if (_type(dir) != FileSystemEntityType.directory) {
      throw FileSystemException(
        'Expected a regular content directory.',
        dir.path,
      );
    }
  }
  final file = File.fromUri(dir.uri.resolve(segments.last));
  if (_type(file) != FileSystemEntityType.file) {
    throw FileSystemException('Expected a regular resource.', file.path);
  }
  if (file.lengthSync() != expected.byteLength) {
    throw FormatException('Incorrect resource length for ${file.path}.');
  }
  final data = await file.readAsBytes();
  if (data.length != expected.byteLength ||
      crypto.sha256.convert(data).toString() != expected.sha256) {
    throw FormatException('Resource verification failed for ${file.path}.');
  }
  return data;
}
