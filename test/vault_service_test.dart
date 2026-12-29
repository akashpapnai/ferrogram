import 'package:ferrogram/services/vault_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('enables, serializes, locks, and unlocks per-folder vault', () async {
    final vault = VaultService();
    await vault.enableVault('folder-1', 's3cr3t', autoLockMinutes: 5);

    expect(vault.isVaultFolder('folder-1'), isTrue);
    expect(vault.isUnlocked('folder-1'), isTrue);

    vault.lock('folder-1');
    expect(vault.isUnlocked('folder-1'), isFalse);

    final encoded = vault.encodeToJson();
    final restored = VaultService()..loadFromJson(encoded);
    expect(restored.isVaultFolder('folder-1'), isTrue);
    expect(restored.isUnlocked('folder-1'), isFalse);

    expect(await restored.unlock('folder-1', 'wrong'), isFalse);
    expect(restored.isUnlocked('folder-1'), isFalse);

    expect(await restored.unlock('folder-1', 's3cr3t'), isTrue);
    expect(restored.isUnlocked('folder-1'), isTrue);

    restored.removeVault('folder-1');
    expect(restored.isVaultFolder('folder-1'), isFalse);
  });
}
