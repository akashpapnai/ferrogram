import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:image/image.dart' as img;

class GeneratedThumbnail {
  const GeneratedThumbnail({
    required this.bytes,
    required this.width,
    required this.height,
  });

  final Uint8List bytes;
  final int width;
  final int height;
}

/// Generates small JPEG thumbnails (<= 320px, < 200 KB) off the UI isolate for
/// attaching to TDLib `InputDocument` uploads so grids load instantaneously
/// without downloading full-resolution photos.
class ThumbnailService {
  static const int maxDimension = 320;
  static const int maxBytes = 190 * 1024; // TDLib limit is 200 KB.
  static const int maxSourceBytes = 40 * 1024 * 1024;

  static Future<GeneratedThumbnail?> generateJpegFromFile(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      final size = await file.length();
      if (size <= 0 || size > maxSourceBytes) return null;

      // Use native C/C++/platform JPEG decoding & resizing on mobile/macOS
      // (dramatically faster than pure-Dart decode for 12–20 MP photos).
      if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
        for (final quality in const [75, 55, 35]) {
          try {
            final bytes = await FlutterImageCompress.compressWithFile(
              path,
              minWidth: maxDimension,
              minHeight: maxDimension,
              quality: quality,
              format: CompressFormat.jpeg,
              keepExif: false,
            );
            if (bytes != null && bytes.isNotEmpty && bytes.length <= maxBytes) {
              return GeneratedThumbnail(
                bytes: bytes,
                width: maxDimension,
                height: maxDimension,
              );
            }
          } catch (_) {
            break;
          }
        }
      }

      return await Isolate.run(() => _encodeInIsolate(path));
    } catch (_) {
      return null;
    }
  }

  static GeneratedThumbnail? _encodeInIsolate(String path) {
    try {
      final sourceBytes = File(path).readAsBytesSync();
      final decoded = img.decodeImage(sourceBytes);
      if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
        return null;
      }

      // Normalize EXIF orientation before resizing.
      final oriented = img.bakeOrientation(decoded);
      final longest =
          oriented.width > oriented.height ? oriented.width : oriented.height;
      final resized = longest > maxDimension
          ? img.copyResize(
              oriented,
              width: oriented.width >= oriented.height ? maxDimension : null,
              height: oriented.height > oriented.width ? maxDimension : null,
              interpolation: img.Interpolation.linear,
            )
          : oriented;

      for (final quality in const [75, 60, 45, 30]) {
        final encoded = img.encodeJpg(resized, quality: quality);
        if (encoded.length <= maxBytes) {
          return GeneratedThumbnail(
            bytes: encoded,
            width: resized.width,
            height: resized.height,
          );
        }
      }
      return null;
    } catch (_) {
      return null;
    }
  }
}
