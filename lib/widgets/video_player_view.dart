import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

import '../models/drive_item.dart';
import '../services/desktop_video_controller.dart';
import '../services/format_utils.dart';
import '../services/playback_position_service.dart';
import '../services/subtitle_parser.dart';

enum VideoFitMode {
  fit('Fit'),
  fill('Fill'),
  ratio16x9('16:9'),
  ratio4x3('4:3'),
  stretch('Stretch');

  const VideoFitMode(this.label);
  final String label;
}

/// Platform-agnostic adapter so `VideoPlayerView` drives both mobile
/// (`VideoPlayerController`) and Linux GStreamer (`DesktopVideoController`)
/// with one shared, feature-rich UI.
abstract class FerroVideoBackend {
  Listenable get listenable;
  Duration get position;
  Duration get duration;
  Duration get buffered;
  double get aspectRatio;
  int get width;
  int get height;
  bool get isPlaying;
  bool get isBuffering;
  bool get isCompleted;
  double get volume;
  double get playbackRate;

  Widget buildVideoSurface();
  Future<void> play();
  Future<void> pause();
  Future<void> seekTo(Duration position);
  Future<void> setVolume(double volume);
  Future<void> setPlaybackRate(double rate);
}

class MobileVideoBackend extends FerroVideoBackend {
  MobileVideoBackend(this.controller);
  final VideoPlayerController controller;

  @override
  Listenable get listenable => controller;

  @override
  Duration get position => controller.value.position;

  @override
  Duration get duration => controller.value.duration;

  @override
  Duration get buffered {
    final ranges = controller.value.buffered;
    if (ranges.isEmpty) return Duration.zero;
    return ranges.last.end;
  }

  @override
  double get aspectRatio {
    final r = controller.value.aspectRatio;
    return (r.isFinite && r > 0) ? r : 16 / 9;
  }

  @override
  int get width => controller.value.size.width.round();

  @override
  int get height => controller.value.size.height.round();

  @override
  bool get isPlaying => controller.value.isPlaying;

  @override
  bool get isBuffering => controller.value.isBuffering;

  @override
  bool get isCompleted =>
      duration > Duration.zero && position >= duration && !isPlaying;

  @override
  double get volume => controller.value.volume;

  @override
  double get playbackRate => controller.value.playbackSpeed;

  @override
  Widget buildVideoSurface() => VideoPlayer(controller);

  @override
  Future<void> play() => controller.play();

  @override
  Future<void> pause() => controller.pause();

  @override
  Future<void> seekTo(Duration position) => controller.seekTo(position);

  @override
  Future<void> setVolume(double volume) => controller.setVolume(volume);

  @override
  Future<void> setPlaybackRate(double rate) =>
      controller.setPlaybackSpeed(rate);
}

class DesktopVideoBackend extends FerroVideoBackend {
  DesktopVideoBackend(this.controller);
  final DesktopVideoController controller;

  @override
  Listenable get listenable => controller;

  @override
  Duration get position => controller.position;

  @override
  Duration get duration => controller.duration;

  @override
  Duration get buffered => controller.buffered;

  @override
  double get aspectRatio => controller.aspectRatio;

  @override
  int get width => controller.videoWidth;

  @override
  int get height => controller.videoHeight;

  @override
  bool get isPlaying => controller.isPlaying;

  @override
  bool get isBuffering => controller.isBuffering;

  @override
  bool get isCompleted => controller.isCompleted;

  @override
  double get volume => controller.volume;

  @override
  double get playbackRate => controller.playbackRate;

  @override
  Widget buildVideoSurface() => Texture(textureId: controller.textureId);

  @override
  Future<void> play() => controller.play();

  @override
  Future<void> pause() => controller.pause();

  @override
  Future<void> seekTo(Duration position) => controller.seekTo(position);

  @override
  Future<void> setVolume(double volume) => controller.setVolume(volume);

  @override
  Future<void> setPlaybackRate(double rate) => controller.setPlaybackRate(rate);
}

class VideoPlayerView extends StatefulWidget {
  const VideoPlayerView({
    super.key,
    required this.item,
    required this.backend,
    required this.isStreaming,
    required this.isFullscreen,
    required this.onToggleFullscreen,
    this.onControlsVisibilityChanged,
    this.onOpenExternal,
    this.positionService,
    this.onPlaybackPositionChanged,
    this.subtitles = const [],
    this.onLoadSubtitle,
    this.onNextVideo,
    this.onTogglePip,
  });

  final DriveItem item;
  final FerroVideoBackend backend;
  final bool isStreaming;
  final bool isFullscreen;
  final VoidCallback onToggleFullscreen;
  final ValueChanged<bool>? onControlsVisibilityChanged;
  final VoidCallback? onOpenExternal;
  final PlaybackPositionService? positionService;
  final Future<void> Function(
    String itemId,
    Duration position,
    Duration duration,
    bool syncNow,
  )? onPlaybackPositionChanged;
  final List<SubtitleCue> subtitles;
  final VoidCallback? onLoadSubtitle;
  final VoidCallback? onNextVideo;
  final VoidCallback? onTogglePip;

