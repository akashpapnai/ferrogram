import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// Desktop notification & system-tray bridge with zero extra pub dependencies.
///
/// Uses OS-native notification mechanisms (`notify-send` on Linux, `osascript`
/// on macOS, PowerShell toast/balloon on Windows) and forwards tray status
/// updates to `com.ferrogram.ferrogram/desktop_tray` when implemented natively.
class DesktopNotifyService {
  static const MethodChannel _trayChannel =
      MethodChannel('com.ferrogram.ferrogram/desktop_tray');

  static bool get isDesktop =>
      Platform.isLinux || Platform.isMacOS || Platform.isWindows;

  bool enabled = true;

  Future<void> notify({
    required String title,
    required String body,
  }) async {
    if (!enabled || !isDesktop) return;
    try {
      if (Platform.isLinux) {
        await Process.run(
          'notify-send',
          ['--app-name=FerroGram', title, body],
        );
      } else if (Platform.isMacOS) {
        final safeTitle = _escapeAppleScript(title);
        final safeBody = _escapeAppleScript(body);
        await Process.run(
          'osascript',
          ['-e', 'display notification "$safeBody" with title "$safeTitle"'],
        );
      } else if (Platform.isWindows) {
        final safeTitle = _escapePs(title);
        final safeBody = _escapePs(body);
        final script = '''
Add-Type -AssemblyName System.Windows.Forms
\$n = New-Object System.Windows.Forms.NotifyIcon
\$n.Icon = [System.Drawing.SystemIcons]::Information
\$n.Visible = \$true
\$n.ShowBalloonTip(4000, '$safeTitle', '$safeBody', [System.Windows.Forms.ToolTipIcon]::Info)
Start-Sleep -Milliseconds 4200
\$n.Dispose()
''';
        unawaited(
          Process.run(
            'powershell',
            ['-NoProfile', '-WindowStyle', 'Hidden', '-Command', script],
          ).catchError((Object _) => ProcessResult(0, 1, '', '')),
        );
      }
    } catch (_) {
      // Never fail transfers if notification tooling is missing.
    }
  }

  /// Updates the native system tray tooltip/badge when a native tray host exists.
  Future<void> updateTrayStatus({
    required int activeTransfers,
    String? summary,
  }) async {
    if (!isDesktop) return;
    try {
      await _trayChannel.invokeMethod<void>('updateStatus', {
        'activeTransfers': activeTransfers,
        'summary': summary ?? (activeTransfers > 0 ? '$activeTransfers active transfer(s)' : 'Idle'),
      });
    } catch (_) {
      // Safe no-op when native tray host isn't registered.
    }
  }

  String _escapeAppleScript(String value) =>
      value.replaceAll('\\', '\\\\').replaceAll('"', '\\"');

  String _escapePs(String value) => value.replaceAll("'", "''");
}
