import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Represents an image extracted from the OS clipboard.
class ClipboardImageData {
  const ClipboardImageData({
    required this.bytes,
    required this.extension,
    required this.mimeType,
  });

  final Uint8List bytes;
  final String extension;
  final String mimeType;
}

/// Cross-platform helper to inspect and extract images from the system clipboard.
/// Returns `null` gracefully when no image is present or clipboard tools are
/// unavailable on the current platform.
class ClipboardImageService {
  static const MethodChannel _androidChannel = MethodChannel(
    'com.ferrogram.ferrogram/clipboard_image',
  );

  static Future<ClipboardImageData?> readImage() async {
    try {
      if (Platform.isAndroid) {
        return await _readAndroid();
      }
      if (Platform.isLinux) {
        return await _readLinux();
      }
      if (Platform.isMacOS) {
        return await _readMacOs();
      }
      if (Platform.isWindows) {
        return await _readWindows();
      }
    } catch (e) {
      debugPrint('Clipboard image read skipped: $e');
    }
    return null;
  }

  static Future<ClipboardImageData?> _readAndroid() async {
    final result = await _androidChannel.invokeMethod<Map<Object?, Object?>>(
      'readImage',
    );
    if (result == null) return null;
    final bytes = result['bytes'];
    if (bytes is! Uint8List || bytes.isEmpty) return null;
    final mime = (result['mimeType'] as String?) ?? 'image/png';
    final ext = _extensionForMime(mime);
    return ClipboardImageData(bytes: bytes, extension: ext, mimeType: mime);
  }

  static Future<ClipboardImageData?> _readLinux() async {
    // Prefer Wayland `wl-paste` when WAYLAND_DISPLAY is active.
    final isWayland = (Platform.environment['WAYLAND_DISPLAY'] ?? '').isNotEmpty;
    if (isWayland) {
      final png = await _runBinaryStdout('wl-paste', ['--type', 'image/png']);
      if (_isValidImageBytes(png)) {
        return ClipboardImageData(
          bytes: png!,
          extension: 'png',
          mimeType: 'image/png',
        );
      }
      final jpg = await _runBinaryStdout('wl-paste', ['--type', 'image/jpeg']);
      if (_isValidImageBytes(jpg)) {
        return ClipboardImageData(
          bytes: jpg!,
          extension: 'jpg',
          mimeType: 'image/jpeg',
        );
      }
    }

    // X11 fallback via `xclip`.
    final xPng = await _runBinaryStdout('xclip', [
      '-selection',
      'clipboard',
      '-t',
      'image/png',
      '-o',
    ]);
    if (_isValidImageBytes(xPng)) {
      return ClipboardImageData(
        bytes: xPng!,
        extension: 'png',
        mimeType: 'image/png',
      );
    }
    final xJpg = await _runBinaryStdout('xclip', [
      '-selection',
      'clipboard',
      '-t',
      'image/jpeg',
      '-o',
    ]);
    if (_isValidImageBytes(xJpg)) {
      return ClipboardImageData(
        bytes: xJpg!,
        extension: 'jpg',
        mimeType: 'image/jpeg',
      );
    }

    // Try wl-paste even without WAYLAND_DISPLAY (some compositors unset it).
    if (!isWayland) {
      final png = await _runBinaryStdout('wl-paste', ['--type', 'image/png']);
      if (_isValidImageBytes(png)) {
        return ClipboardImageData(
          bytes: png!,
          extension: 'png',
          mimeType: 'image/png',
        );
      }
    }
    return null;
  }

  static Future<ClipboardImageData?> _readMacOs() async {
    final direct = await _runBinaryStdout('pngpaste', ['-']);
    if (_isValidImageBytes(direct)) {
      return ClipboardImageData(
        bytes: direct!,
        extension: 'png',
        mimeType: 'image/png',
      );
    }

    final tempDir = await getTemporaryDirectory();
    final outPath = p.join(
      tempDir.path,
      'fg_clip_${DateTime.now().microsecondsSinceEpoch}.png',
    );
    final script =
        'try\n'
        '  set imgData to the clipboard as «class PNGf»\n'
        '  set f to open for access POSIX file "$outPath" with write permission\n'
        '  set eof f to 0\n'
        '  write imgData to f\n'
        '  close access f\n'
        'on error\n'
        '  return ""\n'
        'end try';
    try {
      final res = await Process.run('osascript', ['-e', script]);
      final file = File(outPath);
      if (res.exitCode == 0 && await file.exists()) {
        final bytes = await file.readAsBytes();
        await file.delete();
        if (_isValidImageBytes(bytes)) {
          return ClipboardImageData(
            bytes: bytes,
            extension: 'png',
            mimeType: 'image/png',
          );
        }
      }
    } catch (_) {
    } finally {
      try {
        final file = File(outPath);
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
    return null;
  }

  static Future<ClipboardImageData?> _readWindows() async {
    final tempDir = await getTemporaryDirectory();
    final outPath = p.join(
      tempDir.path,
      'fg_clip_${DateTime.now().microsecondsSinceEpoch}.png',
    );
    final escaped = outPath.replaceAll("'", "''");
    final ps =
        "Add-Type -AssemblyName System.Windows.Forms; "
        "\$img = [System.Windows.Forms.Clipboard]::GetImage(); "
        "if (\$img -ne \$null) { \$img.Save('$escaped', [System.Drawing.Imaging.ImageFormat]::Png); \$img.Dispose() }";
    try {
      final res = await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        ps,
      ]);
      final file = File(outPath);
      if (res.exitCode == 0 && await file.exists()) {
        final bytes = await file.readAsBytes();
        await file.delete();
        if (_isValidImageBytes(bytes)) {
          return ClipboardImageData(
            bytes: bytes,
            extension: 'png',
            mimeType: 'image/png',
          );
        }
      }
    } catch (_) {
    } finally {
      try {
        final file = File(outPath);
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
    return null;
  }

  static Future<Uint8List?> _runBinaryStdout(
    String executable,
    List<String> args,
  ) async {
    try {
      final process = await Process.start(executable, args);
      final chunks = <int>[];
      await for (final data in process.stdout) {
        chunks.addAll(data);
        // Safety cap at 25 MB.
        if (chunks.length > 25 * 1024 * 1024) {
          process.kill();
          return null;
        }
      }
      final code = await process.exitCode;
      if (code != 0 || chunks.isEmpty) return null;
      return Uint8List.fromList(chunks);
    } catch (_) {
      return null;
    }
  }

  static bool _isValidImageBytes(Uint8List? bytes) {
    if (bytes == null || bytes.length < 8) return false;
    // PNG signature or JPEG SOI marker.
    final isPng =
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47;
    final isJpg = bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF;
    final isGif = bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46;
    final isWebp =
        bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50;
    return isPng || isJpg || isGif || isWebp;
  }

  static String _extensionForMime(String mime) {
    final lower = mime.toLowerCase();
    if (lower.contains('jpeg') || lower.contains('jpg')) return 'jpg';
    if (lower.contains('webp')) return 'webp';
    if (lower.contains('gif')) return 'gif';
    return 'png';
  }
}
