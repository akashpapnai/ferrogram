import 'dart:async';

/// Configuration for optional transfer bandwidth limits and active schedule hours.
class TransferScheduleConfig {
  const TransferScheduleConfig({
    this.maxUploadBytesPerSec = 0,
    this.maxDownloadBytesPerSec = 0,
    this.scheduleEnabled = false,
    this.startHour = 22,
    this.endHour = 7,
  });

  /// `0` means unlimited.
  final int maxUploadBytesPerSec;

  /// `0` means unlimited.
  final int maxDownloadBytesPerSec;

  /// When `true`, queued background transfers only run inside `[startHour, endHour)`.
  final bool scheduleEnabled;

  /// Inclusive hour in 0..23 (local time).
  final int startHour;

  /// Exclusive hour in 0..23 (local time). May wrap past midnight (e.g. 22 -> 7).
  final int endHour;

  bool isWithinSchedule([DateTime? now]) {
    if (!scheduleEnabled) return true;
    final hour = (now ?? DateTime.now()).hour;
    if (startHour == endHour) return true;
    if (startHour < endHour) {
      return hour >= startHour && hour < endHour;
    }
    // Overnight window (e.g. 22:00 -> 07:00).
    return hour >= startHour || hour < endHour;
  }

  /// Returns how long until the next allowed schedule window starts, or
  /// [Duration.zero] if transfers are currently allowed.
  Duration delayUntilNextWindow([DateTime? now]) {
    final current = now ?? DateTime.now();
    if (isWithinSchedule(current)) return Duration.zero;
    var nextStart = DateTime(current.year, current.month, current.day, startHour);
    if (!nextStart.isAfter(current)) {
      nextStart = nextStart.add(const Duration(days: 1));
    }
    return nextStart.difference(current);
  }

  String get windowLabel {
    String fmt(int h) => '${h.toString().padLeft(2, '0')}:00';
    return '${fmt(startHour)} – ${fmt(endHour)}';
  }

  TransferScheduleConfig copyWith({
    int? maxUploadBytesPerSec,
    int? maxDownloadBytesPerSec,
    bool? scheduleEnabled,
    int? startHour,
    int? endHour,
  }) {
    return TransferScheduleConfig(
      maxUploadBytesPerSec: maxUploadBytesPerSec ?? this.maxUploadBytesPerSec,
      maxDownloadBytesPerSec:
          maxDownloadBytesPerSec ?? this.maxDownloadBytesPerSec,
      scheduleEnabled: scheduleEnabled ?? this.scheduleEnabled,
      startHour: startHour ?? this.startHour,
      endHour: endHour ?? this.endHour,
    );
  }
}

/// Simple token-bucket rate limiter shared across concurrent transfers.
class _TokenBucket {
  _TokenBucket([this._bytesPerSecond = 0]);

  int _bytesPerSecond;
  double _tokens = 0;
  DateTime _lastRefill = DateTime.now();
  Future<void> _tail = Future<void>.value();

  int get bytesPerSecond => _bytesPerSecond;

  set bytesPerSecond(int value) {
    _bytesPerSecond = value < 0 ? 0 : value;
    _tokens = _bytesPerSecond.toDouble();
    _lastRefill = DateTime.now();
  }

  /// Waits until [bytes] may proceed under the current rate limit.
  Future<void> consume(int bytes) {
    if (_bytesPerSecond <= 0 || bytes <= 0) return Future<void>.value();
    final next = _tail.then((_) => _consumeLocked(bytes));
    _tail = next.catchError((Object _) {});
    return next;
  }

  Future<void> _consumeLocked(int bytes) async {
    final rate = _bytesPerSecond;
    if (rate <= 0 || bytes <= 0) return;

    var remaining = bytes.toDouble();
    while (remaining > 0) {
      final currentRate = _bytesPerSecond;
      if (currentRate <= 0) return;

      final now = DateTime.now();
      final elapsedSec = now.difference(_lastRefill).inMicroseconds / 1e6;
      if (elapsedSec > 0) {
        final maxBurst =
            (currentRate * 1.0).clamp(65536.0, 4.0 * 1024 * 1024);
        _tokens =
            (_tokens + elapsedSec * currentRate).clamp(0.0, maxBurst).toDouble();
        _lastRefill = now;
      }

      if (_tokens >= remaining) {
        _tokens -= remaining;
        return;
      }

      if (_tokens > 0) {
        remaining -= _tokens;
        _tokens = 0;
      }

      final waitSec = remaining / currentRate;
      final waitMs = (waitSec * 1000).ceil().clamp(5, 250);
      await Future<void>.delayed(Duration(milliseconds: waitMs));
    }
  }
}

/// Manages global upload & download rate limits and scheduling state.
class BandwidthLimiter {
  BandwidthLimiter([TransferScheduleConfig initial = const TransferScheduleConfig()])
      : _config = initial,
        _uploadBucket = _TokenBucket(initial.maxUploadBytesPerSec),
        _downloadBucket = _TokenBucket(initial.maxDownloadBytesPerSec);

  TransferScheduleConfig _config;
  final _TokenBucket _uploadBucket;
  final _TokenBucket _downloadBucket;

  TransferScheduleConfig get config => _config;

  void updateConfig(TransferScheduleConfig next) {
    _config = next;
    _uploadBucket.bytesPerSecond = next.maxUploadBytesPerSec;
    _downloadBucket.bytesPerSecond = next.maxDownloadBytesPerSec;
  }

  Future<void> throttleUpload(int bytes) => _uploadBucket.consume(bytes);

  Future<void> throttleDownload(int bytes) => _downloadBucket.consume(bytes);

  bool isWithinSchedule([DateTime? now]) => _config.isWithinSchedule(now);

  Duration delayUntilNextWindow([DateTime? now]) =>
      _config.delayUntilNextWindow(now);
}
