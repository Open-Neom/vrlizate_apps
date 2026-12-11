import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// Pure-Dart metadata parsed from a Khronos KTX 2.0 header + DFD, usable from
/// both Flutter hosts and pure-Dart CLI tools without importing `dart:ui`.
final class VrlwKtx2HeaderInfo {
  const VrlwKtx2HeaderInfo({
    required this.width,
    required this.height,
    required this.levelCount,
    required this.faceCount,
    required this.layerCount,
    required this.pixelDepth,
    required this.vkFormat,
    required this.supercompressionScheme,
    required this.dfdColorModel,
    required this.isUniversalBlockPayload,
    required this.estimatedGpuVramBytes,
    this.isLzSupercompressed = false,
    this.estimatedUncompressedVramBytes = 0,
  });

  final int width;
  final int height;
  final int levelCount;
  final int faceCount;
  final int layerCount;
  final int pixelDepth;
  final int vkFormat;
  final int supercompressionScheme;
  final int dfdColorModel;
  final bool isUniversalBlockPayload;
  final bool isLzSupercompressed;
  final int estimatedGpuVramBytes;
  final int estimatedUncompressedVramBytes;

  bool get isSupportedRuntime2dTexture =>
      faceCount == 1 &&
      layerCount <= 1 &&
      pixelDepth <= 1 &&
      width >= 1 &&
      height >= 1 &&
      supercompressionScheme >= 0 &&
      supercompressionScheme <= 3 &&
      (isUniversalBlockPayload ||
          dfdColorModel == 166 ||
          dfdColorModel == 163 ||
          vkFormat == 37 ||
          vkFormat == 43);
}

/// Portable world (`VRLW` v1) texture decoder policy:
/// - **Base `worlds.local` (`allowKtx2Textures: false`):** rejects
///   `texture.ktx2` before any image codec or GPU allocation runs.
/// - **`worlds.ktx2` capability (`allowKtx2Textures: true` in `vrlizate.worlds.v1`):**
///   admits 2D `texture.ktx2` (`UASTC`, `ETC1S`, RGBA8, and `universal/1` 4x4
///   block payloads), validating header geometry and returning hardware
///   block-compressed VRAM estimates (`ASTC 4x4` / `ETC2` / `BC`).
abstract final class VrlwTexturePolicy {
  static const int maxKtx2Dimension = 2048;

  static const List<int> _ktx2Magic = <int>[
    0xAB, 0x4B, 0x54, 0x58, 0x20, 0x32, 0x30, 0xBB, 0x0D, 0x0A, 0x1A, 0x0A, //
  ];
  static const String _blockFormatKey = 'fsBlockFormat';
  static const String _blockFormatUniversal = 'universal/1';
  static const String _supercompressKey = 'fsSupercompress';
  static const String _supercompressLz = 'lz/1';

  static void validateDecoder(
    String resourceType, {
    bool allowKtx2Textures = false,
  }) {
    if (resourceType == 'texture.ktx2' && !allowKtx2Textures) {
      throw const FormatException(
        'The mobile VRLW renderer cannot decode texture.ktx2 yet. '
        'Export this texture or panorama as PNG, JPEG or RGBA8. '
        'environment.ktx2 remains supported for pre-baked environments.',
      );
    }
  }

  /// Validates decoded `texture.ktx2` container bytes for `vrlizate.worlds.v1`
  /// (`worlds.ktx2`) and returns parsed header + GPU VRAM accounting.
  static VrlwKtx2HeaderInfo validateKtx2Payload(
    Uint8List bytes, {
    int? declaredWidth,
    int? declaredHeight,
    int maxDimension = maxKtx2Dimension,
  }) {
    final info = _inspectKtx2Header(bytes);
    if (!info.isSupportedRuntime2dTexture) {
      throw FormatException(
        'Unsupported VRLW texture.ktx2 payload '
        '(dfd=${info.dfdColorModel}, vk=${info.vkFormat}, faces=${info.faceCount}).',
      );
    }
    if (info.width > maxDimension || info.height > maxDimension) {
      throw FormatException(
        'VRLW texture.ktx2 (${info.width}x${info.height}) exceeds '
        'max dimension $maxDimension.',
      );
    }
    if (declaredWidth != null && declaredWidth != info.width) {
      throw FormatException(
        'VRLW texture.ktx2 width (${info.width}) does not match '
        'declared resource width ($declaredWidth).',
      );
    }
    if (declaredHeight != null && declaredHeight != info.height) {
      throw FormatException(
        'VRLW texture.ktx2 height (${info.height}) does not match '
        'declared resource height ($declaredHeight).',
      );
    }
    return info;
  }

