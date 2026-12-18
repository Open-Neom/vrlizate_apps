import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:vrlizate_apps/vrlizate_apps.dart';
import 'package:vrlizate_apps/vrlizate_apps_io.dart';
import 'package:vrlizate_apps/vrlizate_apps_shared_assets.dart';

const _usage =
    'Usage: dart --packages=.dart_tool/package_config.json '
    'tool/index_vrlz.dart DIRECTORY [--output PATH] [--force]\n'
    'Default output: DIRECTORY/catalog.json. Publish the index and shared/ '
    'beside the original .vrlz and .vrlw files.';

Future<void> main(List<String> arguments) async {
  if (arguments.contains('--help')) {
    stdout.writeln(_usage);
    return;
  }
  late final ({String directory, String? output, bool force}) options;
  try {
    options = _options(arguments);
  } on FormatException catch (error) {
    stderr.writeln('${error.message}\n$_usage');
    exitCode = 64;
    return;
  }
  try {
    final file = await writeVrlzIndex(
      options.directory,
      outputPath: options.output,
      force: options.force,
    );
    stdout.writeln('Validated VRLZ web catalog written to ${file.path}.');
  } on Object catch (error) {
    stderr.writeln('Cannot index VRLZ packages: $error');
    exitCode = 1;
  }
}

/// Generates a snapshot of a flat package directory; it never deploys files.
///
/// Relative URLs refer to filenames beside the eventual published index, even
/// when [outputPath] selects a different local staging directory.
/// A host with pinned extended raw worlds can pass its existing [decoder].
/// Catalog entries cannot opt themselves into an extended raw profile.
Future<File> writeVrlzIndex(
  String directoryPath, {
  String? outputPath,
  bool force = false,
  VrlzPackageDecoder decoder = const VrlzPackageDecoder(),
}) async {
  final store = VrlzDirectoryStore(directoryPath, decoder: decoder);
  final snapshot = await store.scan();
  if (!snapshot.isComplete || snapshot.issues.isNotEmpty) {
    final reasons = snapshot.issues
        .map(
          (issue) =>
              '${issue.fileName.isEmpty ? snapshot.rootPath : issue.fileName}: ${issue.message}',
        )
        .join('\n');
    throw StateError(
      'The directory must be fully scanned without issues; no index was written.'
      '${reasons.isEmpty ? '' : '\n$reasons'}',
    );
  }
  final output = outputPath == null
      ? File.fromUri(Directory(snapshot.rootPath).uri.resolve('catalog.json'))
      : File(outputPath).absolute;
  if (RegExp(
    r'\.(vrlz|vrlw|nes|chunk)$',
    caseSensitive: false,
  ).hasMatch(output.path)) {
    throw const FileSystemException(
      'The index output must not replace a package or a shared object.',
    );
  }
  await _checkOutput(output, force);
  final shared = VrlzSharedPublication();
  final packages = <Map<String, String>>[];
  for (final entry in snapshot.entries) {
    final url = Uri.encodeComponent(entry.fileName);
    final kind = entry.metadata.kind;
    packages.add({
      'id': entry.metadata.id,
      'title': entry.metadata.title,
      'url': kind == VrlzPackageKind.worlds || kind == VrlzPackageKind.scene
          ? await shared.add(url, await _originalBytes(entry))
          : url,
      'sha256': entry.fingerprint,
    });
  }
  final bytes = Uint8List.fromList(
    utf8.encode(
      '${const JsonEncoder.withIndent('  ').convert({'formatVersion': 1, 'packages': packages})}\n',
    ),
  );
  // Reuse the receiving contract for schema, URL, duplicate and size checks.
  VrlzWebCatalog.decode(
    bytes,
    source: Uri.parse('https://vrlz-index.invalid/catalog.json'),
  );
  await output.parent.create(recursive: true);
  final temporary = await output.parent.createTemp('.vrlz-index-');
  try {
    // Existing catalogs may still refer to previous objects. Publish immutable
    // additions first, then switch the catalog in one rename.
    await _publishShared(output.parent, temporary, shared.files);
    await _publish(temporary, output, bytes, force: force);
    return output;
  } finally {
    await temporary.delete(recursive: true);
  }
}

