import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import 'screens/drive_home_screen.dart';
import 'screens/onboarding_screen.dart';
import 'services/background_transfer_service.dart';
import 'services/database_service.dart';
import 'services/desktop_background_service.dart';
import 'services/secure_prefs_service.dart';
import 'state/drive_controller.dart';
import 'theme/app_theme.dart';
import 'widgets/app_lock_screen.dart';
import 'widgets/ferrogram_logo.dart';

void _logCrash(String source, Object error, StackTrace? stack) {
  final entry =
      '[${DateTime.now().toIso8601String()}] [$source] $error\n${stack ?? ''}\n---\n';
  debugPrint(entry);
  unawaited(() async {
    try {
      final dir = await getApplicationSupportDirectory();
      await dir.create(recursive: true);
      final file = File(p.join(dir.path, 'ferrogram_crash.log'));
      await file.writeAsString(entry, mode: FileMode.append, flush: true);
    } catch (_) {}
  }());
}

void main() {
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      _logCrash('FlutterError', details.exception, details.stack);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      _logCrash('PlatformDispatcher', error, stack);
      return true;
    };
    DatabaseService.ensureInitializedForPlatform();
    BackgroundTransferService.init();
    try {
      await DesktopBackgroundService.initialize();
    } catch (error, stack) {
      _logCrash('DesktopBackground', error, stack);
    }
    final prefsService = SecurePrefsService();
    final initialPrefs = await prefsService.loadStartupPrefs();
    runApp(
      FerroGramApp(
        prefsService: prefsService,
        initialPrefs: initialPrefs,
      ),
    );
  }, (error, stack) {
    _logCrash('Zone', error, stack);
  });
}

class FerroGramApp extends StatelessWidget {
  const FerroGramApp({
    super.key,
    this.prefsService,
    this.initialPrefs,
  });

  final SecurePrefsService? prefsService;
  final PreloadedPrefs? initialPrefs;

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider(
      create: (_) => DriveController(
        prefsService: prefsService,
        initialPrefs: initialPrefs,
      )..initialize(),
      child: Consumer<DriveController>(
        builder: (context, controller, _) {
          return MaterialApp(
            title: 'FerroGram',
            debugShowCheckedModeBanner: false,
            themeMode: controller.themeMode,
            theme: AppTheme.light(accent: controller.accentTheme),
            darkTheme: AppTheme.dark(accent: controller.accentTheme),
            home: controller.initializing
                ? const _SplashScreen()
                : controller.isReady
                    ? const AppLockGate(child: DriveHomeScreen())
                    : const OnboardingScreen(),
          );
        },
      ),
    );
  }
}

class _SplashScreen extends StatelessWidget {
  const _SplashScreen();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FerroGramLogo(
              size: 88,
              borderRadius: 22,
            ),
            const SizedBox(height: 16),
            Text(
              'FerroGram',
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 18),
            const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
          ],
        ),
      ),
    );
  }
}
