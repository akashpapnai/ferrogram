import 'dart:convert';

import 'crypto_service.dart';

/// Metadata stored locally for each per-folder locked vault.
class VaultFolderConfig {
  const VaultFolderConfig({
    required this.folderId,
    required this.passphraseHash,
    this.autoLockMinutes = 5,
  });

  final String folderId;
  final String passphraseHash;
  final int autoLockMinutes;

  Map<String, dynamic> toJson() => {
        'folderId': folderId,
        'passphraseHash': passphraseHash,
        'autoLockMinutes': autoLockMinutes,
      };

  factory VaultFolderConfig.fromJson(Map<String, dynamic> json) =>
      VaultFolderConfig(
        folderId: (json['folderId'] as String?) ?? '',
        passphraseHash: (json['passphraseHash'] as String?) ?? '',
        autoLockMinutes: (json['autoLockMinutes'] as num?)?.toInt() ?? 5,
      );
}

/// Manages per-folder locked vaults: which folders require unlocking,
/// passphrase verification, and in-memory unlock expirations.
class VaultService {
  VaultService({CryptoService? crypto}) : _crypto = crypto ?? CryptoService();

  final CryptoService _crypto;
  final Map<String, VaultFolderConfig> _configs = <String, VaultFolderConfig>{};
  final Map<String, String> _unlockedPassphrases = <String, String>{};
  final Map<String, DateTime> _unlockedAt = <String, DateTime>{};

  void loadFromJson(String? rawJson) {
    _configs.clear();
    if (rawJson == null || rawJson.trim().isEmpty) return;
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is List) {
        for (final entry in decoded) {
          if (entry is Map) {
            final cfg =
                VaultFolderConfig.fromJson(Map<String, dynamic>.from(entry));
            if (cfg.folderId.isNotEmpty && cfg.passphraseHash.isNotEmpty) {
              _configs[cfg.folderId] = cfg;
            }
          }
        }
      }
    } catch (_) {}
  }

  String encodeToJson() {
    return jsonEncode(_configs.values.map((c) => c.toJson()).toList());
  }

  Set<String> get vaultFolderIds => Set<String>.unmodifiable(_configs.keys);

  bool isVaultFolder(String folderId) => _configs.containsKey(folderId);

  VaultFolderConfig? configFor(String folderId) => _configs[folderId];

  bool isUnlocked(String folderId, {DateTime? now}) {
    final cfg = _configs[folderId];
    if (cfg == null) return true;
    final openedAt = _unlockedAt[folderId];
    if (openedAt == null || !_unlockedPassphrases.containsKey(folderId)) {
      return false;
    }
    if (cfg.autoLockMinutes > 0) {
      final elapsed = (now ?? DateTime.now()).difference(openedAt);
      if (elapsed.inMinutes >= cfg.autoLockMinutes) {
        lock(folderId);
        return false;
      }
    }
    return true;
  }

  String? activePassphraseFor(String folderId) {
    if (!isUnlocked(folderId)) return null;
    return _unlockedPassphrases[folderId];
  }

  Future<void> enableVault(
    String folderId,
    String passphrase, {
    int autoLockMinutes = 5,
  }) async {
    final hash = await _crypto.hashPin(passphrase);
    _configs[folderId] = VaultFolderConfig(
      folderId: folderId,
      passphraseHash: hash,
      autoLockMinutes: autoLockMinutes,
    );
    _unlockedPassphrases[folderId] = passphrase;
    _unlockedAt[folderId] = DateTime.now();
  }

  Future<bool> unlock(String folderId, String passphrase) async {
    final cfg = _configs[folderId];
    if (cfg == null) return true;
    final ok = await _crypto.verifyPin(passphrase, cfg.passphraseHash);
    if (ok) {
      _unlockedPassphrases[folderId] = passphrase;
      _unlockedAt[folderId] = DateTime.now();
    }
    return ok;
  }

  void touch(String folderId) {
    if (_unlockedAt.containsKey(folderId)) {
      _unlockedAt[folderId] = DateTime.now();
    }
  }

  void lock(String folderId) {
    _unlockedPassphrases.remove(folderId);
    _unlockedAt.remove(folderId);
  }

  void lockAll() {
    _unlockedPassphrases.clear();
    _unlockedAt.clear();
  }

  void removeVault(String folderId) {
    _configs.remove(folderId);
    lock(folderId);
  }
}
