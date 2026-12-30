import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/drive_item.dart';
import '../models/telegram_session.dart';
import '../theme/app_theme.dart';

/// Snapshot of user preferences preloaded before `runApp` so the very first
/// rendered frame already uses the user's saved theme, accent, and settings.
class PreloadedPrefs {
  const PreloadedPrefs({
    required this.themeMode,
    required this.accentTheme,
    required this.gridView,
    required this.maxConcurrentTransfers,
    required this.encryptByDefault,
    required this.passphrase,
    this.sortField = DriveSortField.name,
    this.sortAscending = true,
    this.deduplicateUploads = true,
    this.trashRetentionDays = 30,
    this.appLockEnabled = false,
    this.appLockTimeoutSeconds = 60,
    this.hasAppLockPin = false,
    this.biometricUnlockEnabled = false,
    this.desktopNotificationsEnabled = true,
    this.maxUploadBytesPerSec = 0,
    this.maxDownloadBytesPerSec = 0,
    this.transferScheduleEnabled = false,
    this.transferScheduleStartHour = 22,
    this.transferScheduleEndHour = 7,
    this.vaultFoldersJson,
    this.mcpServerEnabled = false,
  });

  final ThemeMode themeMode;
  final AppAccentTheme accentTheme;
  final bool gridView;
  final int maxConcurrentTransfers;
  final bool encryptByDefault;
  final String? passphrase;
  final DriveSortField sortField;
  final bool sortAscending;
  final bool deduplicateUploads;
  final int trashRetentionDays;
  final bool appLockEnabled;
  final int appLockTimeoutSeconds;
  final bool hasAppLockPin;
  final bool biometricUnlockEnabled;
  final bool desktopNotificationsEnabled;
  final int maxUploadBytesPerSec;
  final int maxDownloadBytesPerSec;
  final bool transferScheduleEnabled;
  final int transferScheduleStartHour;
  final int transferScheduleEndHour;
  final String? vaultFoldersJson;
  final bool mcpServerEnabled;
}

/// Persists sensitive Telegram credentials, session auth key, and optional
/// client-side encryption passphrase using the OS keychain/keystore.
class SecurePrefsService {
  SecurePrefsService({
    FlutterSecureStorage? storage,
    Future<File> Function()? fallbackFileProvider,
    bool? enableLinuxFallback,
  }) : _storage = storage ?? const FlutterSecureStorage(),
       _fallbackFileProvider = fallbackFileProvider ?? _defaultFallbackFile,
       _enableLinuxFallback = enableLinuxFallback ?? Platform.isLinux;

  static const int appLockUntilDeviceLock = -1;

  static const _fallbackFileName = 'secure_prefs_fallback.json';
  static const _sessionKey = 'ferrogram_session_v1';
  static const _passphraseKey = 'ferrogram_encryption_passphrase_v1';
  static const _encryptByDefaultKey = 'ferrogram_encrypt_default_v1';
  static const _darkModeKey = 'ferrogram_dark_mode_v1';
  static const _themeModeKey = 'ferrogram_theme_mode_v1';
  static const _accentThemeKey = 'ferrogram_accent_theme_v1';
  static const _gridViewKey = 'ferrogram_grid_view_v1';
  static const _maxConcurrentTransfersKey =
      'ferrogram_max_concurrent_transfers_v1';
  static const _sortFieldKey = 'ferrogram_sort_field_v1';
  static const _sortAscendingKey = 'ferrogram_sort_ascending_v1';
  static const _deduplicateUploadsKey = 'ferrogram_deduplicate_uploads_v1';
  static const _passphraseCheckKey = 'ferrogram_passphrase_check_v1';
  static const _trashRetentionDaysKey = 'ferrogram_trash_retention_days_v1';
  static const _appLockEnabledKey = 'ferrogram_app_lock_enabled_v1';
  static const _appLockPinHashKey = 'ferrogram_app_lock_pin_hash_v1';
  static const _appLockTimeoutKey = 'ferrogram_app_lock_timeout_seconds_v1';
  static const _biometricUnlockKey = 'ferrogram_biometric_unlock_v1';
  static const _desktopNotificationsKey = 'ferrogram_desktop_notifications_v1';
  static const _maxUploadBpsKey = 'ferrogram_max_upload_bps_v1';
  static const _maxDownloadBpsKey = 'ferrogram_max_download_bps_v1';
  static const _scheduleEnabledKey = 'ferrogram_transfer_schedule_enabled_v1';
  static const _scheduleStartHourKey = 'ferrogram_transfer_schedule_start_v1';
  static const _scheduleEndHourKey = 'ferrogram_transfer_schedule_end_v1';
  static const _vaultFoldersKey = 'ferrogram_vault_folders_v1';
  static const _mcpServerEnabledKey = 'ferrogram_mcp_server_enabled_v1';
  static const _mcpServerTokenKey = 'ferrogram_mcp_server_token_v1';
  static const _markdownReaderPrefsKey = 'ferrogram_markdown_reader_prefs_v1';

