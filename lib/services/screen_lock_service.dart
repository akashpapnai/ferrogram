import 'package:flutter/services.dart';

/// Listens for OS device screen-lock events over a platform method channel
/// (`com.ferrogram.ferrogram/screen_lock`).
///
/// Fails gracefully when a platform does not emit screen-lock events so
/// "Until screen lock" never falsely locks on normal app switches.
class ScreenLockService {
  ScreenLockService({MethodChannel? channel})
    : _channel = channel ?? _defaultChannel;

  static const MethodChannel _defaultChannel = MethodChannel(
    'com.ferrogram.ferrogram/screen_lock',
  );

  final MethodChannel _channel;

  void attach(VoidCallback onScreenLocked) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onScreenLocked') {
        onScreenLocked();
      }
    });
  }

  void detach() {
    _channel.setMethodCallHandler(null);
  }

  /// Returns `true` if the OS screen locked since the last check/clear, and
  /// resets the native pending flag.
  Future<bool> consumeScreenLocked() async {
    try {
      final result = await _channel.invokeMethod<bool>('consumeScreenLocked');
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Clears any pending native screen-lock flag (e.g. right after unlock).
  Future<void> clearPending() async {
    try {
      await _channel.invokeMethod<void>('clearPending');
    } catch (_) {}
  }
}
