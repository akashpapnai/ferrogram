import 'dart:io';

import 'package:flutter/services.dart';

/// Wrapper around native biometric authentication (Android `BiometricPrompt`
/// on API 28+, and optional plugins/bridges on other platforms).
///
/// Fails gracefully to `false` when biometrics aren't available or wired on
/// the current platform so PIN unlock always remains functional.
class BiometricService {
  static const MethodChannel _channel =
      MethodChannel('com.ferrogram.ferrogram/biometrics');

  Future<bool> isAvailable() async {
    if (!Platform.isAndroid && !Platform.isIOS && !Platform.isMacOS) {
      return false;
    }
    try {
      final result = await _channel.invokeMethod<bool>('isAvailable');
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> authenticate({
    String reason = 'Unlock FerroGram',
  }) async {
    try {
      final result = await _channel.invokeMethod<bool>(
        'authenticate',
        {'reason': reason},
      );
      return result ?? false;
    } catch (_) {
      return false;
    }
  }
}
