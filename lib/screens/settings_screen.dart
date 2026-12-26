import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/format_utils.dart';
import '../state/drive_controller.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _passphraseCtrl = TextEditingController();
  bool _obscure = true;

  @override
  void dispose() {
    _passphraseCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<DriveController>();
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: Column(
        children: [
          if (controller.busy) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final isWide = constraints.maxWidth >= 900;
                final horizontalPadding =
                    constraints.maxWidth >= 600 ? 28.0 : 16.0;

                final accountCard = _buildAccountSection(controller, theme);
                final encryptionCard =
                    _buildEncryptionSection(controller, theme);
                final syncCard = _buildSyncSection(controller, theme);
                final transfersCard = _buildTransfersSection(controller, theme);
                final appearanceCard =
                    _buildAppearanceSection(controller, theme);
                final logoutButton = _buildLogoutButton(controller);

                return SingleChildScrollView(
                  padding: EdgeInsets.symmetric(
                    horizontal: horizontalPadding,
                    vertical: 20,
                  ),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: isWide ? 1080 : 720,
                      ),
                      child: isWide
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          accountCard,
                                          const SizedBox(height: 24),
                                          syncCard,
                                          const SizedBox(height: 24),
                                          transfersCard,
                                          const SizedBox(height: 24),
                                          appearanceCard,
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 24),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          encryptionCard,
                                          const SizedBox(height: 24),
                                          logoutButton,
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                accountCard,
                                const SizedBox(height: 22),
                                encryptionCard,
                                const SizedBox(height: 22),
                                syncCard,
                                const SizedBox(height: 22),
                                transfersCard,
                                const SizedBox(height: 22),
                                appearanceCard,
                                const SizedBox(height: 26),
                                logoutButton,
                              ],
                            ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAccountSection(DriveController controller, ThemeData theme) {
    final session = controller.session;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionLabel(theme, 'ACCOUNT & STORAGE'),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.person_outline_rounded),
                title: Text(
                  session?.userDisplayName ?? 'Telegram User',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  session?.userPhone ?? 'Connected via MTProto',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Chip(
                  label: Text(
                    controller.isConnected ? 'Online' : 'Offline',
                    style: const TextStyle(fontSize: 14),
                  ),
                  backgroundColor: (controller.isConnected
                          ? const Color(0xFF3FB950)
                          : Colors.orange)
                      .withValues(alpha: 0.16),
                  side: BorderSide.none,
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.forum_outlined),
                title: Text(
                  session?.channel?.title ?? 'FerroGramDrive',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  'Stored index: ${FormatUtils.formatBytes(controller.totalBytes)}',
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildEncryptionSection(DriveController controller, ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionLabel(theme, 'CLIENT-SIDE ENCRYPTION (AES-256-GCM)'),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: controller.encryptByDefault,
                  onChanged: (enabled) async {
                    if (enabled && !controller.hasPassphrase) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content:
                              Text('Set an encryption passphrase below first.'),
                        ),
                      );
                      return;
                    }
                    await controller.setEncryptionSettings(
                      encryptByDefault: enabled,
                    );
                  },
                  title: const Text('Encrypt new uploads'),
                  subtitle: const Text(
                    'Encrypts every chunk locally before uploading to Telegram.',
                  ),
                ),
                const Divider(height: 28),
                TextField(
                  controller: _passphraseCtrl,
                  obscureText: _obscure,
                  decoration: InputDecoration(
                    labelText: controller.hasPassphrase
                        ? 'Update passphrase (saved)'
                        : 'Set encryption passphrase',
                    prefixIcon: const Icon(Icons.lock_outline_rounded),
                    suffixIcon: IconButton(
                      onPressed: () => setState(() => _obscure = !_obscure),
                      icon: Icon(
                        _obscure
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    if (controller.hasPassphrase)
                      TextButton(
                        onPressed: () async {
                          await controller.setEncryptionSettings(
                            encryptByDefault: false,
                            passphrase: '',
                          );
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content:
                                    Text('Passphrase cleared from device.'),
                              ),
                            );
                          }
                        },
                        child: const Text('Clear'),
                      ),
                    FilledButton(
                      onPressed: () async {
                        final value = _passphraseCtrl.text;
                        if (value.isEmpty) return;
                        await controller.setEncryptionSettings(
                          encryptByDefault: true,
                          passphrase: value,
                        );
                        if (!mounted) return;
                        _passphraseCtrl.clear();
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              'Passphrase saved securely. Keep a backup — lost passphrases cannot be recovered!',
                            ),
                          ),
                        );
                      },
                      child: const Text('Save passphrase'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSyncSection(DriveController controller, ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionLabel(theme, 'MULTI-DEVICE SYNC'),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.cloud_upload_outlined),
                title: const Text('Backup index to Telegram'),
                subtitle: const Text(
                  'Pins a snapshot of your folders and chunk map in your storage channel.',
                ),
                onTap: controller.busy ? null : controller.pushIndexToTelegram,
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.cloud_download_outlined),
                title: const Text('Restore index from Telegram'),
                subtitle: const Text(
                  'Replaces the local index with the latest pinned snapshot.',
                ),
                onTap:
                    controller.busy ? null : controller.pullIndexFromTelegram,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTransfersSection(DriveController controller, ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionLabel(theme, 'PARALLEL TRANSFERS'),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Concurrent uploads & downloads',
                  style: theme.textTheme.bodyLarge?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Higher values speed up large batches (like 200+ files). Lower it if Telegram rate-limits your account.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
                  ),
                ),
                const SizedBox(height: 12),
                SegmentedButton<int>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment<int>(value: 1, label: Text('1')),
                    ButtonSegment<int>(value: 2, label: Text('2')),
                    ButtonSegment<int>(value: 3, label: Text('3')),
                    ButtonSegment<int>(value: 4, label: Text('4')),
                    ButtonSegment<int>(value: 6, label: Text('6')),
                  ],
                  selected: {
                    const [1, 2, 3, 4, 6]
                            .contains(controller.maxConcurrentTransfers)
                        ? controller.maxConcurrentTransfers
                        : 4,
                  },
                  onSelectionChanged: (selection) {
                    if (selection.isNotEmpty) {
                      controller.setMaxConcurrentTransfers(selection.first);
                    }
                  },
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildAppearanceSection(DriveController controller, ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionLabel(theme, 'APPEARANCE'),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Theme',
                  style: theme.textTheme.bodyLarge?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 12),
                SegmentedButton<ThemeMode>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment<ThemeMode>(
                      value: ThemeMode.system,
                      icon: Icon(Icons.brightness_auto_outlined),
                      label: Text('System'),
                    ),
                    ButtonSegment<ThemeMode>(
                      value: ThemeMode.light,
                      icon: Icon(Icons.light_mode_outlined),
                      label: Text('Light'),
                    ),
                    ButtonSegment<ThemeMode>(
                      value: ThemeMode.dark,
                      icon: Icon(Icons.dark_mode_outlined),
                      label: Text('Dark'),
                    ),
                  ],
                  selected: {controller.themeMode},
                  onSelectionChanged: (selection) {
                    if (selection.isNotEmpty) {
                      controller.setThemeMode(selection.first);
                    }
                  },
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildLogoutButton(DriveController controller) {
    return OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        foregroundColor: Colors.redAccent,
        side: BorderSide(color: Colors.redAccent.withValues(alpha: 0.5)),
      ),
      onPressed: controller.busy
          ? null
          : () async {
              final confirmed = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('Log out of FerroGram?'),
                  content: const Text(
                    'This signs out your Telegram session and clears the local SQLite index. Files stored in your Telegram channel are NOT deleted.',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('Cancel'),
                    ),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.redAccent,
                      ),
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('Log out'),
                    ),
                  ],
                ),
              );
              if (confirmed == true && mounted) {
                await controller.logOut();
                if (mounted) {
                  Navigator.of(context).popUntil((route) => route.isFirst);
                }
              }
            },
      icon: const Icon(Icons.logout_rounded),
      label: const Text('Log out'),
    );
  }

  Widget _sectionLabel(ThemeData theme, String label) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          letterSpacing: 1.0,
          fontWeight: FontWeight.w700,
          color: theme.colorScheme.onSurface.withValues(alpha: 0.55),
        ),
      ),
    );
  }
}