  static const List<double> speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];

  @override
  State<VideoPlayerView> createState() => _VideoPlayerViewState();
}

class _VideoPlayerViewState extends State<VideoPlayerView> {
  final FocusNode _focusNode = FocusNode();
  final GlobalKey _volumeButtonKey = GlobalKey();
  late final PlaybackPositionService _positions =
      widget.positionService ?? PlaybackPositionService();

  OverlayEntry? _volumeOverlayEntry;
  Timer? _hideTimer;
  Timer? _saveTimer;
  Timer? _toastTimer;
  Timer? _seekIndicatorTimer;
  Timer? _resumeHideTimer;
  Timer? _volumeHideTimer;

  bool _controlsVisible = true;
  bool _hoveringControls = false;
  bool _volumeSliderVisible = false;
  bool _draggingScrubber = false;
  double _scrubFraction = 0.0;
  bool _loop = false;
  bool _showInfo = false;
  bool _captionsEnabled = true;
  VideoFitMode _fitMode = VideoFitMode.fit;
  double _lastNonZeroVolume = 1.0;

  Duration? _resumedFrom;
  bool _resumeChecked = false;
  bool _handlingLoop = false;

  String? _toastText;
  int? _seekFeedbackSeconds; // negative = backward, positive = forward

  FerroVideoBackend get _b => widget.backend;

