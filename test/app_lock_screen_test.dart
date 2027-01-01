import 'package:ferrogram/screens/settings_screen.dart';
import 'package:ferrogram/services/secure_prefs_service.dart';
import 'package:ferrogram/state/drive_controller.dart';
import 'package:ferrogram/theme/app_theme.dart';
import 'package:ferrogram/widgets/app_lock_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _InMemoryPrefs extends SecurePrefsService {
  _InMemoryPrefs({int initialTimeout = 60})
    : storedTimeout = initialTimeout,
      super(enableLinuxFallback: false);

  int storedTimeout;

  @override
  Future<int> loadAppLockTimeoutSeconds() async => storedTimeout;

  @override
  Future<void> saveAppLockTimeoutSeconds(int seconds) async {
    storedTimeout = seconds == SecurePrefsService.appLockUntilDeviceLock
        ? SecurePrefsService.appLockUntilDeviceLock
        : seconds.clamp(0, 3600);
  }
}

void main() {
  const screenLockChannel = MethodChannel(
    'com.ferrogram.ferrogram/screen_lock',
  );

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    const audioGlobal = MethodChannel('xyz.luan/audioplayers.global');
    const audioChannel = MethodChannel('xyz.luan/audioplayers');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audioGlobal, (_) async => null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audioChannel, (_) async => null);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(screenLockChannel, null);
  });

  group('Auto-lock until device screen lock', () {
    test('DriveController persists appLockUntilDeviceLock (-1) without clamping', () async {
      final prefs = _InMemoryPrefs();
      final controller = DriveController(prefsService: prefs);
      addTearDown(controller.dispose);

      await controller.setAppLockTimeoutSeconds(
        SecurePrefsService.appLockUntilDeviceLock,
      );
      expect(
        controller.appLockTimeoutSeconds,
        SecurePrefsService.appLockUntilDeviceLock,
      );
      expect(prefs.storedTimeout, SecurePrefsService.appLockUntilDeviceLock);
      expect(await prefs.loadAppLockTimeoutSeconds(), -1);
    });

    testWidgets('AppLockGate stays unlocked on app switch and locks on screen lock', (tester) async {
      var pendingLocked = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(screenLockChannel, (call) async {
            if (call.method == 'consumeScreenLocked') {
              final value = pendingLocked;
              pendingLocked = false;
              return value;
            }
            if (call.method == 'clearPending') {
              pendingLocked = false;
              return null;
            }
            return null;
          });

      final prefs = _InMemoryPrefs(
        initialTimeout: SecurePrefsService.appLockUntilDeviceLock,
      );
      final controller = DriveController(
        prefsService: prefs,
        initialPrefs: const PreloadedPrefs(
          themeMode: ThemeMode.dark,
          accentTheme: AppAccentTheme.amber,
          gridView: false,
          maxConcurrentTransfers: 2,
          encryptByDefault: false,
          passphrase: null,
          appLockEnabled: true,
          hasAppLockPin: true,
          appLockTimeoutSeconds: SecurePrefsService.appLockUntilDeviceLock,
        ),
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: controller,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const AppLockGate(child: Text('UNLOCKED_HOME')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Reopening without a device screen lock stays unlocked.
      expect(find.text('UNLOCKED_HOME'), findsOneWidget);

      // Background and resume WITHOUT locking device screen -> stays unlocked.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('UNLOCKED_HOME'), findsOneWidget);

      // Background, lock device screen, then resume -> locks.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      pendingLocked = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.byType(AppLockScreen), findsOneWidget);
      expect(find.text('UNLOCKED_HOME'), findsNothing);

      // Unlock again, then receive live onScreenLocked push event -> locks immediately.
      tester.widget<AppLockScreen>(find.byType(AppLockScreen)).onUnlocked!();
      await tester.pumpAndSettle();
      expect(find.text('UNLOCKED_HOME'), findsOneWidget);

      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            screenLockChannel.name,
            const StandardMethodCodec().encodeMethodCall(
              const MethodCall('onScreenLocked'),
            ),
            (_) {},
          );
      await tester.pumpAndSettle();
      expect(find.byType(AppLockScreen), findsOneWidget);
      expect(find.text('UNLOCKED_HOME'), findsNothing);
    });

    testWidgets('AppLockGate locks on cold start when the device is locked', (tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(screenLockChannel, (call) async {
            if (call.method == 'consumeScreenLocked') return true;
            return null;
          });

      final controller = DriveController(
        initialPrefs: const PreloadedPrefs(
          themeMode: ThemeMode.dark,
          accentTheme: AppAccentTheme.amber,
          gridView: false,
          maxConcurrentTransfers: 2,
          encryptByDefault: false,
          passphrase: null,
          appLockEnabled: true,
          hasAppLockPin: true,
          appLockTimeoutSeconds: SecurePrefsService.appLockUntilDeviceLock,
        ),
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: controller,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const AppLockGate(child: Text('UNLOCKED_HOME')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AppLockScreen), findsOneWidget);
      expect(find.text('UNLOCKED_HOME'), findsNothing);
    });

    testWidgets('SettingsScreen offers "Until screen lock" option and persists it', (tester) async {
      tester.view.physicalSize = const Size(1280, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final prefs = _InMemoryPrefs();
      final controller = DriveController(
        prefsService: prefs,
        initialPrefs: const PreloadedPrefs(
          themeMode: ThemeMode.dark,
          accentTheme: AppAccentTheme.amber,
          gridView: false,
          maxConcurrentTransfers: 2,
          encryptByDefault: false,
          passphrase: null,
          appLockEnabled: true,
          hasAppLockPin: true,
          appLockTimeoutSeconds: 60,
        ),
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: controller,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const SettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Auto-lock after background'));
      await tester.pumpAndSettle();

      // Open dropdown (currently showing '1 minute').
      await tester.tap(find.text('1 minute'));
      await tester.pumpAndSettle();

      expect(find.text('Until screen lock'), findsOneWidget);
      await tester.tap(find.text('Until screen lock'));
      await tester.pumpAndSettle();

      expect(
        controller.appLockTimeoutSeconds,
        SecurePrefsService.appLockUntilDeviceLock,
      );
      expect(prefs.storedTimeout, SecurePrefsService.appLockUntilDeviceLock);
      expect(
        find.text('Stays unlocked until you lock your device screen.'),
        findsOneWidget,
      );
    });
  });
}
