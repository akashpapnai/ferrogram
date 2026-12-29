import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

import '../models/drive_item.dart';
import 'media_session_service.dart';

enum AudioRepeatMode { off, all, one }

/// Global audio playlist & mini-player state backed by `audioplayers`.
class AudioPlaybackService extends ChangeNotifier {
  AudioPlaybackService() {
    _subs.add(
      _player.onPlayerStateChanged.listen((s) {
        _state = s;
        unawaited(_syncMediaSession());
        notifyListeners();
      }),
    );
    _subs.add(
      _player.onPositionChanged.listen((pos) {
        _position = pos;
        unawaited(_syncMediaSession());
        notifyListeners();
      }),
    );
    _subs.add(
      _player.onDurationChanged.listen((dur) {
        _duration = dur;
        unawaited(_syncMediaSession());
        notifyListeners();
      }),
    );
    _subs.add(
      _player.onPlayerComplete.listen((_) {
        unawaited(_handleTrackCompleted());
      }),
    );
  }

  final AudioPlayer _player = AudioPlayer();
  final List<StreamSubscription<dynamic>> _subs = [];
  final Random _random = Random();

  List<DriveItem> _queue = const [];
  int _currentIndex = -1;
  Future<({Uri? streamUri, File? file})> Function(DriveItem item)? _resolver;

  PlayerState _state = PlayerState.stopped;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _loading = false;
  bool _muted = false;
  double _rate = 1.0;
  bool _shuffle = false;
  AudioRepeatMode _repeat = AudioRepeatMode.off;
  String? _error;

  List<DriveItem> get queue => _queue;
  int get currentIndex => _currentIndex;
  DriveItem? get currentItem =>
      (_currentIndex >= 0 && _currentIndex < _queue.length)
      ? _queue[_currentIndex]
      : null;
  bool get hasActiveTrack => currentItem != null;
  bool get isPlaying => _state == PlayerState.playing;
  bool get isLoading => _loading;
  Duration get position => _position;
  Duration get duration => _duration;
  bool get muted => _muted;
  double get playbackRate => _rate;
  bool get shuffle => _shuffle;
  AudioRepeatMode get repeatMode => _repeat;
  String? get error => _error;
  static const String _mediaSessionOwner = 'audio-playlist';
  bool get hasNext =>
      _queue.isNotEmpty &&
      (_shuffle ||
          _currentIndex + 1 < _queue.length ||
          _repeat == AudioRepeatMode.all);
  bool get hasPrevious =>
      _queue.isNotEmpty &&
      (_currentIndex > 0 || _repeat == AudioRepeatMode.all);

  /// Starts playing [item] with optional folder [playlist] and source [resolver].
  Future<void> playQueue({
    required List<DriveItem> playlist,
    required int startIndex,
    Duration initialPosition = Duration.zero,
    Uri? initialStreamUri,
    File? initialFile,
    Future<({Uri? streamUri, File? file})> Function(DriveItem item)? resolver,
  }) async {
    _queue = List<DriveItem>.from(playlist);
    _currentIndex = startIndex.clamp(0, _queue.length - 1);
    _resolver = resolver;
    await _loadCurrent(
      initialPosition: initialPosition,
      streamUri: initialStreamUri,
      file: initialFile,
    );
  }

