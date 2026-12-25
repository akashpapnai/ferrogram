import 'dart:async';

enum TransferDirection { upload, download }

enum TransferStatus { queued, running, paused, completed, failed, cancelled }

class TransferCancelledException implements Exception {
  const TransferCancelledException();

  @override
  String toString() => 'Transfer cancelled.';
}

/// Cooperative pause/resume/cancel controller for an active transfer task.
class TransferControl {
  bool _paused = false;
  bool _cancelled = false;
  Completer<void>? _resumeCompleter;

  bool get isPaused => _paused;
  bool get isCancelled => _cancelled;

  void pause() {
    if (_cancelled || _paused) return;
    _paused = true;
    _resumeCompleter = Completer<void>();
  }

  void resume() {
    if (!_paused) return;
    _paused = false;
    final completer = _resumeCompleter;
    _resumeCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  void cancel() {
    _cancelled = true;
    _paused = false;
    final completer = _resumeCompleter;
    _resumeCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  /// Awaits while paused, and throws [TransferCancelledException] if cancelled.
  Future<void> checkpoint() async {
    if (_cancelled) throw const TransferCancelledException();
    while (_paused && !_cancelled) {
      final completer = _resumeCompleter;
      if (completer == null) break;
      await completer.future;
    }
    if (_cancelled) throw const TransferCancelledException();
  }
}

class TransferTask {
  TransferTask({
    required this.id,
    required this.fileName,
    required this.direction,
    required this.totalBytes,
    this.transferredBytes = 0,
    this.status = TransferStatus.queued,
    this.detail,
    this.error,
    DateTime? startedAt,
    TransferControl? control,
  })  : startedAt = startedAt ?? DateTime.now(),
        control = control ?? TransferControl();

  final String id;
  final String fileName;
  final TransferDirection direction;
  final int totalBytes;
  int transferredBytes;
  TransferStatus status;
  String? detail;
  String? error;
  final DateTime startedAt;
  final TransferControl control;

  double bytesPerSecond = 0;
  DateTime? _lastSampleTime;
  int _lastSampleBytes = 0;

  /// Updates [transferredBytes] and computes a smoothed rolling transfer speed.
  void updateProgress(int newTransferredBytes) {
    transferredBytes = newTransferredBytes;
    final now = DateTime.now();
    final lastTime = _lastSampleTime;
    if (lastTime == null) {
      _lastSampleTime = now;
      _lastSampleBytes = newTransferredBytes;
      return;
    }

    final elapsedMs = now.difference(lastTime).inMilliseconds;
    if (elapsedMs < 350) return;

    final deltaBytes = newTransferredBytes - _lastSampleBytes;
    if (deltaBytes >= 0) {
      final instant = deltaBytes / (elapsedMs / 1000.0);
      bytesPerSecond =
          bytesPerSecond <= 0 ? instant : (bytesPerSecond * 0.65 + instant * 0.35);
    }
    _lastSampleTime = now;
    _lastSampleBytes = newTransferredBytes;
  }

  /// Resets speed sampling (used on pause/resume so idle time doesn't skew speed).
  void resetSpeedWindow() {
    _lastSampleTime = null;
    _lastSampleBytes = transferredBytes;
    bytesPerSecond = 0;
  }

  bool get isActive =>
      status == TransferStatus.queued ||
      status == TransferStatus.running ||
      status == TransferStatus.paused;

  bool get isFinished =>
      status == TransferStatus.completed ||
      status == TransferStatus.failed ||
      status == TransferStatus.cancelled;

  double get progress {
    if (totalBytes <= 0) return status == TransferStatus.completed ? 1.0 : 0.0;
    return (transferredBytes / totalBytes).clamp(0.0, 1.0);
  }
}
