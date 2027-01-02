import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

/// Cross-platform Picture-in-Picture / floating mini-window controller.
/// - On Android (API 26+): invokes native `enterPictureInPictureMode`.
/// - On Linux/macOS/Windows: toggles a compact always-on-top window via
///   `window_manager`, restoring the previous size and always-on-top flag on exit.
class PipService {
  PipService._();

  static final PipService instance = PipService._();
  static const MethodChannel _androidChannel = MethodChannel(
    'com.ferrogram.ferrogram/pip',
  );

  bool _desktopPipActive = false;
  Size? _savedDesktopSize;
  bool? _savedAlwaysOnTop;
  VoidCallback? _onModeChanged;

  bool get isSupported =>
      Platform.isAndroid ||
      Platform.isLinux ||
      Platform.isMacOS ||
      Platform.isWindows;

  bool get isDesktopPipActive => _desktopPipActive;

  void attachAndroidListener(ValueChanged<bool> onChanged) {
    if (!Platform.isAndroid) return;
    _androidChannel.setMethodCallHandler((call) async {
      if (call.method == 'onPipModeChanged') {
        final inPip = call.arguments == true;
        onChanged(inPip);
      }
    });
  }

  void detachAndroidListener() {
    if (!Platform.isAndroid) return;
    _androidChannel.setMethodCallHandler(null);
  }

  Future<bool> toggle({
    double aspectRatio = 16 / 9,
    ValueChanged<bool>? onDesktopPipChanged,
  }) async {
    if (Platform.isAndroid) {
      return _enterAndroidPip(aspectRatio);
    }
    if (Platform.isLinux || Platform.isMacOS || Platform.isWindows) {
      final next = await _toggleDesktopPip(aspectRatio);
      onDesktopPipChanged?.call(next);
      return next;
    }
    return false;
  }

  Future<void> exitDesktopIfActive() async {
    if (!_desktopPipActive) return;
    await _exitDesktopPip();
  }

  Future<bool> _enterAndroidPip(double aspectRatio) async {
    try {
      final safeRatio = aspectRatio.isFinite && aspectRatio > 0
          ? aspectRatio.clamp(0.42, 2.38)
          : 16 / 9;
      final num = (safeRatio * 100).round();
      final den = 100;
      final ok = await _androidChannel.invokeMethod<bool>('enterPip', {
        'numerator': num,
        'denominator': den,
      });
      return ok ?? false;
    } catch (e) {
      debugPrint('Android PiP failed: $e');
      return false;
    }
  }

  Future<bool> _toggleDesktopPip(double aspectRatio) async {
    if (_desktopPipActive) {
      await _exitDesktopPip();
      return false;
    }
    try {
      _savedDesktopSize = await windowManager.getSize();
      _savedAlwaysOnTop = await windowManager.isAlwaysOnTop();
      final safeRatio = aspectRatio.isFinite && aspectRatio > 0
          ? aspectRatio.clamp(0.6, 2.4)
          : 16 / 9;
      const targetWidth = 420.0;
      final targetHeight = (targetWidth / safeRatio).clamp(220.0, 460.0);
      await windowManager.setAlwaysOnTop(true);
      await windowManager.setSize(Size(targetWidth, targetHeight));
      _desktopPipActive = true;
      _onModeChanged?.call();
      return true;
    } catch (e) {
      debugPrint('Desktop mini-window PiP failed: $e');
      return false;
    }
  }

  Future<void> _exitDesktopPip() async {
    try {
      if (_savedAlwaysOnTop != null) {
        await windowManager.setAlwaysOnTop(_savedAlwaysOnTop!);
      } else {
        await windowManager.setAlwaysOnTop(false);
      }
      if (_savedDesktopSize != null) {
        await windowManager.setSize(_savedDesktopSize!);
      }
    } catch (e) {
      debugPrint('Desktop mini-window restore failed: $e');
    } finally {
      _desktopPipActive = false;
      _savedDesktopSize = null;
      _savedAlwaysOnTop = null;
      _onModeChanged?.call();
    }
  }
}
