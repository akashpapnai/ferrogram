import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'screens/drive_home_screen.dart';
import 'screens/onboarding_screen.dart';
import 'services/background_transfer_service.dart';
import 'services/database_service.dart';
import 'state/drive_controller.dart';
import 'theme/app_theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  DatabaseService.ensureInitializedForPlatform();
  BackgroundTransferService.init();
  runApp(const FerroGramApp());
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
