import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../theme/app_theme.dart';
import '../widgets/ferrogram_logo.dart';

/// Updates the app icon and launcher entries supported by each platform.
class AppIconService {
  static const MethodChannel _channel = MethodChannel(
    'com.ferrogram.ferrogram/app_icon',
  );
  static const int _iconVersion = 1;
  static const String _desktopEntryName = 'com.ferrogram.ferrogram.desktop';
  static const String _desktopEntryMarker =
      '# FerroGram managed accent icon override';

  static bool get _supported => Platform.isLinux || Platform.isMacOS;

  static Future<void> applyAccentTheme(AppAccentTheme accent) async {
    if (Platform.isAndroid) {
      try {
        await _channel.invokeMethod<void>('setAccentIcon', {
          'accent': accent.name,
        });
      } on MissingPluginException {
        // The Android runner may not expose dynamic launcher icons.
      } catch (error) {
        debugPrint('Could not update FerroGram Android launcher icon: $error');
      }
      return;
    }
    if (!_supported) return;
    try {
      final supportDir = await getApplicationSupportDirectory();
      final iconDir = Directory(p.join(supportDir.path, 'theme_icons'));
      await iconDir.create(recursive: true);

      final iconFile = File(
        p.join(
          iconDir.path,
          'ferrogram_icon_v${_iconVersion}_${accent.name}.png',
        ),
      );
      if (!await iconFile.exists()) {
        final pngBytes = await FerroGramLogo.renderPngBytes(accent, size: 256);
        await iconFile.writeAsBytes(pngBytes, flush: true);
      }

      if (Platform.isLinux) {
        await _applyLinuxLauncherIcon(iconFile);
      }

      await _channel.invokeMethod<void>('setWindowIcon', {
        'path': iconFile.path,
      });
    } on MissingPluginException {
      // Platform runner does not expose dynamic taskbar icon switching.
    } catch (error) {
      debugPrint('Could not update FerroGram desktop icon: $error');
    }
  }

  static Future<void> _applyLinuxLauncherIcon(File iconFile) async {
    final dataDirs =
        Platform.environment['XDG_DATA_DIRS'] ?? '/usr/local/share:/usr/share';
    File? packagedEntry;
    for (final dataDir in dataDirs.split(':')) {
      if (dataDir.isEmpty) continue;
      final candidate = File(
        p.join(dataDir, 'applications', _desktopEntryName),
      );
      if (await candidate.exists()) {
        packagedEntry = candidate;
        break;
      }
    }
    if (packagedEntry == null) return;

    final configuredDataHome = Platform.environment['XDG_DATA_HOME'];
    final home = Platform.environment['HOME'];
    final dataHome =
        configuredDataHome != null && p.isAbsolute(configuredDataHome)
        ? configuredDataHome
        : home == null || home.isEmpty
        ? null
        : p.join(home, '.local', 'share');
    if (dataHome == null) return;

    final userApplicationsDir = Directory(p.join(dataHome, 'applications'));
    await userApplicationsDir.create(recursive: true);
    final userEntry = File(p.join(userApplicationsDir.path, _desktopEntryName));

    final packagedContents = await packagedEntry.readAsString();
    final existingContents = await userEntry.exists()
        ? await userEntry.readAsString()
        : null;
    final desktopEntry = prepareLauncherDesktopEntry(
      packagedContents: packagedContents,
      existingContents: existingContents,
    );
    if (desktopEntry == null) return;

    final updatedEntry = replaceDesktopEntryIcon(desktopEntry, iconFile.path);
    if (updatedEntry != desktopEntry) {
      await userEntry.writeAsString(updatedEntry, flush: true);
    }
  }

  @visibleForTesting
  static String? prepareLauncherDesktopEntry({
    required String packagedContents,
    required String? existingContents,
  }) {
    if (existingContents?.contains(_desktopEntryMarker) ?? false) {
      return existingContents;
    }
    if (existingContents != null &&
        _normalizeDesktopEntry(existingContents) !=
            _normalizeDesktopEntry(packagedContents)) {
      return null;
    }

    final contents = existingContents ?? packagedContents;
    return contents.replaceFirst(
      '[Desktop Entry]',
      '[Desktop Entry]\n$_desktopEntryMarker',
    );
  }

  static String _normalizeDesktopEntry(String contents) {
    final sections = <String, List<String>>{};
    var section = '';
    for (final line in contents.split(RegExp(r'\r?\n'))) {
      final value = line.trim();
      if (value.isEmpty || value.startsWith('#')) continue;
      if (value.startsWith('[') && value.endsWith(']')) {
        section = value;
        sections.putIfAbsent(section, () => []);
      } else {
        sections.putIfAbsent(section, () => []).add(value);
      }
    }

    final sectionNames = sections.keys.toList()..sort();
    return sectionNames
        .map((name) {
          final values = sections[name]!..sort();
          return '$name\n${values.join('\n')}';
        })
        .join('\n');
  }

  @visibleForTesting
  static String replaceDesktopEntryIcon(String contents, String iconPath) {
    final iconLine = RegExp(r'^Icon=.*$', multiLine: true);
    if (!iconLine.hasMatch(contents)) {
      throw const FormatException('Desktop entry has no Icon field.');
    }
    final escapedPath = iconPath
        .replaceAll(r'\', r'\\')
        .replaceAll('\n', r'\n')
        .replaceAll('\r', r'\r')
        .replaceAll('\t', r'\t')
        .replaceAll(' ', r'\s');
    return contents.replaceFirst(iconLine, 'Icon=$escapedPath');
  }
}