// Re-encoding a raw world would turn it into a ZIP, and can change the hash
// even for an existing ZIP. Only accept the exact bounded bytes we scanned.
Future<Uint8List> _originalBytes(VrlzDirectoryEntry entry) async {
  final file = File(entry.path);
  if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file ||
      await file.resolveSymbolicLinks() != entry.path) {
    throw FileSystemException('Package path changed after scan.', entry.path);
  }
  final buffer = BytesBuilder(copy: false);
  await for (final block in file.openRead(0, entry.byteLength + 1)) {
    buffer.add(block);
  }
  final data = buffer.takeBytes();
  if (data.length != entry.byteLength ||
      sha256.convert(data).toString() != entry.fingerprint) {
    throw FileSystemException('Package changed after scan.', entry.path);
  }
  return data;
}

Future<void> _publishShared(
  Directory root,
  Directory temporary,
  Map<String, Uint8List> objects,
) async {
  if (objects.isEmpty) return;
  final directory = Directory.fromUri(root.uri.resolve('shared/'));
  final type = await FileSystemEntity.type(directory.path, followLinks: false);
  if (type == FileSystemEntityType.notFound) {
    await directory.create();
  }
  if (await FileSystemEntity.type(directory.path, followLinks: false) !=
      FileSystemEntityType.directory) {
    throw FileSystemException(
      'Expected a real shared/ directory.',
      directory.path,
    );
  }
  for (final entry in objects.entries) {
    final key = RegExp(r'^shared/([0-9a-f]{64})\.chunk$').firstMatch(entry.key);
    if (key == null) throw const FormatException('Invalid shared object path.');
    final target = File.fromUri(root.uri.resolve(entry.key));
    final existing = await FileSystemEntity.type(
      target.path,
      followLinks: false,
    );
    if (existing == FileSystemEntityType.notFound) {
      await _publish(temporary, target, entry.value, force: false);
    } else if (existing != FileSystemEntityType.file ||
        await target.length() != entry.value.length ||
        (await sha256.bind(target.openRead()).single).toString() != key[1]) {
      throw FileSystemException('Invalid existing shared object.', target.path);
    }
  }
}

Future<void> _checkOutput(File output, bool force) async {
  if (await FileSystemEntity.type(output.parent.path, followLinks: false) ==
      FileSystemEntityType.link) {
    throw FileSystemException('Output parent is a link.', output.parent.path);
  }
  final type = await FileSystemEntity.type(output.path, followLinks: false);
  if (type != FileSystemEntityType.notFound &&
      (type != FileSystemEntityType.file || !force)) {
    throw FileSystemException(
      type == FileSystemEntityType.file
          ? 'Output exists; use --force to replace the index.'
          : 'Output must be a regular file, never a link or directory.',
      output.path,
    );
  }
}

Future<void> _publish(
  Directory temporary,
  File output,
  Uint8List bytes, {
  required bool force,
}) async {
  FileStat? reservation;
  var published = false;
  try {
    final staged = File.fromUri(temporary.uri.resolve('catalog.part'));
    await staged.writeAsBytes(bytes, flush: true);
    await _checkOutput(output, force);
    if (!force) {
      // Exclusive creation protects an output created after the initial check.
      await output.create(exclusive: true);
      reservation = await output.stat();
    }
    await staged.rename(output.path);
    published = true;
  } finally {
    if (!published && reservation != null) {
      final currentType = await FileSystemEntity.type(
        output.path,
        followLinks: false,
      );
      if (currentType == FileSystemEntityType.file) {
        final current = await output.stat();
        if (current.size == 0 &&
            current.modified == reservation.modified &&
            current.changed == reservation.changed) {
          await output.delete();
        }
      }
    }
  }
}

({String directory, String? output, bool force}) _options(
  List<String> arguments,
) {
  String? directory;
  String? output;
  var force = false;
  for (var i = 0; i < arguments.length; i++) {
    final argument = arguments[i];
    if (argument == '--force') {
      if (force) throw const FormatException('Duplicate --force option.');
      force = true;
    } else if (argument == '--output') {
      if (output != null ||
          i + 1 >= arguments.length ||
          arguments[i + 1].startsWith('--') ||
          arguments[i + 1].trim().isEmpty) {
        throw const FormatException('Duplicate or incomplete --output option.');
      }
      output = arguments[++i];
    } else if (argument.startsWith('--') ||
        directory != null ||
        argument.trim().isEmpty) {
      throw const FormatException(
        'Provide one directory and known options only.',
      );
    } else {
      directory = argument;
    }
  }
  if (directory == null) {
    throw const FormatException('A package directory is required.');
  }
  return (directory: directory, output: output, force: force);
}
