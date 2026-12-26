import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/telegram_session.dart';

/// Persists sensitive Telegram credentials, session auth key, and optional
/// client-side encryption passphrase using the OS keychain/keystore.
class SecurePrefsService {
  static const _sessionKey = 'ferrogram_session_v1';
  static const _passphraseKey = 'ferrogram_encryption_passphrase_v1';
  static const _encryptByDefaultKey = 'ferrogram_encrypt_default_v1';
  static const _darkModeKey = 'ferrogram_dark_mode_v1';
  static const _themeModeKey = 'ferrogram_theme_mode_v1';
  static const _gridViewKey = 'ferrogram_grid_view_v1';
  static const _maxConcurrentTransfersKey = 'ferrogram_max_concurrent_transfers_v1';

  final FlutterSecureStorage _storage = const FlutterSecureStorage();

  Future<String?> _safeRead(String key) async {
    try {
      return await _storage.read(key: key);
    } catch (_) {
      return null;
    }
  }

  Future<void> _safeWrite(String key, String value) async {
    try {
      await _storage.write(key: key, value: value);
    } catch (_) {}
  }

  Future<void> _safeDelete(String key) async {
    try {
      await _storage.delete(key: key);
    } catch (_) {}
  }

  Future<TelegramSessionData?> loadSession() async {
    final raw = await _safeRead(_sessionKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return TelegramSessionData.decode(raw);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveSession(TelegramSessionData session) {
    return _safeWrite(_sessionKey, session.encode());
  }

  Future<void> clearSession() {
    return _safeDelete(_sessionKey);
  }

  Future<String?> loadPassphrase() {
    return _safeRead(_passphraseKey);
  }

  Future<void> savePassphrase(String? passphrase) {
    if (passphrase == null || passphrase.isEmpty) {
      return _safeDelete(_passphraseKey);
    }
    return _safeWrite(_passphraseKey, passphrase);
  }

  Future<bool> loadEncryptByDefault() async {
    final raw = await _safeRead(_encryptByDefaultKey);
    return raw == 'true';
  }

  Future<void> saveEncryptByDefault(bool enabled) {
    return _safeWrite(_encryptByDefaultKey, enabled ? 'true' : 'false');
  }

  Future<ThemeMode> loadThemeMode() async {
    final raw = await _safeRead(_themeModeKey);
    switch (raw) {
      case 'system':
        return ThemeMode.system;
      case 'light':
        return ThemeMode.light;
      case 'dark':
        return ThemeMode.dark;
    }
    // Migrate seamlessly from the legacy boolean dark mode setting.
    final legacyDark = await _safeRead(_darkModeKey);
    if (legacyDark == 'false') return ThemeMode.light;
    return ThemeMode.dark;
  }

  Future<void> saveThemeMode(ThemeMode mode) {
    return _safeWrite(_themeModeKey, mode.name);
  }

  Future<bool> loadGridView() async {
    final raw = await _safeRead(_gridViewKey);
    return raw == 'true';
  }

  Future<void> saveGridView(bool isGrid) {
    return _safeWrite(_gridViewKey, isGrid ? 'true' : 'false');
  }

  Future<int> loadMaxConcurrentTransfers() async {
    final raw = await _safeRead(_maxConcurrentTransfersKey);
    final parsed = raw == null ? null : int.tryParse(raw);
    if (parsed == null) return 4;
    return parsed.clamp(1, 6);
  }

  Future<void> saveMaxConcurrentTransfers(int value) {
    return _safeWrite(_maxConcurrentTransfersKey, value.clamp(1, 6).toString());
  }
}
