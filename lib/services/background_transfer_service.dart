import 'dart:io';

import 'package:flutter_foreground_task/flutter_foreground_task.dart';

/// Top-level entry point required by `flutter_foreground_task`.
@pragma('vm:entry-point')
void ferroGramForegroundCallback() {
  FlutterForegroundTask.setTaskHandler(_NoOpTransferTaskHandler());
}

class _NoOpTransferTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}
}

/// Keeps the Android process, CPU, and Wi-Fi awake via a foreground service
/// notification while FerroGram uploads or downloads are running.
///
/// Safe no-op on desktop and iOS platforms.
class BackgroundTransferService {
  static const int _serviceId = 4102;
  static bool _initialized = false;
  static bool _permissionAsked = false;
  static DateTime _lastUpdate = DateTime.fromMillisecondsSinceEpoch(0);
  static bool _active = false;

  static bool get _supported => Platform.isAndroid;

  static void init() {
    if (!_supported || _initialized) return;
    _initialized = true;

    FlutterForegroundTask.initCommunicationPort();
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'ferrogram_transfers',
        channelName: 'FerroGram Transfers',
        channelDescription:
            'Keeps large uploads and downloads running in the background.',
        onlyAlertOnce: true,
        priority: NotificationPriority.LOW,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        autoRunOnBoot: false,
        autoRunOnMyPackageReplaced: false,
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );
  }

  Future<void> sync({
    required int activeCount,
    required String? title,
    required String? text,
    bool force = false,
  }) async {
    if (!_supported) return;
    init();

    if (activeCount <= 0) {
      await stop();
      return;
    }

    if (!_permissionAsked) {
      _permissionAsked = true;
      try {
        final perm = await FlutterForegroundTask.checkNotificationPermission();
        if (perm != NotificationPermission.granted) {
          await FlutterForegroundTask.requestNotificationPermission();
        }
      } catch (_) {
        // Continue best-effort even if permission check fails.
      }
    }

    final resolvedTitle = title ?? 'FerroGram Transfer';
    final resolvedText = text ??
        (activeCount == 1
            ? '1 transfer in progress'
            : '$activeCount transfers in progress');

    final now = DateTime.now();
    if (!_active) {
      try {
        final running = await FlutterForegroundTask.isRunningService;
        if (!running) {
          await FlutterForegroundTask.startService(
            serviceId: _serviceId,
            serviceTypes: const [ForegroundServiceTypes.dataSync],
            notificationTitle: resolvedTitle,
            notificationText: resolvedText,
            callback: ferroGramForegroundCallback,
          );
        } else {
          await FlutterForegroundTask.updateService(
            notificationTitle: resolvedTitle,
            notificationText: resolvedText,
          );
        }
        _active = true;
        _lastUpdate = now;
      } catch (_) {
        // Non-fatal: transfer still proceeds normally in foreground.
      }
      return;
    }

    if (!force && now.difference(_lastUpdate) < const Duration(milliseconds: 750)) {
      return;
    }
    _lastUpdate = now;
    try {
      await FlutterForegroundTask.updateService(
        notificationTitle: resolvedTitle,
        notificationText: resolvedText,
      );
    } catch (_) {}
  }

  Future<void> stop() async {
    if (!_supported) return;
    if (!_active) return;
    _active = false;
    try {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
    } catch (_) {}
  }
}
