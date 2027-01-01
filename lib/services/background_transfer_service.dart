import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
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
  static const MethodChannel _notifChannel = MethodChannel(
    'com.ferrogram.ferrogram/transfer_notification',
  );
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
    double progress = 0.0,
    bool indeterminate = false,
    bool force = false,
  }) {
    if (!_supported) return Future.value();
    final next = _opQueue.then((_) async {
      await _syncInternal(
        activeCount: activeCount,
        title: title,
        text: text,
        progress: progress,
        indeterminate: indeterminate,
        force: force,
      );
    });
    _opQueue = next.catchError((Object _) {});
    return next;
  }

  Future<void> _updateProgressNotification({
    required String title,
    required String text,
    required double progress,
    required bool indeterminate,
  }) async {
    try {
      final pct = (progress.clamp(0.0, 1.0) * 100).round();
      await _notifChannel.invokeMethod<void>('updateProgress', {
        'title': title,
        'text': text,
        'progress': pct,
        'indeterminate': indeterminate,
      });
    } catch (_) {}
  }

  Future<void> _syncInternal({
    required int activeCount,
    required String? title,
    required String? text,
    required double progress,
    required bool indeterminate,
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
    final resolvedText =
        text ??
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
        }
        await _updateProgressNotification(
          title: resolvedTitle,
          text: resolvedText,
          progress: progress,
          indeterminate: indeterminate,
        );
        _active = true;
        _lastUpdate = now;
      } catch (_) {
        _lastStartFailure = now;
      }
      return;
    }

    if (!force &&
        now.difference(_lastUpdate) < const Duration(milliseconds: 500)) {
      return;
    }
    _lastUpdate = now;
    await _updateProgressNotification(
      title: resolvedTitle,
      text: resolvedText,
      progress: progress,
      indeterminate: indeterminate,
    );
  }

  Future<void> stop() {
    if (!_supported) return Future.value();
    final next = _opQueue.then((_) => _stopInternal());
    _opQueue = next.catchError((Object _) {});
    return next;
  }

  Future<void> notifyCompleted({
    required String title,
    required String text,
  }) async {
    if (!_supported) return;
    try {
      await _notifChannel.invokeMethod<void>('notifyCompleted', {
        'title': title,
        'text': text,
      });
    } on PlatformException catch (error) {
      debugPrint('Could not show transfer completion notification: $error');
    }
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