  static VrlwKtx2HeaderInfo _inspectKtx2Header(Uint8List bytes) {
    if (bytes.length < 80) {
      throw const FormatException('KTX2 texture is truncated (< 80 bytes).');
    }
    for (var i = 0; i < _ktx2Magic.length; i++) {
      if (bytes[i] != _ktx2Magic[i]) {
        throw const FormatException('Invalid KTX2 magic identifier.');
      }
    }
    final data = ByteData.sublistView(bytes);
    final vkFormat = data.getUint32(12, Endian.little);
    final width = data.getUint32(20, Endian.little);
    final rawHeight = data.getUint32(24, Endian.little);
    final height = rawHeight == 0 ? 1 : rawHeight;
    final pixelDepth = data.getUint32(28, Endian.little);
    final layerCount = data.getUint32(32, Endian.little);
    final faceCount = data.getUint32(36, Endian.little);
    final rawLevels = data.getUint32(40, Endian.little);
    final levelCount = rawLevels == 0 ? 1 : rawLevels;
    final supercompression = data.getUint32(44, Endian.little);
    if (supercompression > 3) {
      throw FormatException(
        'Unsupported KTX2 supercompression scheme: $supercompression.',
      );
    }
    if (width < 1 || width > 16384 || height < 1 || height > 16384) {
      throw FormatException('Implausible KTX2 dimensions: ${width}x$height.');
    }

    final levelIndexEnd = 80 + levelCount * 24;
    if (bytes.length < levelIndexEnd) {
      throw const FormatException('Truncated KTX2 level index.');
    }
    for (var i = 0; i < levelCount; i++) {
      final entry = 80 + i * 24;
      final offsetLow = data.getUint32(entry, Endian.little);
      final offsetHigh = data.getUint32(entry + 4, Endian.little);
      final lenLow = data.getUint32(entry + 8, Endian.little);
      final lenHigh = data.getUint32(entry + 12, Endian.little);
      if (offsetHigh != 0 ||
          lenHigh != 0 ||
          offsetLow + lenLow > bytes.length) {
        throw const FormatException('KTX2 mip level payload out of bounds.');
      }
    }

    final dfdOffset = data.getUint32(48, Endian.little);
    final dfdLength = data.getUint32(52, Endian.little);
    var dfdColorModel = 0;
    if (dfdLength > 0) {
      if (dfdOffset + dfdLength > bytes.length || dfdLength < 16) {
        throw const FormatException('Malformed KTX2 Data Format Descriptor.');
      }
      dfdColorModel = bytes[dfdOffset + 12];
    }

    final kvdOffset = data.getUint32(56, Endian.little);
    final kvdLength = data.getUint32(60, Endian.little);
    var isUniversal = false;
    var isLzSupercompressed = false;
    if (kvdLength > 0) {
      if (kvdOffset + kvdLength > bytes.length) {
        throw const FormatException('Malformed KTX2 Key/Value section.');
      }
      final kvs = _decodeKeyValues(
        Uint8List.sublistView(bytes, kvdOffset, kvdOffset + kvdLength),
      );
      final marker = kvs[_blockFormatKey];
      if (marker != null && utf8.decode(marker) == _blockFormatUniversal) {
        isUniversal = true;
      }
      final sc = kvs[_supercompressKey];
      if (sc != null && utf8.decode(sc) == _supercompressLz) {
        isLzSupercompressed = true;
      }
    }

    final blockCompressed =
        isUniversal || dfdColorModel == 166 || dfdColorModel == 163;
    var vramBytes = 0;
    var uncompressedVramBytes = 0;
    for (var level = 0; level < levelCount; level++) {
      final mw = math.max(1, width >> level);
      final mh = math.max(1, height >> level);
      uncompressedVramBytes += mw * mh * 4;
      if (blockCompressed) {
        final bx = (mw + 3) >> 2;
        final by = (mh + 3) >> 2;
        vramBytes += bx * by * 16;
      } else {
        vramBytes += mw * mh * 4;
      }
    }

    return VrlwKtx2HeaderInfo(
      width: width,
      height: height,
      levelCount: levelCount,
      faceCount: faceCount,
      layerCount: layerCount,
      pixelDepth: pixelDepth,
      vkFormat: vkFormat,
      supercompressionScheme: supercompression,
      dfdColorModel: dfdColorModel,
      isUniversalBlockPayload: isUniversal,
      isLzSupercompressed: isLzSupercompressed,
      estimatedGpuVramBytes: vramBytes,
      estimatedUncompressedVramBytes: uncompressedVramBytes,
    );
  }

  static Map<String, Uint8List> _decodeKeyValues(Uint8List kvd) {
    final out = <String, Uint8List>{};
    final bd = ByteData.sublistView(kvd);
    var offset = 0;
    while (offset + 4 <= kvd.length) {
      final len = bd.getUint32(offset, Endian.little);
      offset += 4;
      if (len == 0 || offset + len > kvd.length) break;
      final entry = Uint8List.sublistView(kvd, offset, offset + len);
      final nul = entry.indexOf(0);
      if (nul >= 0) {
        final key = utf8.decode(Uint8List.sublistView(entry, 0, nul));
        out[key] = Uint8List.sublistView(entry, nul + 1);
      }
      offset = (offset + len + 3) & ~3;
    }
    return out;
  }
}