  @override
  void initState() {
    super.initState();
    _b.listenable.addListener(_onBackendChanged);
    _scheduleHide();
    _saveTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _persistPosition(),
    );
    _maybeRestorePosition();
  }

  Future<void> _maybeRestorePosition() async {
    if (_resumeChecked) return;
    final syncedPosition = widget.item.playbackPositionMs;
    final saved = widget.item.lastWatchedAtMs > 0
        ? (syncedPosition > 0
              ? Duration(milliseconds: syncedPosition)
              : null)
        : await _positions.getPosition(widget.item.id);
    if (!mounted || saved == null) {
      _resumeChecked = true;
      return;
    }
    // Wait briefly if duration isn't reported yet.
    for (var i = 0; i < 12 && _b.duration == Duration.zero && mounted; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    if (!mounted) return;
    _resumeChecked = true;
    final dur = _b.duration;
    if (dur > Duration.zero &&
        saved < dur - PlaybackPositionService.endClearThreshold) {
      await _b.seekTo(saved);
      if (mounted) {
        setState(() => _resumedFrom = saved);
        _resumeHideTimer?.cancel();
        _resumeHideTimer = Timer(const Duration(seconds: 6), () {
          if (mounted && _resumedFrom == saved) {
            setState(() => _resumedFrom = null);
          }
        });
      }
    }
  }

  Future<void> _persistPosition({bool syncNow = false}) async {
    final position = _b.position;
    final duration = _b.duration;
    await _positions.savePosition(
      itemId: widget.item.id,
      position: position,
      duration: duration,
    );
    await widget.onPlaybackPositionChanged?.call(
      widget.item.id,
      position,
      duration,
      syncNow,
    );
  }

  void _onBackendChanged() {
    if (!mounted) return;
    _volumeOverlayEntry?.markNeedsBuild();
    if (_loop && _b.isCompleted && !_handlingLoop) {
      _handlingLoop = true;
      unawaited(() async {
        try {
          await _b.seekTo(Duration.zero);
          await _b.play();
        } finally {
          _handlingLoop = false;
        }
      }());
    }
    if (!_b.isPlaying && !_controlsVisible) {
      _setControlsVisible(true);
    }
    setState(() {});
  }

  void _setControlsVisible(bool visible) {
    if (_controlsVisible == visible) return;
    setState(() => _controlsVisible = visible);
    widget.onControlsVisibilityChanged?.call(visible);
  }

  void _revealControls() {
    _setControlsVisible(true);
    _scheduleHide();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    if (!_b.isPlaying ||
        _hoveringControls ||
        _volumeSliderVisible ||
        _draggingScrubber ||
        _showInfo) {
      return;
    }
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted &&
          _b.isPlaying &&
          !_hoveringControls &&
          !_volumeSliderVisible &&
          !_draggingScrubber) {
        _setControlsVisible(false);
      }
    });
  }

  void _showToast(String text) {
    _toastTimer?.cancel();
    setState(() => _toastText = text);
    _toastTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _toastText = null);
    });
  }

  void _showSeekFeedback(int deltaSeconds) {
    _seekIndicatorTimer?.cancel();
    setState(() => _seekFeedbackSeconds = deltaSeconds);
    _seekIndicatorTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(() => _seekFeedbackSeconds = null);
    });
  }

  Future<void> _togglePlayPause() async {
    _revealControls();
    if (_b.isPlaying) {
      await _b.pause();
      unawaited(_persistPosition(syncNow: true));
    } else {
      if (_b.isCompleted ||
          (_b.duration > Duration.zero && _b.position >= _b.duration)) {
        await _b.seekTo(Duration.zero);
      }
      await _b.play();
      _scheduleHide();
    }
  }

  Future<void> _seekBy(int deltaSeconds) async {
    final dur = _b.duration;
    final targetMs = max(
      0,
      min(
        dur > Duration.zero ? dur.inMilliseconds : 1 << 30,
        _b.position.inMilliseconds + deltaSeconds * 1000,
      ),
    );
    await _b.seekTo(Duration(milliseconds: targetMs));
    _showSeekFeedback(deltaSeconds);
    _revealControls();
  }

  Future<void> _adjustVolume(double delta) async {
    final next = (_b.volume + delta).clamp(0.0, 1.0);
    if (next > 0) _lastNonZeroVolume = next;
    await _b.setVolume(next);
    _showToast('Volume ${(next * 100).round()}%');
    _revealControls();
  }

  Future<void> _toggleMute() async {
    if (_b.volume > 0) {
      _lastNonZeroVolume = _b.volume;
      await _b.setVolume(0);
      _showToast('Muted');
    } else {
      final restored = _lastNonZeroVolume > 0 ? _lastNonZeroVolume : 1.0;
      await _b.setVolume(restored);
      _showToast('Volume ${(restored * 100).round()}%');
    }
    _revealControls();
  }

  void _showVolumeSlider() {
    _volumeHideTimer?.cancel();
    if (_volumeSliderVisible) return;
    final buttonContext = _volumeButtonKey.currentContext;
    final buttonObject = buttonContext?.findRenderObject();
    final overlay = Overlay.of(context);
    final overlayObject = overlay.context.findRenderObject();
    if (buttonObject is! RenderBox ||
        overlayObject is! RenderBox ||
        !buttonObject.hasSize ||
        !overlayObject.hasSize) {
      return;
    }

    final buttonTopLeft = buttonObject.localToGlobal(
      Offset.zero,
      ancestor: overlayObject,
    );
    final overlaySize = overlayObject.size;
    final left = (buttonTopLeft.dx + buttonObject.size.width / 2 - 26)
        .clamp(8.0, overlaySize.width - 60)
        .toDouble();
    final top = (buttonTopLeft.dy - 198)
        .clamp(8.0, overlaySize.height - 198)
        .toDouble();
    _volumeSliderVisible = true;
    _volumeOverlayEntry = OverlayEntry(
      builder: (context) => Positioned(
        left: left,
        top: top,
        child: MouseRegion(
          onEnter: (_) => _volumeHideTimer?.cancel(),
          onExit: (_) => _hideVolumeSliderSoon(),
          child: Material(
            color: const Color(0xF01D232C),
            elevation: 10,
            borderRadius: BorderRadius.circular(18),
            child: Container(
              width: 52,
              height: 190,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: Colors.white24),
              ),
              child: Column(
                children: [
                  SizedBox(
                    height: 34,
                    child: IconButton(
                      tooltip: 'Close volume',
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      iconSize: 16,
                      onPressed: _hideVolumeSlider,
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ),
                  Expanded(
                    child: RotatedBox(
                      quarterTurns: 3,
                      child: SizedBox(
                        width: 144,
                        height: 40,
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 3,
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 5.5,
                            ),
                            activeTrackColor: Colors.white,
                            inactiveTrackColor: Colors.white24,
                            thumbColor: Colors.white,
                          ),
                          child: Slider(
                            key: const ValueKey('video-volume-hover-slider'),
                            value: _b.volume.clamp(0.0, 1.0).toDouble(),
                            semanticFormatterCallback: (value) =>
                                'Volume ${(value * 100).round()}%',
                            onChanged: (value) {
                              if (value > 0) _lastNonZeroVolume = value;
                              unawaited(_b.setVolume(value));
                            },
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    overlay.insert(_volumeOverlayEntry!);
    _hideTimer?.cancel();
  }

  void _hideVolumeSliderSoon() {
    _volumeHideTimer?.cancel();
    _volumeHideTimer = Timer(const Duration(milliseconds: 180), () {
      if (!mounted || !_volumeSliderVisible) return;
      _volumeSliderVisible = false;
      _volumeOverlayEntry
        ?..remove()
        ..dispose();
      _volumeOverlayEntry = null;
      _scheduleHide();
    });
  }

  void _hideVolumeSlider() {
    _volumeHideTimer?.cancel();
    if (!_volumeSliderVisible) return;
    _volumeSliderVisible = false;
    _volumeOverlayEntry
      ?..remove()
      ..dispose();
    _volumeOverlayEntry = null;
    _scheduleHide();
  }

  Widget _buildVolumeControl({required bool isMuted, required bool isWide}) {
    return MouseRegion(
      onEnter: isWide ? (_) => _showVolumeSlider() : null,
      onExit: isWide ? (_) => _hideVolumeSliderSoon() : null,
      child: IconButton(
        key: _volumeButtonKey,
        tooltip: isMuted ? 'Unmute (M)' : 'Mute (M)',
        visualDensity: VisualDensity.compact,
        color: Colors.white,
        icon: Icon(
          isMuted
              ? Icons.volume_off_rounded
              : (_b.volume < 0.5
                    ? Icons.volume_down_rounded
                    : Icons.volume_up_rounded),
          size: 20,
        ),
        onPressed: _toggleMute,
        onLongPress: isWide ? _showVolumeSlider : null,
      ),
    );
  }

  Future<void> _setSpeed(double rate) async {
    await _b.setPlaybackRate(rate);
    _showToast('${_formatSpeed(rate)} speed');
    _revealControls();
  }

  Future<void> _stepSpeed(int delta) async {
    final cur = _b.playbackRate;
    var bestIdx = 2; // 1.0x
    var bestDiff = double.infinity;
    for (var i = 0; i < VideoPlayerView.speeds.length; i++) {
      final diff = (VideoPlayerView.speeds[i] - cur).abs();
      if (diff < bestDiff) {
        bestDiff = diff;
        bestIdx = i;
      }
    }
    final nextIdx = (bestIdx + delta).clamp(
      0,
      VideoPlayerView.speeds.length - 1,
    );
    await _setSpeed(VideoPlayerView.speeds[nextIdx]);
  }

  void _cycleFitMode() {
    final modes = VideoFitMode.values;
    final next = modes[(modes.indexOf(_fitMode) + 1) % modes.length];
    setState(() => _fitMode = next);
    _showToast('Aspect: ${next.label}');
    _revealControls();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final k = event.logicalKey;
    if (k == LogicalKeyboardKey.space || k == LogicalKeyboardKey.keyK) {
      _togglePlayPause();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.keyJ) {
      _seekBy(-10);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowRight || k == LogicalKeyboardKey.keyL) {
      _seekBy(10);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowUp) {
      _adjustVolume(0.1);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowDown) {
      _adjustVolume(-0.1);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyM) {
      _toggleMute();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyF) {
      widget.onToggleFullscreen();
      _revealControls();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.bracketLeft) {
      _stepSpeed(-1);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.bracketRight) {
      _stepSpeed(1);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyR) {
      _cycleFitMode();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyC && widget.subtitles.isNotEmpty) {
      setState(() => _captionsEnabled = !_captionsEnabled);
      _showToast(_captionsEnabled ? 'Captions: On' : 'Captions: Off');
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyN && widget.onNextVideo != null) {
      widget.onNextVideo!();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  String _formatSpeed(double r) {
    if (r == r.roundToDouble()) return '${r.toStringAsFixed(0)}×';
    final s = r.toStringAsFixed(2);
    return '${s.endsWith('0') ? s.substring(0, s.length - 1) : s}×';
  }

  void _selectMoreAction(String action) {
    if (action == 'loop') {
      setState(() => _loop = !_loop);
      _showToast(_loop ? 'Loop on' : 'Loop off');
    } else if (action == 'fit') {
      _cycleFitMode();
    } else if (action == 'captions') {
      if (widget.subtitles.isNotEmpty) {
        setState(() => _captionsEnabled = !_captionsEnabled);
        _showToast(_captionsEnabled ? 'Captions: On' : 'Captions: Off');
      } else {
        widget.onLoadSubtitle?.call();
      }
    } else if (action == 'next') {
      widget.onNextVideo?.call();
    } else if (action == 'pip') {
      widget.onTogglePip?.call();
    } else if (action == 'info') {
      setState(() => _showInfo = !_showInfo);
      _scheduleHide();
    } else if (action == 'external') {
      widget.onOpenExternal?.call();
    }
    _scheduleHide();
  }

  Widget _buildCompactOptionsMenu() {
    return PopupMenuButton<String>(
      tooltip: 'More playback options',
      onSelected: _selectMoreAction,
      itemBuilder: (_) => [
        PopupMenuItem(
          value: 'loop',
          child: Text(_loop ? 'Turn loop off' : 'Loop video'),
        ),
        PopupMenuItem(
          value: 'fit',
          child: Text('Aspect ratio: ${_fitMode.label}'),
        ),
        if (widget.subtitles.isNotEmpty || widget.onLoadSubtitle != null)
          PopupMenuItem(
            value: 'captions',
            child: Text(
              widget.subtitles.isEmpty
                  ? 'Load subtitles'
                  : (_captionsEnabled ? 'Hide captions' : 'Show captions'),
            ),
          ),
        if (widget.onNextVideo != null)
          const PopupMenuItem(value: 'next', child: Text('Next video')),
        if (widget.onTogglePip != null)
          const PopupMenuItem(value: 'pip', child: Text('Picture-in-Picture')),
        PopupMenuItem(
          value: 'info',
          child: Text(_showInfo ? 'Hide video info' : 'Video info'),
        ),
        if (widget.onOpenExternal != null)
          const PopupMenuItem(
            value: 'external',
            child: Text('Open in system player'),
          ),
      ],
      child: const Padding(
        padding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: Icon(Icons.more_vert_rounded),
      ),
    );
  }

  String _formatDuration(Duration d) {
    final total = d.inSeconds < 0 ? 0 : d.inSeconds;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    final mm = m.toString().padLeft(h > 0 ? 2 : 1, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  Widget _buildFittedVideo() {
    final surface = _b.buildVideoSurface();
    final naturalRatio = _b.aspectRatio;
    return switch (_fitMode) {
      VideoFitMode.fit => Center(
        child: AspectRatio(aspectRatio: naturalRatio, child: surface),
      ),
      VideoFitMode.ratio16x9 => Center(
        child: AspectRatio(aspectRatio: 16 / 9, child: surface),
      ),
      VideoFitMode.ratio4x3 => Center(
        child: AspectRatio(aspectRatio: 4 / 3, child: surface),
      ),
      VideoFitMode.stretch => Positioned.fill(child: surface),
      VideoFitMode.fill => Positioned.fill(
        child: FittedBox(
          fit: BoxFit.cover,
          clipBehavior: Clip.hardEdge,
          child: SizedBox(
            width: naturalRatio * 1000,
            height: 1000,
            child: surface,
          ),
        ),
      ),
    };
  }

  @override
  void dispose() {
    unawaited(_persistPosition(syncNow: true));
    _hideTimer?.cancel();
    _saveTimer?.cancel();
    _toastTimer?.cancel();
    _seekIndicatorTimer?.cancel();
    _resumeHideTimer?.cancel();
    _volumeHideTimer?.cancel();
    _volumeOverlayEntry
      ?..remove()
      ..dispose();
    _volumeOverlayEntry = null;
    _b.listenable.removeListener(_onBackendChanged);
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final duration = _b.duration;
    final position = _b.position;
    final buffered = _b.buffered;
    final hasDuration = duration > Duration.zero;
    final progress = hasDuration
        ? (_draggingScrubber
              ? _scrubFraction
              : (position.inMilliseconds / duration.inMilliseconds).clamp(
                  0.0,
                  1.0,
                ))
        : 0.0;
    final bufferedFraction = hasDuration
        ? (buffered.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    final displayPos = _draggingScrubber && hasDuration
        ? Duration(
            milliseconds: (duration.inMilliseconds * _scrubFraction).round(),
          )
        : position;
    final isWide = MediaQuery.of(context).size.width >= 960;
    final isMuted = _b.volume <= 0.001;

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: MouseRegion(
        onHover: (_) => _revealControls(),
        child: Stack(
          fit: StackFit.expand,
          alignment: Alignment.center,
          children: [
            _buildFittedVideo(),

            // Gesture zones: tap toggles controls, double-tap left/right seeks ±10s.
            Positioned.fill(
              child: Row(
                children: [
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () {
                        _focusNode.requestFocus();
                        if (_controlsVisible) {
                          _hideTimer?.cancel();
                          _setControlsVisible(false);
                        } else {
                          _revealControls();
                        }
                      },
                      onDoubleTap: () => _seekBy(-10),
                    ),
                  ),
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () {
                        _focusNode.requestFocus();
                        if (_controlsVisible) {
                          _hideTimer?.cancel();
                          _setControlsVisible(false);
                        } else {
                          _revealControls();
                        }
                      },
                      onDoubleTap: () => _seekBy(10),
                    ),
                  ),
                ],
              ),
            ),

            if (_b.isBuffering)
              const IgnorePointer(
                child: Center(child: CircularProgressIndicator(strokeWidth: 3)),
              ),

            // Timed subtitle/caption overlay (.srt / .vtt).
            if (_captionsEnabled && widget.subtitles.isNotEmpty)
              Builder(
                builder: (context) {
                  final activeCue = SubtitleParser.cueAt(
                    widget.subtitles,
                    _b.position,
                  );
                  if (activeCue == null || activeCue.isEmpty) {
                    return const SizedBox.shrink();
                  }
                  return Positioned(
                    left: 24,
                    right: 24,
                    bottom: _controlsVisible ? 112 : 34,
                    child: IgnorePointer(
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            activeCue,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              height: 1.35,
                              fontWeight: FontWeight.w600,
                              shadows: [
                                Shadow(color: Colors.black, blurRadius: 4),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),

            // Auto-play next video button when playback finishes.
            if (_b.isCompleted && widget.onNextVideo != null && !_loop)
              Positioned(
                right: 24,
                bottom: _controlsVisible ? 118 : 36,
                child: FilledButton.icon(
                  onPressed: widget.onNextVideo,
                  icon: const Icon(Icons.skip_next_rounded),
                  label: const Text('Play next video'),
                ),
              ),

            // Animated seek feedback badge (double-tap / arrow keys).
            if (_seekFeedbackSeconds != null)
              IgnorePointer(
                child: Align(
                  alignment: _seekFeedbackSeconds! < 0
                      ? const Alignment(-0.55, 0)
                      : const Alignment(0.55, 0),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.72),
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _seekFeedbackSeconds! < 0
                              ? Icons.replay_10_rounded
                              : Icons.forward_10_rounded,
                          color: Colors.white,
                          size: 28,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          _seekFeedbackSeconds! < 0 ? '-10s' : '+10s',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

            // Transient toast (speed, aspect ratio, volume).
            if (_toastText != null)
              Positioned(
                top: widget.isFullscreen ? 28 : 88,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.75),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.14),
                        ),
                      ),
                      child: Text(
                        _toastText!,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
              ),

            // Resume playback pill.
            if (_resumedFrom != null)
              Positioned(
                top: widget.isFullscreen ? 28 : 88,
                left: 16,
                child: Material(
                  color: Colors.black.withValues(alpha: 0.78),
                  borderRadius: BorderRadius.circular(20),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.history_rounded,
                          color: Colors.amberAccent,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'Resumed from ${_formatDuration(_resumedFrom!)}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(width: 4),
                        TextButton(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            foregroundColor: Colors.amberAccent,
                          ),
                          onPressed: () async {
                            setState(() => _resumedFrom = null);
                            await _positions.clearPosition(widget.item.id);
                            await _b.seekTo(Duration.zero);
                          },
                          child: const Text('Start over'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

            // Video info popover card.
            if (_showInfo)
              Positioned(
                top: widget.isFullscreen ? 24 : 84,
                right: 16,
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 310),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xE6141923),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.14),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          const Text(
                            'Video Info',
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                              fontSize: 13.5,
                            ),
                          ),
                          const Spacer(),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            iconSize: 16,
                            color: Colors.white70,
                            icon: const Icon(Icons.close_rounded),
                            onPressed: () {
                              setState(() => _showInfo = false);
                              _scheduleHide();
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      if (_b.width > 0 && _b.height > 0)
                        _infoRow('Resolution', '${_b.width} × ${_b.height}'),
                      _infoRow(
                        'File size',
                        FormatUtils.formatBytes(widget.item.size),
                      ),
                      _infoRow(
                        'Mode',
                        widget.isStreaming
                            ? 'HTTP Range stream'
                            : 'Local cache',
                      ),
                      _infoRow(
                        'Encryption',
                        widget.item.encrypted ? 'AES-256-GCM' : 'None',
                      ),
                      _infoRow('Speed', _formatSpeed(_b.playbackRate)),
                      _infoRow('Fit mode', _fitMode.label),
                      const Divider(color: Colors.white12, height: 16),
                      Text(
                        'Shortcuts: Space play · ←/→ ±10s · ↑/↓ vol · M mute · F full · [/] speed · R fit',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.55),
                          fontSize: 11,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            // Center transport cluster.
            if (_controlsVisible)
              Center(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _roundTransportBtn(
                      icon: Icons.replay_10_rounded,
                      size: 28,
                      tooltip: 'Back 10s (J / ←)',
                      onPressed: () => _seekBy(-10),
                    ),
                    const SizedBox(width: 20),
                    Material(
                      color: Colors.black.withValues(alpha: 0.58),
                      shape: const CircleBorder(
                        side: BorderSide(color: Colors.white24),
                      ),
                      child: IconButton(
                        tooltip: _b.isPlaying
                            ? 'Pause (Space)'
                            : 'Play (Space)',
                        iconSize: 48,
                        padding: const EdgeInsets.all(10),
                        color: Colors.white,
                        icon: Icon(
                          _b.isPlaying
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                        ),
                        onPressed: _togglePlayPause,
                      ),
                    ),
                    const SizedBox(width: 20),
                    _roundTransportBtn(
                      icon: Icons.forward_10_rounded,
                      size: 28,
                      tooltip: 'Forward 10s (L / →)',
                      onPressed: () => _seekBy(10),
                    ),
                  ],
                ),
              ),

            // Bottom control bar.
            Positioned(
              left: 14,
              right: 14,
              bottom: 18,
              child: SafeArea(
                child: AnimatedOpacity(
                  opacity: _controlsVisible ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 180),
                  child: IgnorePointer(
                    ignoring: !_controlsVisible,
                    child: MouseRegion(
                      onEnter: (_) {
                        _hoveringControls = true;
                        _hideTimer?.cancel();
                      },
                      onExit: (_) {
                        _hoveringControls = false;
                        _scheduleHide();
                      },
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(14, 10, 10, 6),
                        decoration: BoxDecoration(
                          color: const Color(0xCC0D1117),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.1),
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // Scrubber with buffered bar + drag time tooltip.
                            Stack(
                              alignment: Alignment.centerLeft,
                              children: [
                                Positioned.fill(
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                    ),
                                    child: Center(
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(4),
                                        child: SizedBox(
                                          height: 4,
                                          child: LinearProgressIndicator(
                                            value: bufferedFraction,
                                            backgroundColor: Colors.white
                                                .withValues(alpha: 0.14),
                                            valueColor:
                                                AlwaysStoppedAnimation<Color>(
                                                  Colors.white.withValues(
                                                    alpha: 0.34,
                                                  ),
                                                ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                SliderTheme(
                                  data: SliderTheme.of(context).copyWith(
                                    trackHeight: 4,
                                    activeTrackColor: accent,
                                    inactiveTrackColor: Colors.transparent,
                                    thumbColor: accent,
                                    thumbShape: const RoundSliderThumbShape(
                                      enabledThumbRadius: 7,
                                    ),
                                    overlayShape: const RoundSliderOverlayShape(
                                      overlayRadius: 14,
                                    ),
                                    showValueIndicator:
                                        ShowValueIndicator.onDrag,
                                    valueIndicatorColor: accent,
                                    valueIndicatorTextStyle: const TextStyle(
                                      color: Colors.black,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 12,
                                    ),
                                  ),
                                  child: Slider(
                                    value: progress,
                                    label: _formatDuration(displayPos),
                                    onChangeStart: hasDuration
                                        ? (v) {
                                            _hideTimer?.cancel();
                                            setState(() {
                                              _draggingScrubber = true;
                                              _scrubFraction = v;
                                            });
                                          }
                                        : null,
                                    onChanged: hasDuration
                                        ? (v) =>
                                              setState(() => _scrubFraction = v)
                                        : null,
                                    onChangeEnd: hasDuration
                                        ? (v) async {
                                            final target = Duration(
                                              milliseconds:
                                                  (duration.inMilliseconds * v)
                                                      .round(),
                                            );
                                            setState(
                                              () => _draggingScrubber = false,
                                            );
                                            await _b.seekTo(target);
                                            _scheduleHide();
                                          }
                                        : null,
                                  ),
                                ),
                              ],
                            ),
                            Row(
                              children: [
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  color: Colors.white,
                                  icon: Icon(
                                    _b.isPlaying
                                        ? Icons.pause_rounded
                                        : Icons.play_arrow_rounded,
                                  ),
                                  onPressed: _togglePlayPause,
                                ),
                                if (isWide)
                                  Text(
                                    '${_formatDuration(displayPos)} / ${hasDuration ? _formatDuration(duration) : '--:--'}',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  )
                                else
                                  Expanded(
                                    child: Text(
                                      '${_formatDuration(displayPos)} / ${hasDuration ? _formatDuration(duration) : '--:--'}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                if (isWide) const Spacer(),
                                _buildVolumeControl(
                                  isMuted: isMuted,
                                  isWide: isWide,
                                ),
                                // Playback speed selector.
                                PopupMenuButton<double>(
                                  tooltip: 'Playback speed ([ / ])',
                                  color: const Color(0xFF1D232C),
                                  onSelected: _setSpeed,
                                  itemBuilder: (_) => [
                                    for (final s in VideoPlayerView.speeds)
                                      PopupMenuItem<double>(
                                        value: s,
                                        child: Row(
                                          children: [
                                            Icon(
                                              Icons.check_rounded,
                                              size: 16,
                                              color:
                                                  (s - _b.playbackRate).abs() <
                                                      0.01
                                                  ? accent
                                                  : Colors.transparent,
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              _formatSpeed(s),
                                              style: const TextStyle(
                                                color: Colors.white,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                  ],
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 6,
                                    ),
                                    child: Text(
                                      _formatSpeed(_b.playbackRate),
                                      style: TextStyle(
                                        color:
                                            (_b.playbackRate - 1.0).abs() > 0.01
                                            ? accent
                                            : Colors.white,
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),
                                // Loop toggle.
                                if (isWide)
                                  IconButton(
                                    tooltip: _loop ? 'Loop on' : 'Loop off',
                                    visualDensity: VisualDensity.compact,
                                    color: _loop ? accent : Colors.white70,
                                    icon: Icon(
                                      _loop
                                          ? Icons.repeat_one_rounded
                                          : Icons.repeat_rounded,
                                      size: 20,
                                    ),
                                    onPressed: () {
                                      setState(() => _loop = !_loop);
                                      _showToast(
                                        _loop ? 'Loop on' : 'Loop off',
                                      );
                                    },
                                  ),
                                // Aspect / fit mode cycle.
                                if (isWide)
                                  IconButton(
                                    tooltip:
                                        'Aspect ratio: ${_fitMode.label} (R)',
                                    visualDensity: VisualDensity.compact,
                                    color: _fitMode == VideoFitMode.fit
                                        ? Colors.white70
                                        : accent,
                                    icon: const Icon(
                                      Icons.aspect_ratio_rounded,
                                      size: 20,
                                    ),
                                    onPressed: _cycleFitMode,
                                  ),
                                if (isWide &&
                                    (widget.subtitles.isNotEmpty ||
                                        widget.onLoadSubtitle != null))
                                  IconButton(
                                    tooltip: widget.subtitles.isEmpty
                                        ? 'Load subtitles (.srt/.vtt)'
                                        : (_captionsEnabled
                                              ? 'Hide captions (C)'
                                              : 'Show captions (C)'),
                                    visualDensity: VisualDensity.compact,
                                    color:
                                        (widget.subtitles.isNotEmpty &&
                                            _captionsEnabled)
                                        ? accent
                                        : Colors.white70,
                                    icon: Icon(
                                      widget.subtitles.isNotEmpty &&
                                              _captionsEnabled
                                          ? Icons.closed_caption_rounded
                                          : Icons.closed_caption_off_rounded,
                                      size: 20,
                                    ),
                                    onPressed: () {
                                      if (widget.subtitles.isNotEmpty) {
                                        setState(
                                          () => _captionsEnabled =
                                              !_captionsEnabled,
                                        );
                                        _showToast(
                                          _captionsEnabled
                                              ? 'Captions: On'
                                              : 'Captions: Off',
                                        );
                                      } else {
                                        widget.onLoadSubtitle?.call();
                                      }
                                      _scheduleHide();
                                    },
                                  ),
                                if (isWide && widget.onNextVideo != null)
                                  IconButton(
                                    tooltip: 'Next video (N)',
                                    visualDensity: VisualDensity.compact,
                                    color: Colors.white70,
                                    icon: const Icon(
                                      Icons.skip_next_rounded,
                                      size: 20,
                                    ),
                                    onPressed: widget.onNextVideo,
                                  ),
                                if (isWide && widget.onTogglePip != null)
                                  IconButton(
                                    tooltip: 'Picture-in-Picture',
                                    visualDensity: VisualDensity.compact,
                                    color: Colors.white70,
                                    icon: const Icon(
                                      Icons.picture_in_picture_alt_rounded,
                                      size: 19,
                                    ),
                                    onPressed: widget.onTogglePip,
                                  ),
                                // Info overlay.
                                if (isWide)
                                  IconButton(
                                    tooltip: 'Video info',
                                    visualDensity: VisualDensity.compact,
                                    color: _showInfo ? accent : Colors.white70,
                                    icon: const Icon(
                                      Icons.tune_rounded,
                                      size: 20,
                                    ),
                                    onPressed: () {
                                      setState(() => _showInfo = !_showInfo);
                                      _scheduleHide();
                                    },
                                  ),
                                if (isWide && widget.onOpenExternal != null)
                                  IconButton(
                                    tooltip: 'Open in system player',
                                    visualDensity: VisualDensity.compact,
                                    color: Colors.white70,
                                    icon: const Icon(
                                      Icons.open_in_new_rounded,
                                      size: 19,
                                    ),
                                    onPressed: widget.onOpenExternal,
                                  ),
                                if (!isWide) _buildCompactOptionsMenu(),
                                IconButton(
                                  tooltip: widget.isFullscreen
                                      ? 'Exit fullscreen (F)'
                                      : 'Fullscreen (F)',
                                  visualDensity: VisualDensity.compact,
                                  color: Colors.white,
                                  icon: Icon(
                                    widget.isFullscreen
                                        ? Icons.fullscreen_exit_rounded
                                        : Icons.fullscreen_rounded,
                                    size: 22,
                                  ),
                                  onPressed: () {
                                    widget.onToggleFullscreen();
                                    _revealControls();
                                  },
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _roundTransportBtn({
    required IconData icon,
    required double size,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    return Material(
      color: Colors.black.withValues(alpha: 0.48),
      shape: const CircleBorder(),
      child: IconButton(
        tooltip: tooltip,
        iconSize: size,
        color: Colors.white,
        icon: Icon(icon),
        onPressed: onPressed,
      ),
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          Text(
            label,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.55),
              fontSize: 12,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
