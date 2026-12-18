import 'dart:typed_data';

import 'vrlz_shared_recipe.dart';
import 'vrlz_web_game_cache.dart';

/// Only a catalog can opt into shared transport. The ordinary .vrlw/.vrlz
/// remains the source of truth and retains the same complete-file digest.
final class VrlzSharedDownload {
  VrlzSharedDownload({required this.cache});

  final VrlzWebGameCache cache;
  final _pending = <(Uri, int), Future<Uint8List>>{};
  static final _marker = RegExp(r'^vrshare=([0-9a-f]{64})\.([1-9][0-9]{0,7})$');

  /// [fetch] must enforce the supplied byte limit and the origin policy.
  /// A missing marker returns null without any cache or network operations.
  Future<Uint8List?> load(
    Uri packageUrl, {
    required Uri catalog,
    required String originalSha256,
    required Future<Uint8List> Function(Uri url, int limit) fetch,
    required int maxBytes,
  }) async {
    final marker = _marker.firstMatch(packageUrl.query);
    if (marker == null || marker.end != packageUrl.query.length) return null;
    validateWebGameHash(originalSha256);
    if (!['https', 'http'].contains(catalog.scheme) ||
        catalog.host.isEmpty ||
        catalog.userInfo.isNotEmpty ||
        packageUrl.userInfo.isNotEmpty ||
        catalog.hasFragment ||
        packageUrl.hasFragment ||
        packageUrl.origin != catalog.origin) {
      throw const FormatException(
        'Shared delivery requires the catalog origin.',
      );
    }
    final bound = maxBytes.clamp(0, VrlzSharedRecipe.maxBytes);
    final length = int.parse(marker[2]!);
    if (length > bound) {
      throw const FormatException('Shared recipe exceeds budget.');
    }

    Future<Uint8List> get(String hash, int size) async {
      validateWebGameHash(hash);
      final url = catalog.resolve('shared/$hash.chunk');
      final key = (url, size);
      final existing = _pending[key];
      if (existing != null) return existing;
      final task = _read(hash, size, () => fetch(url, size));
      _pending[key] = task;
      try {
        return await task;
      } finally {
        _pending.remove(key);
      }
    }

    final recipe = VrlzSharedRecipe.decode(
      await get(marker[1]!, length),
      originalSha256: originalSha256,
    );
    final total = recipe.objects.values.fold(length, (a, b) => a + b);
    if (recipe.originalLength > bound || total > bound) {
      throw const FormatException('Shared objects exceed package budget.');
    }
    final data = <String, Uint8List>{};
    final entries = recipe.objects.entries.toList();
    // Limit concurrent downloads even when the catalog contains many objects.
    for (var start = 0; start < entries.length; start += 4) {
      await Future.wait(
        entries.skip(start).take(4).map((e) async {
          data[e.key] = await get(e.key, e.value);
        }),
      );
    }
    final bytes = await recipe.restore(data);
    if (!verifyWebGameBytes(originalSha256, recipe.originalLength, bytes)) {
      throw const FormatException('Restored world does not match catalog.');
    }
    return bytes;
  }

  Future<Uint8List> _read(
    String hash,
    int size,
    Future<Uint8List> Function() fetch,
  ) async {
    try {
      final stored = await cache.read(hash, byteLength: size);
      if (stored != null && verifyWebGameBytes(hash, size, stored)) {
        return stored;
      }
    } on Exception {
      // An unavailable disposable cache must not prevent verified playback.
    }
    final bytes = await fetch();
    if (!verifyWebGameBytes(hash, size, bytes)) {
      throw const FormatException('Shared resource failed integrity check.');
    }
    try {
      await cache.write(hash, bytes);
    } on Exception {
      // The object has already been verified, e.g. device storage may be full.
    }
    return bytes;
  }
}
