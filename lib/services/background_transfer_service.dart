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
  static DateTime _lastStartFailure = DateTime.fromMillisecondsSinceEpoch(0);
  static bool _active = false;
  static Future<void> _opQueue = Future.value();

  static bool get _supported => Platform.isAndroid;

  static void init() {
    if (!_supported || _initialized) return;
    try {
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
      _initialized = true;
    } catch (_) {
      // Leave _initialized false so a future call can retry safely.
    }
  }

  Future<void> sync({
    required int activeCount,
    required String? title,
    required String? text,
    bool force = false,
  }) {
    if (!_supported) return Future.value();
    final next = _opQueue.then((_) async {
      await _syncInternal(
        activeCount: activeCount,
        title: title,
        text: text,
        force: force,
      );
    });
    _opQueue = next.catchError((Object _) {});
    return next;
  }

  Future<void> _syncInternal({
    required int activeCount,
    required String? title,
    required String? text,
    required bool force,
  }) async {
    init();
    if (!_initialized) return;

    if (activeCount <= 0) {
      await _stopInternal();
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
      if (!force &&
          now.difference(_lastStartFailure) < const Duration(seconds: 10)) {
        return;
      }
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
        _lastStartFailure = now;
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

  Future<void> stop() {
    if (!_supported) return Future.value();
    final next = _opQueue.then((_) => _stopInternal());
    _opQueue = next.catchError((Object _) {});
    return next;
  }

  Future<void> _stopInternal() async {
    if (!_active) return;
    try {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
      _active = false;
    } catch (_) {}
  }
}
