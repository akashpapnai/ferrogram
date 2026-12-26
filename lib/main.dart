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
import 'state/drive_controller.dart';
import 'theme/app_theme.dart';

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
  runZonedGuarded(() {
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
    runApp(const FerroGramApp());
  }, (error, stack) {
    _logCrash('Zone', error, stack);
  });
}

class FerroGramApp extends StatelessWidget {
  const FerroGramApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider(
      create: (_) => DriveController()..initialize(),
      child: Consumer<DriveController>(
        builder: (context, controller, _) {
          return MaterialApp(
            title: 'FerroGram',
            debugShowCheckedModeBanner: false,
            themeMode: controller.themeMode,
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            home: controller.initializing
                ? const _SplashScreen()
                : controller.isReady
                    ? const DriveHomeScreen()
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
            ClipRRect(
              borderRadius: BorderRadius.circular(22),
              child: Image.asset(
                'assets/images/ferrogram_logo.png',
                width: 88,
                height: 88,
                filterQuality: FilterQuality.high,
              ),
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
