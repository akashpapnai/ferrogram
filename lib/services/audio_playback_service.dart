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
  static final List<Future<void> Function()> _pauseListeners = [];

  /// Registers a callback invoked whenever another audio player starts playing.
  /// Returns an unregister callback to call from `dispose()`.
  static VoidCallback registerPauseListener(
    Future<void> Function() pauseCallback,
  ) {
    _pauseListeners.add(pauseCallback);
    return () => _pauseListeners.remove(pauseCallback);
  }

  /// Pauses every registered audio player except [exclude].
  static Future<void> pauseAllExcept(Future<void> Function()? exclude) async {
    final snapshot = List<Future<void> Function()>.from(_pauseListeners);
    for (final pause in snapshot) {
      if (pause == exclude) continue;
      try {
        await pause();
      } catch (_) {}
    }
  }

  AudioPlaybackService() {
    _unregisterPauseListener = registerPauseListener(_pauseCallback);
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
  late final Future<void> Function() _pauseCallback = pauseIfPlaying;
  late final VoidCallback _unregisterPauseListener;
  int _loadGeneration = 0;

  List<DriveItem> _queue = const [];
  int _currentIndex = -1;
  Future<({Uri? streamUri, File? file})> Function(DriveItem item)? _resolver;
  void Function(String itemId)? _onAbortStream;
  String? _activeStreamItemId;

  PlayerState _state = PlayerState.stopped;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _loading = false;
  bool _muted = false;
  double _volume = 1.0;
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
  double get volume => _volume;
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
    void Function(String itemId)? onAbortStream,
  }) async {
    final nextIndex = startIndex.clamp(0, playlist.length - 1);
    final wasSameLoadedTrack =
        currentItem?.id == playlist[nextIndex].id &&
        !_loading &&
        _duration > Duration.zero &&
        initialPosition == Duration.zero &&
        initialStreamUri == null &&
        initialFile == null &&
        _state != PlayerState.stopped;
    _queue = List<DriveItem>.from(playlist);
    _currentIndex = nextIndex;
    _resolver = resolver;
    _onAbortStream = onAbortStream;
    if (wasSameLoadedTrack) {
      await _player.seek(Duration.zero);
      _position = Duration.zero;
      if (_state != PlayerState.playing) {
        await _player.resume();
      }
      unawaited(_syncMediaSession());
      notifyListeners();
      return;
    }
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

    final gen = ++_loadGeneration;
    _loading = true;
    _error = null;
    _position = Duration.zero;
    _duration = Duration.zero;
    notifyListeners();

    try {
      await pauseAllExcept(_pauseCallback);
      final prevStreamId = _activeStreamItemId;
      _activeStreamItemId = null;
      if (prevStreamId != null) {
        _onAbortStream?.call(prevStreamId);
      }
      if (_state == PlayerState.playing) {
        try {
          await _player.pause();
        } catch (_) {}
      }
      if (gen != _loadGeneration) return;

      var uri = streamUri;
      var localFile = file;
      var sourceStarted = false;
      if (uri == null && localFile == null && _resolver != null) {
        final resolved = await _resolver!(item);
        if (gen != _loadGeneration) return;
        uri = resolved.streamUri;
        localFile = resolved.file;
      }

      if (uri != null) {
        _activeStreamItemId = item.id;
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
      if (gen != _loadGeneration) return;
      if (_muted) {
        try {
          await _player.setVolume(0.0);
        } catch (_) {}
      }
      if (_rate != 1.0) {
        try {
          await _player.setPlaybackRate(_rate);
        } catch (_) {}
      }
      if (sourceStarted && initialPosition > Duration.zero) {
        _position = initialPosition;
      }
    } catch (e) {
      if (gen == _loadGeneration) {
        _error = 'Audio playback failed: $e';
      }
    } finally {
      if (gen == _loadGeneration) {
        _loading = false;
        notifyListeners();
      }
    }
  }

  /// Pauses playback if this player is currently playing (used when another
  /// audio/video player takes over audio focus).
  Future<void> pauseIfPlaying() async {
    if (_loading) {
      _loadGeneration++;
      _loading = false;
      notifyListeners();
    }
    if (_state == PlayerState.playing) {
      await _player.pause();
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
      await pauseAllExcept(_pauseCallback);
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
    await _player.setVolume(_muted ? 0.0 : _volume);
    notifyListeners();
  }

  Future<void> setVolume(double next) async {
    _volume = next.clamp(0.0, 1.0);
    _muted = _volume <= 0.001;
    await _player.setVolume(_volume);
    notifyListeners();
  }

  Future<void> adjustVolume(double delta) => setVolume(_volume + delta);

  Future<void> stepSpeed(int delta) async {
    const speeds = [0.75, 1.0, 1.25, 1.5, 2.0];
    var bestIdx = 0;
    var bestDiff = double.infinity;
    for (var i = 0; i < speeds.length; i++) {
      final diff = (speeds[i] - _rate).abs();
      if (diff < bestDiff) {
        bestDiff = diff;
        bestIdx = i;
      }
    }
    final nextIdx = (bestIdx + delta).clamp(0, speeds.length - 1);
    _rate = speeds[nextIdx];
    await _player.setPlaybackRate(_rate);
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
    _loadGeneration++;
    _loading = false;
    final prevStreamId = _activeStreamItemId;
    _activeStreamItemId = null;
    if (prevStreamId != null) {
      _onAbortStream?.call(prevStreamId);
    }
    try {
      await _player.stop();
    } catch (_) {}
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
    _loadGeneration++;
    _unregisterPauseListener();
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    unawaited(_player.dispose());
    unawaited(MediaSessionService.instance.clear(_mediaSessionOwner));
    super.dispose();
  }
}
