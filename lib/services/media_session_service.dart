import 'dart:io';

import 'package:flutter/services.dart';

/// Publishes active playback to Android's system media controls.
class MediaSessionService {
  MediaSessionService._();

  static final MediaSessionService instance = MediaSessionService._();
  static const MethodChannel _channel =
      MethodChannel('com.ferrogram.ferrogram/media_session');

  String? _owner;
  String? _title;
  bool? _playing;
  DateTime _lastUpdate = DateTime.fromMillisecondsSinceEpoch(0);
  Future<void> Function()? _onPlay;
  Future<void> Function()? _onPause;
  Future<void> Function()? _onNext;
  Future<void> Function()? _onPrevious;
  Future<void> Function(Duration position)? _onSeek;

  Future<void> update({
    required String owner,
    required String title,
    required Duration position,
    required Duration duration,
    required bool playing,
    Future<void> Function()? onPlay,
    Future<void> Function()? onPause,
    Future<void> Function()? onNext,
    Future<void> Function()? onPrevious,
    Future<void> Function(Duration position)? onSeek,
  }) async {
    if (!Platform.isAndroid) return;

    _onPlay = onPlay;
    _onPause = onPause;
    _onNext = onNext;
    _onPrevious = onPrevious;
    _onSeek = onSeek;

    final now = DateTime.now();
    final changed = _owner != owner || _title != title || _playing != playing;
    if (!changed && (!playing || now.difference(_lastUpdate).inSeconds < 1)) {
      return;
    }

    _owner = owner;
    _title = title;
    _playing = playing;
    _lastUpdate = now;
    _installHandler();
    try {
      await _channel.invokeMethod<void>('update', {
        'title': title,
        'positionMs': position.inMilliseconds,
        'durationMs': duration.inMilliseconds,
        'playing': playing,
        'hasPrevious': onPrevious != null,
        'hasNext': onNext != null,
      });
    } catch (_) {}
  }

  Future<void> clear(String owner) async {
    if (!Platform.isAndroid || _owner != owner) return;
    _owner = null;
    _title = null;
    _playing = null;
    _onPlay = null;
    _onPause = null;
    _onNext = null;
    _onPrevious = null;
    _onSeek = null;
    try {
      await _channel.invokeMethod<void>('clear');
    } catch (_) {}
  }

  void _installHandler() {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'play':
          await _onPlay?.call();
        case 'pause':
          await _onPause?.call();
        case 'next':
          await _onNext?.call();
        case 'previous':
          await _onPrevious?.call();
        case 'seekTo':
          final args = call.arguments as Map<Object?, Object?>?;
          final position = (args?['positionMs'] as num?)?.toInt();
          if (position != null) {
            await _onSeek?.call(Duration(milliseconds: position));
          }
      }
    });
  }
}
