import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:vrlizate_apps/vrlizate_apps.dart';
import 'package:vrlizate_world/vrlizate_world.dart';

Future<void> main(List<String> arguments) => packWorlds(arguments);

/// Packs a connected-worlds `.vrlz` (`vrlizate.worlds.v1`) from a JSON recipe
/// referencing compiled `.vrlw` binaries and/or editable `.vrlw.json` sources.
Future<void> packWorlds(List<String> arguments) async {
  if (arguments.contains('--help') || arguments.isEmpty) {
    stdout.writeln(
      'Usage:\n'
      '  dart run tool/pack_worlds.dart INPUT.worlds.json OUTPUT.vrlz [--force]\n\n'
      'INPUT.worlds.json defines the experience metadata, portals, and worlds:\n'
      '  {\n'
      '    "id": "org.example.gardens",\n'
      '    "title": "Connected Gardens",\n'
      '    "description": "Two worlds linked by local portals",\n'
      '    "revision": "1.0.0",\n'
      '    "entrypoint": "garden",\n'
      '    "capabilities": ["worlds.local"],\n'
      '    "worlds": [\n'
      '      {"alias": "garden", "source": "garden.vrlw", "spawn": [2, 1.6, 2], "yaw": 0}\n'
      '    ],\n'
      '    "portals": []\n'
      '  }\n\n'
      'Each world "source" is resolved relative to INPUT.worlds.json and may be\n'
      'either a compiled .vrlw binary or an editable .vrlw.json source.\n'
      'Output must end with .vrlz and will not be overwritten unless --force is set.\n'
      'The SDK catalog build (tool/index_vrlz.dart) shares matching resources automatically.',
    );
    if (arguments.isEmpty) exitCode = 64;
    return;
  }

  try {
    var force = false;
    final positional = <String>[];
    for (final argument in arguments) {
      if (argument == '--force') {
        if (force) {
          throw const FormatException('Duplicate --force option.');
        }
        force = true;
      } else if (argument.startsWith('--')) {
        throw FormatException('Unknown option: $argument');
      } else {
        positional.add(argument);
      }
    }
    if (positional.length != 2) {
      throw const FormatException('Provide INPUT.worlds.json and OUTPUT.vrlz.');
    }

    final inputFile = File(positional[0]);
    final outputFile = File(positional[1]);
    if (!outputFile.path.toLowerCase().endsWith('.vrlz')) {
      throw const FormatException('Output must end with .vrlz.');
    }
    if (await FileSystemEntity.isLink(inputFile.path)) {
      throw const FileSystemException('Input recipe must not be a symlink.');
    }
    if (await FileSystemEntity.isLink(outputFile.path)) {
      throw const FileSystemException('Output path must not be a symlink.');
    }
    if (!await inputFile.exists()) {
      throw FileSystemException('Input recipe not found.', inputFile.path);
    }
    if (await outputFile.exists() && !force) {
      throw const FileSystemException(
        'Output already exists; pass --force or choose a new path.',
      );
    }

    final rawRecipe = jsonDecode(await inputFile.readAsString());
    if (rawRecipe is! Map<String, dynamic>) {
      throw const FormatException('Recipe root must be a JSON object.');
    }

    const allowedRootKeys = {
      'id',
      'title',
      'description',
      'revision',
      'entrypoint',
      'capabilities',
      'extensions',
      'worlds',
      'portals',
    };
    if (!rawRecipe.keys.every(allowedRootKeys.contains)) {
      throw const FormatException('Recipe contains unsupported top-level key.');
    }

    final rawWorlds = rawRecipe['worlds'];
    if (rawWorlds is! List || rawWorlds.isEmpty) {
      throw const FormatException('Recipe must declare at least one world.');
    }
    if (rawWorlds.length > VrlzWorldManifest.maxWorlds) {
      throw const FormatException('Recipe exceeds max world count (32).');
    }

    final baseDir = inputFile.parent;
    final manifestWorlds = <Map<String, dynamic>>[];
    final worldFiles = <String, Uint8List>{};
    final resourceHashes = <String>{};
    var references = 0;

    for (final rawWorld in rawWorlds) {
      if (rawWorld is! Map<String, dynamic>) {
        throw const FormatException('Each world entry must be a JSON object.');
      }
      const allowedWorldKeys = {'alias', 'source', 'spawn', 'yaw'};
      if (!rawWorld.keys.every(allowedWorldKeys.contains)) {
        throw const FormatException('World entry contains unsupported key.');
      }
      final alias = rawWorld['alias'];
      final sourceRel = rawWorld['source'];
      if (alias is! String || alias.isEmpty) {
        throw const FormatException('World entry requires a string "alias".');
      }
      if (sourceRel is! String || sourceRel.isEmpty) {
        throw const FormatException('World entry requires a string "source".');
      }
      if (!rawWorld.containsKey('spawn')) {
        throw FormatException('World "$alias" requires a "spawn" [x, y, z].');
      }

      final sourceFile = _resolveWorldFile(baseDir, sourceRel);
      if (await FileSystemEntity.isLink(sourceFile.path)) {
        throw FileSystemException(
          'World source must not be a symlink.',
          sourceFile.path,
        );
      }
      if (!await sourceFile.exists()) {
        throw FileSystemException('World source not found.', sourceFile.path);
      }

      final vrlwBytes = await _loadOrCompileVrlw(sourceFile);
      final header = VrlwBundleCodec.parseHeader(
        vrlwBytes.sublist(0, VrlwBundleCodec.headerSize),
      );
      if (header.totalLength != vrlwBytes.length) {
        throw FormatException('World "$alias" has invalid VRLW total length.');
      }
      final index = VrlwBundleCodec.parseIndex(
        header,
        vrlwBytes.sublist(VrlwBundleCodec.headerSize, header.payloadOffset),
      );
      final fileName = 'world_$alias.vrlw';
      if (worldFiles.containsKey(fileName)) {
        throw FormatException('Duplicate world alias "$alias".');
      }
      worldFiles[fileName] = vrlwBytes;
      references += index.resources.length;
      resourceHashes.addAll(index.resources.map((resource) => resource.sha256));
      manifestWorlds.add(<String, dynamic>{
        'alias': alias,
        'id': index.id,
        'file': fileName,
        'sha256': sha256.convert(vrlwBytes).toString(),
        'indexSha256': index.indexSha256,
        'spawn': rawWorld['spawn'],
        'yaw': rawWorld['yaw'] ?? 0.0,
      });
    }

    final capabilities =
        rawRecipe['capabilities'] ?? const <String>['worlds.local'];
    final manifest = <String, dynamic>{
      'formatVersion': VrlzWorldManifest.supportedFormatVersion,
      'id': rawRecipe['id'],
      'title': rawRecipe['title'],
      'description': rawRecipe['description'] ?? '',
      'runtime': VrlzWorldManifest.runtime,
      'entrypoint': rawRecipe['entrypoint'],
      'capabilities': capabilities,
      'revision': rawRecipe['revision'] ?? '1.0.0',
      'worlds': manifestWorlds,
      'portals': rawRecipe['portals'] ?? const <Map<String, dynamic>>[],
      if (rawRecipe.containsKey('extensions'))
        'extensions': rawRecipe['extensions'],
    };

    final archiveBytes = VrlzWorldBundle.encode(manifest, worldFiles);
    final decoded = VrlzPackage.decode(archiveBytes);
    if (decoded.kind != VrlzPackageKind.worlds) {
      throw const FormatException('Packed archive did not decode as worlds.');
    }
    // Verify the payload behind every embedded resource hash, including
    // precompiled worlds supplied by other authors, before publishing bytes.
    final bundle = decoded.worldBundle!;
    bundle.inspectBudgetMetrics();

    await outputFile.parent.create(recursive: true);
    if (!force) {
      await outputFile.create(exclusive: true);
    }
    await outputFile.writeAsBytes(archiveBytes, flush: true);

    final archiveSha = sha256.convert(archiveBytes).toString();
    stdout.writeln(
      '$references packed resource references, '
      '${resourceHashes.length} unique SHA-256 fingerprints.',
    );
    stdout.writeln(
      '${outputFile.path}: ${archiveBytes.length} bytes; '
      'validated VRLZ worlds (${bundle.manifest.worlds.length} worlds, '
      '${bundle.manifest.portals.length} portals); sha256=$archiveSha',
    );
  } on Object catch (error) {
    stderr.writeln('Cannot pack VRLZ worlds: $error');
    exitCode = 1;
  }
}

File _resolveWorldFile(Directory baseDir, String sourcePath) {
  final file = File(sourcePath);
  if (file.isAbsolute) return file;
  return File.fromUri(baseDir.uri.resolve(sourcePath));
}

Future<Uint8List> _loadOrCompileVrlw(File sourceFile) async {
  final lower = sourceFile.path.toLowerCase();
  if (lower.endsWith('.json')) {
    final decoded = jsonDecode(await sourceFile.readAsString());
    if (decoded is! Map<String, dynamic>) {
      throw FormatException(
        'VRLW JSON source must be a JSON object: ${sourceFile.path}',
      );
    }
    return VrlwBundleCodec.encode(decoded);
  }
  if (lower.endsWith('.vrlw')) {
    if (await sourceFile.length() > VrlzWorldBundle.maxBytes) {
      throw FormatException('VRLW exceeds 32 MiB: ${sourceFile.path}');
    }
    return Uint8List.fromList(await sourceFile.readAsBytes());
  }
  throw FormatException(
    'World source must end with .vrlw or .json: ${sourceFile.path}',
  );
}