  Future<void> _loadCurrent({
    Duration initialPosition = Duration.zero,
    Uri? streamUri,
    File? file,
  }) async {
    final item = currentItem;
    if (item == null) return;

    _loading = true;
    _error = null;
    _position = Duration.zero;
    _duration = Duration.zero;
    notifyListeners();

    try {
      var uri = streamUri;
      var localFile = file;
      var sourceStarted = false;
      if (uri == null && localFile == null && _resolver != null) {
        final resolved = await _resolver!(item);
        uri = resolved.streamUri;
        localFile = resolved.file;
      }

      if (uri != null) {
        await _player.play(
          UrlSource(uri.toString(), mimeType: item.mimeType),
          position: initialPosition > Duration.zero ? initialPosition : null,
        );
        sourceStarted = true;
      } else if (localFile != null) {
        await _player.play(
          DeviceFileSource(localFile.path, mimeType: item.mimeType),
          position: initialPosition > Duration.zero ? initialPosition : null,
        );
        sourceStarted = true;
      } else {
        _error = 'No audio source available for ${item.name}.';
      }
      if (_muted) {
        await _player.setVolume(0.0);
      }
      if (_rate != 1.0) {
        await _player.setPlaybackRate(_rate);
      }
      if (sourceStarted && initialPosition > Duration.zero) {
        _position = initialPosition;
      }
    } catch (e) {
      _error = 'Audio playback failed: $e';
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  Future<void> _handleTrackCompleted() async {
    if (_repeat == AudioRepeatMode.one) {
      await _player.seek(Duration.zero);
      await _player.resume();
      return;
    }
    if (hasNext) {
      await next();
    } else {
      _state = PlayerState.completed;
      _position = _duration;
      unawaited(_syncMediaSession());
      notifyListeners();
    }
  }

  Future<void> _syncMediaSession() async {
    final item = currentItem;
    if (item == null) return;
    await MediaSessionService.instance.update(
      owner: _mediaSessionOwner,
      title: item.name,
      position: _position,
      duration: _duration,
      playing: isPlaying,
      onPlay: () async {
        if (!isPlaying) await togglePlayPause();
      },
      onPause: () async {
        if (isPlaying) await togglePlayPause();
      },
      onNext: hasNext ? next : null,
      onPrevious: hasPrevious ? previous : null,
      onSeek: seekTo,
    );
  }

  Future<void> togglePlayPause() async {
    if (_queue.isEmpty) return;
    if (_state == PlayerState.playing) {
      await _player.pause();
    } else {
      if (_state == PlayerState.completed ||
          (_duration > Duration.zero && _position >= _duration)) {
        await _player.seek(Duration.zero);
      }
      await _player.resume();
    }
  }

  Future<void> seekTo(Duration target) async {
    final maxMs = _duration > Duration.zero
        ? _duration.inMilliseconds
        : 1 << 30;
    final clamped = Duration(
      milliseconds: target.inMilliseconds.clamp(0, maxMs),
    );
    await _player.seek(clamped);
    _position = clamped;
    notifyListeners();
  }

  Future<void> seekBy(Duration delta) => seekTo(_position + delta);

  Future<void> next() async {
    if (_queue.isEmpty) return;
    if (_shuffle && _queue.length > 1) {
      var candidate = _currentIndex;
      while (candidate == _currentIndex) {
        candidate = _random.nextInt(_queue.length);
      }
      _currentIndex = candidate;
    } else if (_currentIndex + 1 < _queue.length) {
      _currentIndex++;
    } else if (_repeat == AudioRepeatMode.all) {
      _currentIndex = 0;
    } else {
      return;
    }
    await _loadCurrent();
  }

  Future<void> previous() async {
    if (_queue.isEmpty) return;
    if (_position.inSeconds > 3) {
      await seekTo(Duration.zero);
      return;
    }
    if (_currentIndex > 0) {
      _currentIndex--;
    } else if (_repeat == AudioRepeatMode.all) {
      _currentIndex = _queue.length - 1;
    } else {
      await seekTo(Duration.zero);
      return;
    }
    await _loadCurrent();
  }

  Future<void> skipToIndex(int index) async {
    if (index < 0 || index >= _queue.length) return;
    _currentIndex = index;
    await _loadCurrent();
  }

  void toggleShuffle() {
    _shuffle = !_shuffle;
    notifyListeners();
  }

  void cycleRepeatMode() {
    _repeat = switch (_repeat) {
      AudioRepeatMode.off => AudioRepeatMode.all,
      AudioRepeatMode.all => AudioRepeatMode.one,
      AudioRepeatMode.one => AudioRepeatMode.off,
    };
    notifyListeners();
  }

  Future<void> toggleMute() async {
    _muted = !_muted;
    await _player.setVolume(_muted ? 0.0 : 1.0);
    notifyListeners();
  }

  Future<void> cycleSpeed() async {
    const speeds = [1.0, 1.25, 1.5, 2.0];
    final idx = speeds.indexOf(_rate);
    _rate = speeds[(idx + 1) % speeds.length];
    await _player.setPlaybackRate(_rate);
    notifyListeners();
  }

  Future<void> stopAndClear() async {
    await _player.stop();
    await MediaSessionService.instance.clear(_mediaSessionOwner);
    _queue = const [];
    _currentIndex = -1;
    _position = Duration.zero;
    _duration = Duration.zero;
    _error = null;
    notifyListeners();
  }

  @override
  void dispose() {
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    unawaited(_player.dispose());
    unawaited(MediaSessionService.instance.clear(_mediaSessionOwner));
    super.dispose();
  }
}
