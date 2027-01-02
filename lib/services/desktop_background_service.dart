import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

class DesktopBackgroundService with WindowListener, TrayListener {
  DesktopBackgroundService._();

  static final DesktopBackgroundService _instance =
      DesktopBackgroundService._();
  static bool _initialized = false;

  static bool get _isDesktop =>
      Platform.isLinux || Platform.isMacOS || Platform.isWindows;

  static Future<void> initialize() async {
    if (!_isDesktop || _initialized) return;

    await windowManager.ensureInitialized();
    try {
      // Remove any stale tray indicator left over from a Dart hot restart.
      try {
        await trayManager.destroy();
      } catch (_) {}
      await _instance._configureTray();
      trayManager.removeListener(_instance);
      windowManager.removeListener(_instance);
      trayManager.addListener(_instance);
      windowManager.addListener(_instance);
      await windowManager.setPreventClose(true);
      _initialized = true;
    } catch (error, stackTrace) {
      _initialized = false;
      trayManager.removeListener(_instance);
      windowManager.removeListener(_instance);
      try {
        await windowManager.setPreventClose(false);
        await trayManager.destroy();
      } catch (cleanupError, cleanupStackTrace) {
        debugPrint(
          'Desktop background cleanup failed: $cleanupError\n'
          '$cleanupStackTrace',
        );
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  Future<void> _configureTray() async {
    final supportDir = await getApplicationSupportDirectory();
    final iconDir = Directory(p.join(supportDir.path, 'tray'));
    await iconDir.create(recursive: true);
    final iconFile = File(p.join(iconDir.path, 'ferrogram_logo.png'));
    if (!await iconFile.exists()) {
      final iconData = await rootBundle.load(
        'assets/images/ferrogram_logo.png',
      );
      await iconFile.writeAsBytes(iconData.buffer.asUint8List(), flush: true);
    }

    await trayManager.setIcon(iconFile.path);
    if (!Platform.isLinux) {
      await trayManager.setToolTip('FerroGram');
    }
    await trayManager.setContextMenu(
      Menu(
        items: [
          MenuItem(key: 'show_window', label: 'Open FerroGram'),
          MenuItem.separator(),
          MenuItem(key: 'quit', label: 'Quit FerroGram'),
        ],
      ),
    );
  }

  @override
  void onWindowClose() {
    unawaited(_runWindowAction(windowManager.hide, 'hide'));
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case 'show_window':
        unawaited(_showWindow());
      case 'quit':
        unawaited(_quit());
    }
  }

  Future<void> _showWindow() async {
    try {
      await windowManager.show();
      await windowManager.focus();
    } catch (error, stackTrace) {
      _logFailure('show FerroGram', error, stackTrace);
    }
  }

  Future<void> _quit() async {
    _initialized = false;
    trayManager.removeListener(this);
    windowManager.removeListener(this);
    try {
      await trayManager.destroy();
    } catch (error, stackTrace) {
      _logFailure('remove FerroGram tray icon', error, stackTrace);
    }
    try {
      await windowManager.setPreventClose(false);
    } catch (_) {}
    try {
      await windowManager.destroy();
    } catch (error, stackTrace) {
      _logFailure('quit FerroGram', error, stackTrace);
    }
  }

  Future<void> _runWindowAction(
    Future<void> Function() action,
    String actionName,
  ) async {
    try {
      await action();
    } catch (error, stackTrace) {
      _logFailure('$actionName FerroGram window', error, stackTrace);
    }
  }

  void _logFailure(String action, Object error, StackTrace stackTrace) {
    debugPrint('Could not $action: $error\n$stackTrace');
  }
}
