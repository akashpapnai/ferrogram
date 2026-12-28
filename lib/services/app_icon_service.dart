import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../theme/app_theme.dart';
import '../widgets/ferrogram_logo.dart';

/// Updates the running desktop window / taskbar / dock icon to match the active
/// [AppAccentTheme]. Safe no-op on platforms that don't support dynamic icons.
class AppIconService {
  static const MethodChannel _channel =
      MethodChannel('com.ferrogram.ferrogram/app_icon');
  static const int _iconVersion = 1;

  static bool get _supported => Platform.isLinux || Platform.isMacOS;

  static Future<void> applyAccentTheme(AppAccentTheme accent) async {
    if (!_supported) return;
    try {
      final supportDir = await getApplicationSupportDirectory();
      final iconDir = Directory(p.join(supportDir.path, 'theme_icons'));
      await iconDir.create(recursive: true);

      final iconFile = File(
        p.join(iconDir.path, 'ferrogram_icon_v${_iconVersion}_${accent.name}.png'),
      );
      if (!await iconFile.exists()) {
        final pngBytes = await FerroGramLogo.renderPngBytes(accent, size: 256);
        await iconFile.writeAsBytes(pngBytes, flush: true);
      }

      await _channel.invokeMethod<void>('setWindowIcon', {
        'path': iconFile.path,
      });
    } on MissingPluginException {
      // Platform runner does not expose dynamic taskbar icon switching.
    } catch (_) {
      // Non-fatal cosmetic update.
    }
  }
}
