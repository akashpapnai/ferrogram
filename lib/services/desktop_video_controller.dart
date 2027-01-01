import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Lightweight Dart controller for the native Linux GStreamer video player
/// (`com.ferrogram.ferrogram/desktop_video`).
class DesktopVideoController extends ChangeNotifier {
  DesktopVideoController._({
    required this.playerId,
    required this.textureId,
  });

  static const MethodChannel _channel =
      MethodChannel('com.ferrogram.ferrogram/desktop_video');

  static bool get isSupported => Platform.isLinux || Platform.isWindows;

  final int playerId;
  final int textureId;

  Timer? _pollTimer;
  bool _disposed = false;
  bool _polling = false;

  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  Duration buffered = Duration.zero;
  int videoWidth = 0;
  int videoHeight = 0;
  bool isPlaying = true;
  bool isBuffering = true;
  bool isCompleted = false;
  double volume = 1.0;
  double playbackRate = 1.0;
  String? error;

  double get aspectRatio {
    if (videoWidth > 0 && videoHeight > 0) {
      return videoWidth / videoHeight;
    }
    return 16 / 9;
  }

  static Future<DesktopVideoController> openUri(Uri uri) async {
    final res = await _channel.invokeMapMethod<String, dynamic>(
      'create',
      {'uri': uri.toString()},
    );
    if (res == null || res['playerId'] == null || res['textureId'] == null) {
      throw PlatformException(
        code: 'CREATE_FAILED',
        message: 'Failed to create desktop video player.',
      );
    }
    final ctrl = DesktopVideoController._(
      playerId: (res['playerId'] as num).toInt(),
      textureId: (res['textureId'] as num).toInt(),
    );
    ctrl._startPolling();
    return ctrl;
  }

  static Future<DesktopVideoController> openFile(File file) {
    return openUri(Uri.file(file.path));
  }

  static Future<bool> captureThumbnail(Uri uri, String outputPath) async {
    final controller = await openUri(uri);
    try {
      final deadline = DateTime.now().add(const Duration(seconds: 15));
      while ((controller.videoWidth == 0 || controller.videoHeight == 0) &&
          controller.error == null &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await controller._pollState();
      }
      if (controller.videoWidth == 0 || controller.videoHeight == 0) {
        return false;
      }
      // Skip likely black intro frames on videos longer than 2 seconds.
      if (controller.duration > const Duration(seconds: 2)) {
        try {
          await controller.seekTo(const Duration(seconds: 1));
          final seekDeadline = DateTime.now().add(const Duration(seconds: 3));
          while (controller.position < const Duration(milliseconds: 500) &&
              controller.error == null &&
              DateTime.now().isBefore(seekDeadline)) {
            await Future<void>.delayed(const Duration(milliseconds: 100));
            await controller._pollState();
          }
          await Future<void>.delayed(const Duration(milliseconds: 150));
        } catch (_) {
          // Fall back to the initial decoded frame if seeking is unsupported.
        }
      }
      return await _channel.invokeMethod<bool>('saveThumbnail', {
            'playerId': controller.playerId,
            'path': outputPath,
          }) ??
          false;
    } finally {
      controller.dispose();
    }
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => _pollState(),
    );
  }

  Future<void> _pollState() async {
    if (_disposed || _polling) return;
    _polling = true;
    try {
      final state = await _channel.invokeMapMethod<String, dynamic>(
        'getState',
        {'playerId': playerId},
      );
      if (_disposed || state == null) return;
      final nextPos =
          Duration(milliseconds: (state['positionMs'] as num?)?.toInt() ?? 0);
      final nextDur =
          Duration(milliseconds: (state['durationMs'] as num?)?.toInt() ?? 0);
      final nextBuf =
          Duration(milliseconds: (state['bufferedMs'] as num?)?.toInt() ?? 0);
      final nextW = (state['width'] as num?)?.toInt() ?? 0;
      final nextH = (state['height'] as num?)?.toInt() ?? 0;
      final nextPlaying = (state['isPlaying'] as bool?) ?? false;
      final nextBuffering = (state['isBuffering'] as bool?) ?? false;
      final nextCompleted = (state['isCompleted'] as bool?) ?? false;
      final nextErr = state['error'] as String?;

      if (nextPos != position ||
          nextDur != duration ||
          nextBuf != buffered ||
          nextW != videoWidth ||
          nextH != videoHeight ||
          nextPlaying != isPlaying ||
          nextBuffering != isBuffering ||
          nextCompleted != isCompleted ||
          nextErr != error) {
        position = nextPos;
        duration = nextDur;
        buffered = nextBuf;
        videoWidth = nextW;
        videoHeight = nextH;
        isPlaying = nextPlaying;
        isBuffering = nextBuffering;
        isCompleted = nextCompleted;
        error = nextErr;
        notifyListeners();
      }
    } catch (_) {
      // Ignore transient poll errors during teardown.
    } finally {
      _polling = false;
    }
  }

  Future<void> play() async {
    if (_disposed) return;
    isCompleted = false;
    isPlaying = true;
    notifyListeners();
    await _channel.invokeMethod<void>('play', {'playerId': playerId});
  }

  Future<void> pause() async {
    if (_disposed) return;
    isPlaying = false;
    notifyListeners();
    await _channel.invokeMethod<void>('pause', {'playerId': playerId});
  }

  Future<void> seekTo(Duration target) async {
    if (_disposed) return;
    final clampedMs = target.inMilliseconds < 0 ? 0 : target.inMilliseconds;
    position = Duration(milliseconds: clampedMs);
    isCompleted = false;
    notifyListeners();
    await _channel.invokeMethod<void>(
      'seekTo',
      {'playerId': playerId, 'positionMs': clampedMs},
    );
  }

  Future<void> setVolume(double next) async {
    if (_disposed) return;
    volume = next.clamp(0.0, 1.0);
    notifyListeners();
    await _channel.invokeMethod<void>(
      'setVolume',
      {'playerId': playerId, 'volume': volume},
    );
  }

  Future<void> setPlaybackRate(double rate) async {
    if (_disposed) return;
    playbackRate = rate.clamp(0.25, 4.0);
    notifyListeners();
    await _channel.invokeMethod<void>(
      'setPlaybackRate',
      {'playerId': playerId, 'rate': playbackRate},
    );
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _pollTimer?.cancel();
    _pollTimer = null;
    unawaited(
      _channel
          .invokeMethod<void>('dispose', {'playerId': playerId})
          .catchError((Object _) {}),
    );
    super.dispose();
  }
}
