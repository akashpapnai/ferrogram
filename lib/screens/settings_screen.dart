import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/telegram_session.dart';
import '../services/format_utils.dart';
import '../services/desktop_notify_service.dart';
import '../services/secure_prefs_service.dart';
import '../state/drive_controller.dart';
import '../theme/app_theme.dart';
import '../widgets/app_lock_screen.dart';
import '../widgets/ferro_dropdown.dart';
import '../widgets/ferrogram_logo.dart';
import '../widgets/sync_conflict_review_sheet.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _passphraseCtrl = TextEditingController();
  bool _obscure = true;
  int? _cacheBytes;
  int? _offlineBytes;
  bool _clearingCache = false;
  bool _clearingOffline = false;

  @override
  void initState() {
    super.initState();
    _refreshCacheSize();
  }

  Future<void> _refreshCacheSize() async {
    final controller = context.read<DriveController>();
    final bytes = await controller.getLocalCacheSizeBytes();
    final offlineBytes = await controller.getOfflineCacheSizeBytes();
    if (!mounted) return;
    setState(() {
      _cacheBytes = bytes;
      _offlineBytes = offlineBytes;
    });
  }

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
                final horizontalPadding = constraints.maxWidth >= 600
                    ? 28.0
                    : 16.0;

                final accountCard = _buildAccountSection(controller, theme);
                final encryptionCard = _buildEncryptionSection(
                  controller,
                  theme,
                );
                final appLockCard = _buildAppLockSection(controller, theme);
                final mcpCard = _buildMcpSection(controller, theme);
                final syncCard = _buildSyncSection(controller, theme);
                final cacheCard = _buildCacheSection(controller, theme);
                final transfersCard = _buildTransfersAndNotifySection(
                  controller,
                  theme,
                );
                final appearanceCard = _buildAppearanceSection(
                  controller,
                  theme,
                );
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
                                          cacheCard,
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
                                          appLockCard,
                                          const SizedBox(height: 24),
                                          if (controller.supportsMcpServer) ...[
                                            mcpCard,
                                            const SizedBox(height: 24),
                                          ],
                                          transfersCard,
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
                                appLockCard,
                                const SizedBox(height: 22),
                                if (controller.supportsMcpServer) ...[
                                  mcpCard,
                                  const SizedBox(height: 22),
                                ],
                                transfersCard,
                                const SizedBox(height: 22),
                                syncCard,
                                const SizedBox(height: 22),
                                cacheCard,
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
                  backgroundColor:
                      (controller.isConnected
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
                trailing: TextButton.icon(
                  onPressed: controller.busy
                      ? null
                      : () => _showChannelSwitcher(controller),
                  icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                  label: const Text('Switch'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _showChannelSwitcher(DriveController controller) async {
    final currentId = controller.session?.channel?.id;
    List<StorageChannel>? channels;
    String? loadErr;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          if (channels == null && loadErr == null) {
            controller
                .listAvailableChannels()
                .then((list) {
                  if (ctx.mounted) setDialogState(() => channels = list);
                })
                .catchError((Object e) {
                  if (ctx.mounted) setDialogState(() => loadErr = e.toString());
                });
          }

          return AlertDialog(
            title: const Text('Storage Workspaces'),
            content: SizedBox(
              width: 380,
              child: loadErr != null
                  ? Text('Could not load channels: $loadErr')
                  : channels == null
                  ? const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  : channels!.isEmpty
                  ? const Text('No private channels found.')
                  : ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 320),
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: channels!.length,
                        itemBuilder: (_, idx) {
                          final ch = channels![idx];
                          final isCurrent = ch.id == currentId;
                          return ListTile(
                            dense: true,
                            leading: Icon(
                              isCurrent
                                  ? Icons.check_circle_rounded
                                  : Icons.forum_outlined,
                              color: isCurrent
                                  ? Theme.of(ctx).colorScheme.primary
                                  : null,
                            ),
                            title: Text(
                              ch.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: isCurrent
                                ? const Text('Active workspace')
                                : null,
                            onTap: isCurrent
                                ? () => Navigator.pop(ctx)
                                : () async {
                                    Navigator.pop(ctx);
                                    final ok = await controller
                                        .switchStorageChannel(ch);
                                    if (!mounted) return;
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          ok
                                              ? 'Switched to "${ch.title}"'
                                              : (controller.error ??
                                                    'Could not switch workspace'),
                                        ),
                                      ),
                                    );
                                  },
                          );
                        },
                      ),
                    ),
            ),
            actions: [
              TextButton.icon(
                onPressed: () async {
                  final nameCtrl = TextEditingController(
                    text: 'FerroGram Work',
                  );
                  final name = await showDialog<String>(
                    context: ctx,
                    builder: (dCtx) => AlertDialog(
                      title: const Text('New workspace channel'),
                      content: TextField(
                        controller: nameCtrl,
                        autofocus: true,
                        decoration: const InputDecoration(
                          labelText: 'Channel name',
                        ),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(dCtx),
                          child: const Text('Cancel'),
                        ),
                        FilledButton(
                          onPressed: () =>
                              Navigator.pop(dCtx, nameCtrl.text.trim()),
                          child: const Text('Create'),
                        ),
                      ],
                    ),
                  );
                  Future<void>.delayed(
                    const Duration(milliseconds: 350),
                    nameCtrl.dispose,
                  );
                  if (name == null || name.isEmpty || !ctx.mounted) return;
                  try {
                    final created = await controller.createWorkspaceChannel(
                      name,
                    );
                    if (!ctx.mounted) return;
                    Navigator.pop(ctx);
                    await controller.switchStorageChannel(created);
                    if (!mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          'Created & switched to "${created.title}"',
                        ),
                      ),
                    );
                  } catch (e) {
                    if (!mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Could not create channel: $e')),
                    );
                  }
                },
                icon: const Icon(Icons.add_rounded),
                label: const Text('New channel'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Close'),
              ),
            ],
          );
        },
      ),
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
                          content: Text(
                            'Set an encryption passphrase below first.',
                          ),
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
                          final ok = await controller.verifyPassphrase();
                          if (!mounted) return;
                          final message = switch (ok) {
                            true => 'Passphrase check succeeded.',
                            false => 'Passphrase does NOT match the stored verification check!',
                            null => 'No verification check saved yet. Re-save your passphrase to create one.',
                          };
                          ScaffoldMessenger.of(context)
                              .showSnackBar(SnackBar(content: Text(message)));
                        },
                        child: const Text('Verify'),
                      ),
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
                                content: Text(
                                  'Passphrase cleared from device.',
                                ),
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
                        final existingCheck = await controller.verifyPassphrase(
                          candidate: value,
                        );
                        if (!mounted) return;
                        if (existingCheck == false) {
                          final override = await showDialog<bool>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              title: const Text('Passphrase mismatch'),
                              content: const Text(
                                'This passphrase does not match your previously saved verification check. Replace it anyway? Existing encrypted files require the old passphrase to decrypt.',
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(ctx, false),
                                  child: const Text('Cancel'),
                                ),
                                FilledButton(
                                  onPressed: () => Navigator.pop(ctx, true),
                                  child: const Text('Replace anyway'),
                                ),
                              ],
                            ),
                          );
                          if (override != true || !mounted) return;
                        }
                        await controller.setEncryptionSettings(
                          encryptByDefault: true,
                          passphrase: value,
                        );
                        if (!mounted) return;
                        _passphraseCtrl.clear();
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              'Passphrase saved with verification check. Keep a backup — lost passphrases cannot be recovered!',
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

  Widget _buildAppLockSection(DriveController controller, ThemeData theme) {
    final enabled = controller.appLockEnabled && controller.hasAppLockPin;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionLabel(theme, 'APP LOCK (PIN)'),
        Card(
          child: Column(
            children: [
              SwitchListTile(
                secondary: const Icon(Icons.pin_outlined),
                value: enabled,
                title: const Text('Require PIN on launch'),
                subtitle: const Text(
                  'Protects local access to your drive and stored encryption passphrase.',
                ),
                onChanged: (next) async {
                  if (next) {
                    await Navigator.of(context).push<bool>(
                      MaterialPageRoute(
                        builder: (_) => AppLockScreen(
                          mode: AppLockMode.setup,
                          onPinSet: (pin) => controller.setAppLockPin(pin),
                        ),
                      ),
                    );
                  } else {
                    await controller.disableAppLock();
                  }
                },
              ),
              if (enabled) ...[
                const Divider(height: 1),
                SwitchListTile(
                  secondary: const Icon(Icons.fingerprint_rounded),
                  value: controller.biometricUnlockEnabled,
                  title: const Text('Unlock with biometrics'),
                  subtitle: const Text(
                    'Use fingerprint or face unlock on supported devices (PIN stays as fallback).',
                  ),
                  onChanged: (next) async {
                    if (next) {
                      final avail = await controller.isBiometricAvailable();
                      if (!avail && mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              'Biometrics unavailable on this device/build.',
                            ),
                          ),
                        );
                        return;
                      }
                    }
                    await controller.setBiometricUnlockEnabled(next);
                  },
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.password_rounded),
                  title: const Text('Change PIN'),
                  onTap: () async {
                    await Navigator.of(context).push<bool>(
                      MaterialPageRoute(
                        builder: (_) => AppLockScreen(
                          mode: AppLockMode.setup,
                          onPinSet: (pin) => controller.setAppLockPin(pin),
                        ),
                      ),
                    );
                  },
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.timer_outlined),
                  title: const Text('Auto-lock after background'),
                  subtitle:
                      controller.appLockTimeoutSeconds ==
                          SecurePrefsService.appLockUntilDeviceLock
                      ? const Text(
                          'Stays unlocked until you lock your device screen.',
                        )
                      : null,
                  trailing: FerroDropdown<int>(
                    value:
                        const [
                          0,
                          60,
                          300,
                          900,
                          SecurePrefsService.appLockUntilDeviceLock,
                        ].contains(controller.appLockTimeoutSeconds)
                        ? controller.appLockTimeoutSeconds
                        : 60,
                    minMenuWidth: 230,
                    maxMenuWidth: 290,
                    options: const [
                      FerroDropdownOption(
                        value: 0,
                        label: 'Immediately',
                        icon: Icons.bolt_rounded,
                      ),
                      FerroDropdownOption(
                        value: 60,
                        label: '1 minute',
                        icon: Icons.timer_outlined,
                      ),
                      FerroDropdownOption(
                        value: 300,
                        label: '5 minutes',
                        icon: Icons.timer_outlined,
                      ),
                      FerroDropdownOption(
                        value: 900,
                        label: '15 minutes',
                        icon: Icons.schedule_rounded,
                      ),
                      FerroDropdownOption(
                        value: SecurePrefsService.appLockUntilDeviceLock,
                        label: 'Until screen lock',
                        subtitle: "Don't lock until I lock my device",
                        icon: Icons.screen_lock_portrait_rounded,
                      ),
                    ],
                    onChanged: controller.setAppLockTimeoutSeconds,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMcpSection(DriveController controller, ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionLabel(theme, 'MCP INTEGRATION'),
        Card(
          child: Column(
            children: [
              SwitchListTile(
                secondary: const Icon(Icons.hub_outlined),
                title: const Text('Enable FerroGram MCP server'),
                subtitle: Text(
                  controller.mcpServerRunning
                      ? 'Available to local AI clients while FerroGram is running, including in the system tray.'
                      : 'Let local AI clients search your drive and read file metadata.',
                ),
                value: controller.mcpServerEnabled,
                onChanged: (enabled) =>
                    _setMcpServerEnabled(controller, enabled),
              ),
              if (controller.mcpServerRunning) ...[
                const Divider(height: 1),
                ListTile(
                  title: const Text('Streamable HTTP endpoint'),
                  subtitle: SelectableText(controller.mcpServerEndpoint),
                  trailing: IconButton(
                    tooltip: 'Copy MCP endpoint',
                    onPressed: () =>
                        _copyMcpValue(controller.mcpServerEndpoint),
                    icon: const Icon(Icons.copy_rounded),
                  ),
                ),
                ListTile(
                  title: const Text('Bearer access token'),
                  subtitle: const Text(
                    'Stored in secure preferences. Copy it into your MCP client; keep it private.',
                  ),
                  trailing: IconButton(
                    tooltip: 'Copy MCP access token',
                    onPressed: controller.mcpAccessToken == null
                        ? null
                        : () => _copyMcpValue(controller.mcpAccessToken!),
                    icon: const Icon(Icons.key_rounded),
                  ),
                ),
                ListTile(
                  leading: Icon(
                    Icons.key_off_rounded,
                    color: theme.colorScheme.error,
                  ),
                  title: const Text('Revoke bearer token'),
                  subtitle: const Text(
                    'Invalidates the current token and creates a replacement. Update your MCP client.',
                  ),
                  trailing: TextButton(
                    onPressed: () => _confirmMcpTokenRevocation(controller),
                    child: const Text('Revoke'),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: Text(
                    'Read-only tools: search_files, list_folder, and get_file_metadata. '
                    'File contents and locked vault contents are not exposed. '
                    'MCP requests are blocked while FerroGram is locked.',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
              if (controller.mcpServerError != null)
                ListTile(
                  leading: const Icon(Icons.error_outline, color: Colors.red),
                  title: const Text('MCP server could not start'),
                  subtitle: Text(controller.mcpServerError!),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _setMcpServerEnabled(
    DriveController controller,
    bool enabled,
  ) async {
    try {
      await controller.setMcpServerEnabled(enabled);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not update MCP server: $error')),
      );
    }
  }

  Future<void> _confirmMcpTokenRevocation(DriveController controller) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Revoke MCP bearer token?'),
        content: const Text(
          'The current token will stop working immediately. FerroGram will '
          'generate a replacement token, and you will need to update your MCP '
          'client with it.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Revoke token'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      await controller.revokeMcpAccessToken();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('MCP token revoked. Copy the replacement token.'),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not revoke MCP token: $error')),
      );
    }
  }

  Future<void> _copyMcpValue(String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Copied to clipboard')));
  }

  Widget _buildTransfersAndNotifySection(
    DriveController controller,
    ThemeData theme,
  ) {
    final cfg = controller.transferScheduleConfig;
    const speedOptions = <FerroDropdownOption<int>>[
      FerroDropdownOption(value: 0, label: 'Unlimited'),
      FerroDropdownOption(value: 512 * 1024, label: '512 KB/s'),
      FerroDropdownOption(value: 1024 * 1024, label: '1 MB/s'),
      FerroDropdownOption(value: 5 * 1024 * 1024, label: '5 MB/s'),
      FerroDropdownOption(value: 10 * 1024 * 1024, label: '10 MB/s'),
      FerroDropdownOption(value: 25 * 1024 * 1024, label: '25 MB/s'),
    ];
    final validUpload =
        speedOptions.any((o) => o.value == cfg.maxUploadBytesPerSec)
        ? cfg.maxUploadBytesPerSec
        : 0;
    final validDownload =
        speedOptions.any((o) => o.value == cfg.maxDownloadBytesPerSec)
        ? cfg.maxDownloadBytesPerSec
        : 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionLabel(theme, 'BANDWIDTH, SCHEDULE & NOTIFICATIONS'),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.upload_rounded),
                title: const Text('Upload speed limit'),
                trailing: FerroDropdown<int>(
                  value: validUpload,
                  minMenuWidth: 140,
                  options: speedOptions,
                  onChanged: (bps) => controller.updateTransferScheduleConfig(
                    cfg.copyWith(maxUploadBytesPerSec: bps),
                  ),
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.download_rounded),
                title: const Text('Download speed limit'),
                trailing: FerroDropdown<int>(
                  value: validDownload,
                  minMenuWidth: 140,
                  options: speedOptions,
                  onChanged: (bps) => controller.updateTransferScheduleConfig(
                    cfg.copyWith(maxDownloadBytesPerSec: bps),
                  ),
                ),
              ),
              const Divider(height: 1),
              SwitchListTile(
                secondary: const Icon(Icons.schedule_rounded),
                value: cfg.scheduleEnabled,
                title: const Text('Schedule transfers'),
                subtitle: Text(
                  cfg.scheduleEnabled
                      ? 'Active window: ${cfg.windowLabel} (local time)'
                      : 'Run queued transfers only during off-peak hours.',
                ),
                onChanged: (enabled) => controller.updateTransferScheduleConfig(
                  cfg.copyWith(scheduleEnabled: enabled),
                ),
              ),
              if (cfg.scheduleEnabled) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Start hour',
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                      FerroDropdown<int>(
                        value: cfg.startHour,
                        minMenuWidth: 110,
                        options: [
                          for (var h = 0; h < 24; h++)
                            FerroDropdownOption(
                              value: h,
                              label: '${h.toString().padLeft(2, '0')}:00',
                            ),
                        ],
                        onChanged: (h) =>
                            controller.updateTransferScheduleConfig(
                              cfg.copyWith(startHour: h),
                            ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'End hour',
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                      FerroDropdown<int>(
                        value: cfg.endHour,
                        minMenuWidth: 110,
                        options: [
                          for (var h = 0; h < 24; h++)
                            FerroDropdownOption(
                              value: h,
                              label: '${h.toString().padLeft(2, '0')}:00',
                            ),
                        ],
                        onChanged: (h) =>
                            controller.updateTransferScheduleConfig(
                              cfg.copyWith(endHour: h),
                            ),
                      ),
                    ],
                  ),
                ),
              ],
              if (DesktopNotifyService.isDesktop) ...[
                const Divider(height: 1),
                SwitchListTile(
                  secondary: const Icon(Icons.notifications_outlined),
                  value: controller.desktopNotificationsEnabled,
                  title: const Text('Desktop notifications'),
                  subtitle: const Text(
                    'Show OS notifications when transfers finish or fail.',
                  ),
                  onChanged: controller.setDesktopNotificationsEnabled,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSyncSection(DriveController controller, ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionLabel(theme, 'MULTI-DEVICE SYNC & BACKUPS'),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.cloud_upload_outlined),
                title: const Text('Backup index to Telegram'),
                subtitle: const Text(
                  'Pins a snapshot of your folders, revisions, and tombstones in your storage channel.',
                ),
                onTap: controller.busy ? null : controller.pushIndexToTelegram,
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.cloud_download_outlined),
                title: const Text('Sync & merge from Telegram'),
                subtitle: const Text(
                  'Smart-merges the latest pinned snapshot with local edits using timestamps and tombstones.',
                ),
                onTap: controller.busy
                    ? null
                    : controller.pullIndexFromTelegram,
              ),
              const Divider(height: 1),
              ListTile(
                leading: Icon(
                  Icons.sync_problem_rounded,
                  color: controller.syncConflicts.isNotEmpty
                      ? theme.colorScheme.error
                      : null,
                ),
                title: const Text('Sync conflicts'),
                subtitle: Text(
                  controller.syncConflicts.isEmpty
                      ? 'No conflicting edits waiting for review.'
                      : '${controller.syncConflicts.length} '
                            '${controller.syncConflicts.length == 1 ? 'file needs' : 'files need'} '
                            'review before syncing resumes.',
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (controller.syncConflicts.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.error.withValues(
                            alpha: 0.16,
                          ),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          '${controller.syncConflicts.length}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.error,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    const SizedBox(width: 4),
                    const Icon(Icons.chevron_right_rounded),
                  ],
                ),
                onTap: () => showSyncConflictReviewSheet(context, controller),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.download_for_offline_outlined),
                title: const Text('Export local index (.json)'),
                subtitle: const Text(
                  'Saves a portable backup of your SQLite index outside Telegram.',
                ),
                onTap: controller.busy
                    ? null
                    : () async {
                        try {
                          final bytes = await controller.buildIndexBackupBytes(
                            encrypt:
                                controller.encryptByDefault &&
                                controller.hasPassphrase,
                          );
                          final uri = await FilePicker.saveFile(
                            dialogTitle: 'Export FerroGram index backup',
                            fileName: 'ferrogram_backup.json',
                            bytes: bytes,
                          );
                          if (uri == null || !mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Index backup exported.'),
                            ),
                          );
                        } catch (e) {
                          if (!mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Export failed: $e')),
                          );
                        }
                      },
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.file_open_outlined),
                title: const Text('Import local index (.json)'),
                subtitle: const Text(
                  'Smart-merges a saved backup file into your local index without wiping newer files.',
                ),
                onTap: controller.busy
                    ? null
                    : () async {
                        final picked = await FilePicker.pickFiles(
                          dialogTitle: 'Import FerroGram index backup',
                          type: FileType.custom,
                          allowedExtensions: const ['json'],
                        );
                        final path = picked.firstOrNull?.path;
                        if (path == null || !mounted) return;
                        try {
                          final result = await controller.importIndexJson(path);
                          if (!mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                'Merged backup (+${result.addedFromRemote} added, ${result.updatedFromRemote} updated).',
                              ),
                            ),
                          );
                        } catch (e) {
                          if (!mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Import failed: $e')),
                          );
                        }
                      },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildCacheSection(DriveController controller, ThemeData theme) {
    final sizeLabel = _cacheBytes == null
        ? 'Calculating…'
        : '${FormatUtils.formatBytes(_cacheBytes!)} used locally';
    final offlineLabel = _offlineBytes == null
        ? 'Calculating…'
        : '${FormatUtils.formatBytes(_offlineBytes!)} pinned (${controller.offlineCount} ${controller.offlineCount == 1 ? 'file' : 'files'})';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionLabel(theme, 'STORAGE & CACHE'),
        Card(
          child: Column(
            children: [
              SwitchListTile(
                value: controller.deduplicateUploads,
                onChanged: controller.setDeduplicateUploads,
                secondary: const Icon(Icons.copy_all_rounded),
                title: const Text('Deduplicate uploads'),
                subtitle: const Text(
                  'Reuses existing Telegram uploads when a file has the same SHA-256 hash and encryption setting.',
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.auto_delete_outlined),
                title: const Text('Auto-empty Trash'),
                subtitle: const Text(
                  'Automatically permanently deletes items older than the retention period.',
                ),
                trailing: FerroDropdown<int>(
                  value:
                      const [
                        0,
                        7,
                        14,
                        30,
                        90,
                      ].contains(controller.trashRetentionDays)
                      ? controller.trashRetentionDays
                      : 30,
                  minMenuWidth: 176,
                  options: const [
                    FerroDropdownOption(
                      value: 0,
                      label: 'Off',
                      icon: Icons.block_rounded,
                    ),
                    FerroDropdownOption(
                      value: 7,
                      label: '7 days',
                      icon: Icons.calendar_today_outlined,
                    ),
                    FerroDropdownOption(
                      value: 14,
                      label: '14 days',
                      icon: Icons.calendar_today_outlined,
                    ),
                    FerroDropdownOption(
                      value: 30,
                      label: '30 days',
                      icon: Icons.date_range_outlined,
                    ),
                    FerroDropdownOption(
                      value: 90,
                      label: '90 days',
                      icon: Icons.event_repeat_rounded,
                    ),
                  ],
                  onChanged: controller.setTrashRetentionDays,
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.offline_pin_outlined),
                title: const Text('Available offline copies'),
                subtitle: Text(
                  '$offlineLabel. Kept separately from temporary preview cache.',
                ),
                trailing: _clearingOffline
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : TextButton(
                        onPressed:
                            (_offlineBytes ?? 0) == 0 &&
                                controller.offlineCount == 0
                            ? null
                            : () async {
                                setState(() => _clearingOffline = true);
                                await controller.clearOfflineCache();
                                if (!mounted) return;
                                await _refreshCacheSize();
                                if (!mounted) return;
                                setState(() => _clearingOffline = false);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('Offline copies removed.'),
                                  ),
                                );
                              },
                        child: const Text('Remove'),
                      ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.cleaning_services_outlined),
                title: const Text('Clear local cache'),
                subtitle: Text(
                  '$sizeLabel. Clears temporary previews and thumbnails without affecting offline pins or files in Telegram.',
                ),
                trailing: _clearingCache
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : TextButton(
                        onPressed: () async {
                          setState(() => _clearingCache = true);
                          await controller.clearLocalCache();
                          if (!mounted) return;
                          await _refreshCacheSize();
                          if (!mounted) return;
                          setState(() => _clearingCache = false);
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Local cache cleared.'),
                            ),
                          );
                        },
                        child: const Text('Clear'),
                      ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAppearanceSection(DriveController controller, ThemeData theme) {
    final activeAccent = controller.accentTheme;
    final isDark = theme.brightness == Brightness.dark;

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
                  'Mode',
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
                const Divider(height: 28),
                Row(
                  children: [
                    FerroGramLogo(
                      size: 46,
                      borderRadius: 12,
                      accentTheme: activeAccent,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Accent theme',
                            style: theme.textTheme.bodyLarge?.copyWith(
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          Text(
                            '${activeAccent.label} · updates buttons, folders & logo',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    for (final option in AppAccentTheme.values)
                      _buildAccentSwatch(
                        theme: theme,
                        option: option,
                        isDark: isDark,
                        selected: option == activeAccent,
                        onTap: () => controller.setAccentTheme(option),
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

  Widget _buildAccentSwatch({
    required ThemeData theme,
    required AppAccentTheme option,
    required bool isDark,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final swatchColor = isDark ? option.darkPrimary : option.lightPrimary;
    final onSwatch =
        ThemeData.estimateBrightnessForColor(swatchColor) == Brightness.dark
        ? Colors.white
        : const Color(0xFF0A0F18);

    return Material(
      color: selected
          ? swatchColor.withValues(alpha: isDark ? 0.18 : 0.12)
          : theme.colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? swatchColor : theme.colorScheme.outline,
              width: selected ? 1.6 : 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [option.logoTop, option.logoBottom],
                  ),
                  boxShadow: selected
                      ? [
                          BoxShadow(
                            color: swatchColor.withValues(alpha: 0.42),
                            blurRadius: 8,
                            spreadRadius: 0.5,
                          ),
                        ]
                      : null,
                ),
                child: selected
                    ? Icon(Icons.check_rounded, size: 15, color: onSwatch)
                    : null,
              ),
              const SizedBox(width: 8),
              Text(
                option.label,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected
                      ? (isDark ? option.logoTop : option.lightPrimary)
                      : theme.colorScheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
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
