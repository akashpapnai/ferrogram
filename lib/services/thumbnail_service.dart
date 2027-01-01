import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'desktop_video_controller.dart';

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
  static const MethodChannel _mediaThumbChannel = MethodChannel(
    'com.ferrogram.ferrogram/media_thumbnail',
  );
  static const int maxDimension = 320;
  static const int maxBytes = 190 * 1024; // TDLib limit is 200 KB.
  static const int maxSourceBytes = 40 * 1024 * 1024;

  /// Captures a scaled JPEG thumbnail from a local video file or HTTP stream
  /// URI on Android using native `MediaMetadataRetriever` off the UI thread.
  /// Returns `(width, height)` on success, or `null` if unavailable/failed.
  static Future<({int width, int height})?> captureVideoThumbnailToFile({
    required String source,
    required String outputPath,
    int maxSize = maxDimension,
    int maxOutputBytes = maxBytes,
  }) async {
    if (!Platform.isAndroid || source.isEmpty || outputPath.isEmpty) {
      return null;
    }
    try {
      final res = await _mediaThumbChannel.invokeMapMethod<String, dynamic>(
        'captureVideoThumbnail',
        {
          'source': source,
          'outputPath': outputPath,
          'maxSize': maxSize,
          'maxBytes': maxOutputBytes,
        },
      );
      if (res == null) return null;
      final width = (res['width'] as num?)?.toInt() ?? 0;
      final height = (res['height'] as num?)?.toInt() ?? 0;
      if (width <= 0 || height <= 0) return null;
      final outFile = File(outputPath);
      if (!await outFile.exists() || await outFile.length() == 0) return null;
      return (width: width, height: height);
    } on MissingPluginException {
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Generates a small JPEG thumbnail from a local video file for attaching
  /// to TDLib uploads so all devices render video thumbnails instantaneously.
  static Future<GeneratedThumbnail?> generateVideoThumbnailJpeg(
    String path,
  ) async {
    if (!Platform.isAndroid && !Platform.isLinux) return null;
    File? tempOut;
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      final tempDir = await getTemporaryDirectory();
      final stagingDir = Directory(
        p.join(tempDir.path, 'ferrogram_tdlib_staging'),
      );
      await stagingDir.create(recursive: true);
      tempOut = File(
        p.join(
          stagingDir.path,
          'vthumb_${DateTime.now().microsecondsSinceEpoch}.jpg',
        ),
      );
      var width = maxDimension;
      var height = maxDimension;
      if (Platform.isAndroid) {
        final dims = await captureVideoThumbnailToFile(
          source: path,
          outputPath: tempOut.path,
        );
        if (dims == null) return null;
        width = dims.width;
        height = dims.height;
      } else {
        final captured = await DesktopVideoController.captureThumbnail(
          Uri.file(path),
          tempOut.path,
        );
        if (!captured) return null;
      }
      if (!await tempOut.exists()) return null;
      final bytes = await tempOut.readAsBytes();
      if (bytes.isEmpty || bytes.length > maxBytes) return null;
      return GeneratedThumbnail(
        bytes: bytes,
        width: width,
        height: height,
      );
    } catch (_) {
      return null;
    } finally {
      try {
        if (tempOut != null && await tempOut.exists()) {
          await tempOut.delete();
        }
      } catch (_) {}
    }
  }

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
