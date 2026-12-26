import 'package:ferrogram/screens/onboarding_screen.dart';
import 'package:ferrogram/services/telegram_service.dart';
import 'package:ferrogram/state/drive_controller.dart';
import 'package:ferrogram/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _NoopTelegramService extends TelegramService {
  @override
  void prewarmForLogin({
    required int apiId,
    required String apiHash,
    int? dcId,
  }) {}
}

void main() {
  for (final size in [const Size(360, 720), const Size(1280, 800)]) {
    testWidgets(
        'transitions from API credentials to phone step cleanly at ${size.width.toInt()}x${size.height.toInt()}',
        (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final controller =
          DriveController(telegramService: _NoopTelegramService());
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: controller,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const OnboardingScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('1. API Credentials'), findsOneWidget);

      await tester.enterText(find.byType(TextFormField).at(0), '12345678');
      await tester.enterText(
        find.byType(TextFormField).at(1),
        '0123456789abcdef0123456789abcdef',
      );
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      expect(find.text('2. Phone Number'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Entering a 3-digit international dial code should also render cleanly.
      await tester.enterText(find.byType(TextFormField), '+9779812345678');
      await tester.pumpAndSettle();
      expect(find.text('+977'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