  final FlutterSecureStorage _storage;
  final Future<File> Function() _fallbackFileProvider;
  final bool _enableLinuxFallback;

  Map<String, String>? _fallbackCache;
  Future<void> _fallbackLock = Future<void>.value();

  static Future<File> _defaultFallbackFile() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, _fallbackFileName));
  }

  Future<T> _withFallbackLock<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _fallbackLock = _fallbackLock.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<Map<String, String>> _loadFallbackMapLocked() async {
    final cached = _fallbackCache;
    if (cached != null) return cached;
    try {
      final file = await _fallbackFileProvider();
      if (!await file.exists()) {
        return _fallbackCache = <String, String>{};
      }
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) {
        return _fallbackCache = <String, String>{};
      }
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final map = <String, String>{};
        decoded.forEach((k, v) {
          if (k is String && v is String) {
            map[k] = v;
          }
        });
        return _fallbackCache = map;
      }
    } catch (_) {}
    return _fallbackCache = <String, String>{};
  }

  Future<void> _saveFallbackMapLocked(Map<String, String> map) async {
    try {
      final file = await _fallbackFileProvider();
      if (map.isEmpty) {
        if (await file.exists()) {
          await file.delete();
        }
        return;
      }
      await file.parent.create(recursive: true);
      final tmpFile = File('${file.path}.tmp');
      await tmpFile.create();
      try {
        await Process.run('chmod', ['600', tmpFile.path]);
      } catch (_) {}
      await tmpFile.writeAsString(jsonEncode(map), flush: true);
      await tmpFile.rename(file.path);
    } catch (_) {}
  }

  Future<String?> _fallbackRead(String key) {
    return _withFallbackLock(() async {
      final map = await _loadFallbackMapLocked();
      return map[key];
    });
  }

  Future<void> _fallbackWrite(String key, String value) {
    return _withFallbackLock(() async {
      final map = await _loadFallbackMapLocked();
      map[key] = value;
      await _saveFallbackMapLocked(map);
    });
  }

  Future<void> _fallbackDelete(String key) {
    return _withFallbackLock(() async {
      final map = await _loadFallbackMapLocked();
      if (!map.containsKey(key)) return;
      map.remove(key);
      await _saveFallbackMapLocked(map);
    });
  }

  Future<String?> _safeRead(String key) async {
    try {
      final value = await _storage.read(key: key);
      if (value != null) return value;
    } catch (_) {}
    if (_enableLinuxFallback) {
      return _fallbackRead(key);
    }
    return null;
  }

  Future<void> _safeWrite(String key, String value) async {
    try {
      await _storage.write(key: key, value: value);
      if (_enableLinuxFallback) {
        // Remove any legacy fallback copy once the OS keyring succeeds.
        await _fallbackDelete(key);
      }
      return;
    } catch (_) {}
    if (_enableLinuxFallback) {
      await _fallbackWrite(key, value);
    }
  }

  Future<void> _safeDelete(String key) async {
    try {
      await _storage.delete(key: key);
    } catch (_) {}
    if (_enableLinuxFallback) {
      await _fallbackDelete(key);
    }
  }

  Future<PreloadedPrefs> loadStartupPrefs() async {
    final results = await Future.wait<Object?>([
      loadThemeMode(),
      loadAccentTheme(),
      loadGridView(),
      loadMaxConcurrentTransfers(),
      loadEncryptByDefault(),
      loadPassphrase(),
      loadSortField(),
      loadSortAscending(),
      loadDeduplicateUploads(),
      loadTrashRetentionDays(),
      loadAppLockEnabled(),
      loadAppLockTimeoutSeconds(),
      loadAppLockPinHash(),
      loadBiometricUnlockEnabled(),
      loadDesktopNotificationsEnabled(),
      loadMaxUploadBytesPerSec(),
      loadMaxDownloadBytesPerSec(),
      loadTransferScheduleEnabled(),
      loadTransferScheduleStartHour(),
      loadTransferScheduleEndHour(),
      loadVaultFoldersJson(),
      loadMcpServerEnabled(),
    ]);
    final pinHash = results[12] as String?;
    return PreloadedPrefs(
      themeMode: results[0]! as ThemeMode,
      accentTheme: results[1]! as AppAccentTheme,
      gridView: results[2]! as bool,
      maxConcurrentTransfers: results[3]! as int,
      encryptByDefault: results[4]! as bool,
      passphrase: results[5] as String?,
      sortField: results[6]! as DriveSortField,
      sortAscending: results[7]! as bool,
      deduplicateUploads: results[8]! as bool,
      trashRetentionDays: results[9]! as int,
      appLockEnabled: results[10]! as bool,
      appLockTimeoutSeconds: results[11]! as int,
      hasAppLockPin: pinHash != null && pinHash.isNotEmpty,
      biometricUnlockEnabled: results[13]! as bool,
      desktopNotificationsEnabled: results[14]! as bool,
      maxUploadBytesPerSec: results[15]! as int,
      maxDownloadBytesPerSec: results[16]! as int,
      transferScheduleEnabled: results[17]! as bool,
      transferScheduleStartHour: results[18]! as int,
      transferScheduleEndHour: results[19]! as int,
      vaultFoldersJson: results[20] as String?,
      mcpServerEnabled: results[21]! as bool,
    );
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

  Future<AppAccentTheme> loadAccentTheme() async {
    final raw = await _safeRead(_accentThemeKey);
    return AppAccentTheme.fromName(raw);
  }

  Future<void> saveAccentTheme(AppAccentTheme accent) {
    return _safeWrite(_accentThemeKey, accent.name);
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

  Future<DriveSortField> loadSortField() async {
    final raw = await _safeRead(_sortFieldKey);
    return DriveSortField.fromName(raw);
  }

  Future<void> saveSortField(DriveSortField field) {
    return _safeWrite(_sortFieldKey, field.name);
  }

  Future<bool> loadSortAscending() async {
    final raw = await _safeRead(_sortAscendingKey);
    if (raw == 'false') return false;
    return true;
  }

  Future<void> saveSortAscending(bool ascending) {
    return _safeWrite(_sortAscendingKey, ascending ? 'true' : 'false');
  }

  Future<bool> loadDeduplicateUploads() async {
    final raw = await _safeRead(_deduplicateUploadsKey);
    if (raw == 'false') return false;
    return true;
  }

  Future<void> saveDeduplicateUploads(bool enabled) {
    return _safeWrite(_deduplicateUploadsKey, enabled ? 'true' : 'false');
  }

  Future<String?> loadPassphraseCheck() {
    return _safeRead(_passphraseCheckKey);
  }

  Future<void> savePassphraseCheck(String? encodedCheck) {
    if (encodedCheck == null || encodedCheck.isEmpty) {
      return _safeDelete(_passphraseCheckKey);
    }
    return _safeWrite(_passphraseCheckKey, encodedCheck);
  }

  Future<int> loadTrashRetentionDays() async {
    final raw = await _safeRead(_trashRetentionDaysKey);
    final parsed = raw == null ? null : int.tryParse(raw);
    if (parsed == null) return 30;
    return parsed.clamp(0, 365);
  }

  Future<void> saveTrashRetentionDays(int days) {
    return _safeWrite(_trashRetentionDaysKey, days.clamp(0, 365).toString());
  }

  Future<bool> loadAppLockEnabled() async {
    final raw = await _safeRead(_appLockEnabledKey);
    return raw == 'true';
  }

  Future<void> saveAppLockEnabled(bool enabled) {
    return _safeWrite(_appLockEnabledKey, enabled ? 'true' : 'false');
  }

  Future<String?> loadAppLockPinHash() {
    return _safeRead(_appLockPinHashKey);
  }

  Future<void> saveAppLockPinHash(String? hash) {
    if (hash == null || hash.isEmpty) {
      return _safeDelete(_appLockPinHashKey);
    }
    return _safeWrite(_appLockPinHashKey, hash);
  }

  Future<int> loadAppLockTimeoutSeconds() async {
    final raw = await _safeRead(_appLockTimeoutKey);
    final parsed = raw == null ? null : int.tryParse(raw);
    if (parsed == null) return 60;
    if (parsed == appLockUntilDeviceLock) return appLockUntilDeviceLock;
    return parsed.clamp(0, 3600);
  }

  Future<void> saveAppLockTimeoutSeconds(int seconds) {
    final value = seconds == appLockUntilDeviceLock
        ? appLockUntilDeviceLock
        : seconds.clamp(0, 3600);
    return _safeWrite(_appLockTimeoutKey, value.toString());
  }

  Future<bool> loadBiometricUnlockEnabled() async {
    return (await _safeRead(_biometricUnlockKey)) == 'true';
  }

  Future<void> saveBiometricUnlockEnabled(bool enabled) {
    return _safeWrite(_biometricUnlockKey, enabled ? 'true' : 'false');
  }

  Future<bool> loadDesktopNotificationsEnabled() async {
    final raw = await _safeRead(_desktopNotificationsKey);
    return raw != 'false';
  }

  Future<void> saveDesktopNotificationsEnabled(bool enabled) {
    return _safeWrite(_desktopNotificationsKey, enabled ? 'true' : 'false');
  }

  Future<int> loadMaxUploadBytesPerSec() async {
    final parsed = int.tryParse(await _safeRead(_maxUploadBpsKey) ?? '');
    return (parsed == null || parsed < 0) ? 0 : parsed;
  }

  Future<void> saveMaxUploadBytesPerSec(int bps) {
    return _safeWrite(_maxUploadBpsKey, (bps < 0 ? 0 : bps).toString());
  }

  Future<int> loadMaxDownloadBytesPerSec() async {
    final parsed = int.tryParse(await _safeRead(_maxDownloadBpsKey) ?? '');
    return (parsed == null || parsed < 0) ? 0 : parsed;
  }

  Future<void> saveMaxDownloadBytesPerSec(int bps) {
    return _safeWrite(_maxDownloadBpsKey, (bps < 0 ? 0 : bps).toString());
  }

  Future<bool> loadTransferScheduleEnabled() async {
    return (await _safeRead(_scheduleEnabledKey)) == 'true';
  }

  Future<void> saveTransferScheduleEnabled(bool enabled) {
    return _safeWrite(_scheduleEnabledKey, enabled ? 'true' : 'false');
  }

  Future<int> loadTransferScheduleStartHour() async {
    final parsed = int.tryParse(await _safeRead(_scheduleStartHourKey) ?? '');
    return parsed == null ? 22 : parsed.clamp(0, 23);
  }

  Future<void> saveTransferScheduleStartHour(int hour) {
    return _safeWrite(_scheduleStartHourKey, hour.clamp(0, 23).toString());
  }

  Future<int> loadTransferScheduleEndHour() async {
    final parsed = int.tryParse(await _safeRead(_scheduleEndHourKey) ?? '');
    return parsed == null ? 7 : parsed.clamp(0, 23);
  }

  Future<void> saveTransferScheduleEndHour(int hour) {
    return _safeWrite(_scheduleEndHourKey, hour.clamp(0, 23).toString());
  }

  Future<String?> loadVaultFoldersJson() {
    return _safeRead(_vaultFoldersKey);
  }

  Future<void> saveVaultFoldersJson(String json) {
    return _safeWrite(_vaultFoldersKey, json);
  }

  Future<bool> loadMcpServerEnabled() async {
    return (await _safeRead(_mcpServerEnabledKey)) == 'true';
  }

  Future<void> saveMcpServerEnabled(bool enabled) {
    return _safeWrite(_mcpServerEnabledKey, enabled ? 'true' : 'false');
  }

  Future<String?> loadMcpServerToken() {
    return _safeRead(_mcpServerTokenKey);
  }

  Future<void> saveMcpServerToken(String token) {
    return _safeWrite(_mcpServerTokenKey, token);
  }

  Future<String?> loadMarkdownReaderPrefsJson() {
    return _safeRead(_markdownReaderPrefsKey);
  }

  Future<void> saveMarkdownReaderPrefsJson(String json) {
    return _safeWrite(_markdownReaderPrefsKey, json);
  }
}
