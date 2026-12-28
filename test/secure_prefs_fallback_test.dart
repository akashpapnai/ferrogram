import 'dart:io';

import 'package:ferrogram/services/secure_prefs_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _FakeSecureStorage extends FlutterSecureStorage {
  _FakeSecureStorage({this.shouldThrow = false});

  final bool shouldThrow;
  final Map<String, String> data = {};

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (shouldThrow) throw Exception('secret-service unavailable');
    return data[key];
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (shouldThrow) throw Exception('secret-service unavailable');
    if (value == null) {
      data.remove(key);
    } else {
      data[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (shouldThrow) throw Exception('secret-service unavailable');
    data.remove(key);
  }
}

void main() {
  late Directory tempDir;
  late File fallbackFile;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('ferrogram_prefs_test_');
    fallbackFile = File(p.join(tempDir.path, 'secure_prefs_fallback.json'));
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('falls back to chmod 600 file when keyring throws on Linux', () async {
    final service = SecurePrefsService(
      storage: _FakeSecureStorage(shouldThrow: true),
      fallbackFileProvider: () async => fallbackFile,
      enableLinuxFallback: true,
    );

    await service.savePassphrase('my-secret-passphrase');
    await service.saveThemeMode(ThemeMode.light);

    expect(await fallbackFile.exists(), isTrue);
    final stat = await fallbackFile.stat();
    expect(stat.mode & 0x1ff, 0x180); // 0600

    // Fresh instance simulates app restart.
    final restarted = SecurePrefsService(
      storage: _FakeSecureStorage(shouldThrow: true),
      fallbackFileProvider: () async => fallbackFile,
      enableLinuxFallback: true,
    );
    expect(await restarted.loadPassphrase(), 'my-secret-passphrase');
    expect(await restarted.loadThemeMode(), ThemeMode.light);

    // Deleting all keys cleans up the fallback file.
    await restarted.savePassphrase(null);
    expect(await restarted.loadPassphrase(), isNull);
    expect(await fallbackFile.exists(), isTrue); // themeMode still stored
  });

  test('reads fallback when keyring returns null and migrates on write', () async {
    final failing = _FakeSecureStorage(shouldThrow: true);
    final offlineService = SecurePrefsService(
      storage: failing,
      fallbackFileProvider: () async => fallbackFile,
      enableLinuxFallback: true,
    );
    await offlineService.savePassphrase('saved-while-offline');

    // Now simulate user connecting password-manager-service later.
    final working = _FakeSecureStorage(shouldThrow: false);
    final onlineService = SecurePrefsService(
      storage: working,
      fallbackFileProvider: () async => fallbackFile,
      enableLinuxFallback: true,
    );

    // Still reads legacy fallback copy so user isn't logged out.
    expect(await onlineService.loadPassphrase(), 'saved-while-offline');

    // Next write saves to OS keyring and removes the fallback file.
    await onlineService.savePassphrase('migrated-secret');
    expect(working.data['ferrogram_encryption_passphrase_v1'], 'migrated-secret');
    expect(await fallbackFile.exists(), isFalse);
  });

  test('handles concurrent writes without losing keys', () async {
    final service = SecurePrefsService(
      storage: _FakeSecureStorage(shouldThrow: true),
      fallbackFileProvider: () async => fallbackFile,
      enableLinuxFallback: true,
    );

    await Future.wait([
      service.savePassphrase('p1'),
      service.saveGridView(true),
      service.saveEncryptByDefault(true),
      service.saveTrashRetentionDays(14),
    ]);

    final reloaded = SecurePrefsService(
      storage: _FakeSecureStorage(shouldThrow: true),
      fallbackFileProvider: () async => fallbackFile,
      enableLinuxFallback: true,
    );
    final prefs = await reloaded.loadStartupPrefs();
    expect(prefs.passphrase, 'p1');
    expect(prefs.gridView, isTrue);
    expect(prefs.encryptByDefault, isTrue);
    expect(prefs.trashRetentionDays, 14);
  });
}
