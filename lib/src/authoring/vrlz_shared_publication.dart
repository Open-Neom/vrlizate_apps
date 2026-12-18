import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../bundles/vrlz_package.dart';
import '../bundles/vrlz_shared_recipe.dart';
import '../bundles/vrlz_world_bundle.dart';
import 'vrlz_shared_world_packer.dart';

/// One instance per catalog. Keep the original file reachable at the same
/// path for portable downloads, old clients and hosts without object storage.
final class VrlzSharedPublication {
  final _files = <String, Uint8List>{};

  /// Relative to the catalog, never to an individual contributor's directory.
  Map<String, Uint8List> get files => Map.unmodifiable(_files);

  /// Return the v1 catalog URL. Authors never need to supply resource names,
  /// digests or sharing flags. A round-trip failure aborts publication.
  Future<String> add(String relativeUrl, Uint8List bytes) async {
    final uri = Uri.parse(relativeUrl);
    if (uri.hasScheme ||
        uri.hasAuthority ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.path.startsWith('/') ||
        uri.pathSegments.contains('..')) {
      throw const FormatException('Expected a relative portable package path.');
    }
    final path = uri.path.toLowerCase();
    if (path.endsWith('.vrlw')) {
      if (!VrlzWorldBundle.hasRawVrlwMagic(bytes)) {
        throw const FormatException('Missing VRLW header.');
      }
    } else if (path.endsWith('.vrlz')) {
      final kind = VrlzPackage.decode(bytes).kind;
      if (kind != VrlzPackageKind.worlds && kind != VrlzPackageKind.scene) {
        return relativeUrl;
      }
    } else {
      return relativeUrl;
    }

    final ({Uint8List recipe, Map<String, Uint8List> objects}) split;
    try {
      split = VrlzSharedWorldPacker.share(bytes);
    } on VrlzSharedBudgetException {
      // A valid portable file can exceed the tighter reconstruction budget.
      return relativeUrl;
    }
    if (split.objects.isEmpty) return relativeUrl;
    final original = sha256.convert(bytes).toString();
    final recipe = VrlzSharedRecipe.decode(
      split.recipe,
      originalSha256: original,
    );
    final total = recipe.objects.values.fold(
      split.recipe.length,
      (a, b) => a + b,
    );
    if (total > VrlzPackage.maxBytes) return relativeUrl;
    final restored = await recipe.restore(split.objects);
    if (restored.length != bytes.length ||
        sha256.convert(restored).toString() != original) {
      throw const FormatException('Shared publication did not round-trip.');
    }
    final digest = sha256.convert(split.recipe).toString();
    void put(String hash, Uint8List data) {
      _files.putIfAbsent('shared/$hash.chunk', () => Uint8List.fromList(data));
    }

    put(digest, split.recipe);
    for (final hash in recipe.objects.keys) {
      put(hash, split.objects[hash]!);
    }
    return '$relativeUrl?vrshare=$digest.${split.recipe.length}';
  }
}
