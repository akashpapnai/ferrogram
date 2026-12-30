import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';

import '../models/drive_item.dart';
import '../services/audio_playback_service.dart';
import '../services/format_utils.dart';
import '../services/media_session_service.dart';
import '../services/music_metadata_service.dart';

/// Cross-platform inline audio player supporting direct HTTP Range streaming
/// (both unencrypted and AES-256-GCM encrypted streams via `MediaStreamServer`)
/// as well as local cached playback.
class AudioPreview extends StatefulWidget {
  const AudioPreview({
    super.key,
    required this.item,
    this.onPositionChanged,
    this.onPlayingChanged,
    this.streamUri,
    this.file,
    this.isStreaming = false,
    this.metadataService,
  });

  final DriveItem item;
  final ValueChanged<Duration>? onPositionChanged;
  final ValueChanged<bool>? onPlayingChanged;
  final Uri? streamUri;
  final File? file;
  final bool isStreaming;
  final MusicMetadataService? metadataService;

  @override
  AudioPreviewState createState() => AudioPreviewState();
}

class AudioPreviewState extends State<AudioPreview> {
  final AudioPlayer _player = AudioPlayer();
  final List<StreamSubscription<dynamic>> _subs = [];
  late final String _mediaSessionOwner =
      'audio-preview-${identityHashCode(this)}';
  late final Future<void> Function() _pauseCallback = _pauseIfPlaying;
  late final VoidCallback _unregisterPauseListener;

  PlayerState _state = PlayerState.stopped;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _muted = false;
  double _rate = 1.0;
  bool _dragging = false;
  double _dragValue = 0;
  bool _loading = true;
  String? _error;

  MusicMetadataService get _metadataService =>
      widget.metadataService ?? MusicMetadataService.instance;

  Duration get position => _position;

  Future<void> pauseForHandoff() async {
    await _player.pause();
  }

  Future<void> _pauseIfPlaying() async {
    if (_state == PlayerState.playing) {
      await _player.pause();
    }
  }

  @override
  void initState() {
    super.initState();
    _unregisterPauseListener =
        AudioPlaybackService.registerPauseListener(_pauseCallback);
    _subs.add(
      _player.onPlayerStateChanged.listen((s) {
        if (mounted) setState(() => _state = s);
        widget.onPlayingChanged?.call(s == PlayerState.playing);
        unawaited(_syncMediaSession());
      }),
    );
    _subs.add(
      _player.onPositionChanged.listen((pos) {
        if (mounted && !_dragging) setState(() => _position = pos);
        widget.onPositionChanged?.call(pos);
        unawaited(_syncMediaSession());
      }),
    );
    _subs.add(
      _player.onDurationChanged.listen((dur) {
        if (mounted) setState(() => _duration = dur);
        unawaited(_syncMediaSession());
      }),
    );
    _subs.add(
      _player.onPlayerComplete.listen((_) {
        if (mounted) {
          setState(() {
            _state = PlayerState.completed;
            _position = _duration;
          });
        }
        unawaited(_syncMediaSession());
      }),
    );
    _startPlayback();
    _metadataService.prefetch(widget.item.name);
  }

  Future<void> _syncMediaSession() async {
    await MediaSessionService.instance.update(
      owner: _mediaSessionOwner,
      title: widget.item.name,
      position: _position,
      duration: _duration,
      playing: _state == PlayerState.playing,
      onPlay: () async {
        if (_state != PlayerState.playing) {
          await AudioPlaybackService.pauseAllExcept(_pauseCallback);
          await _player.resume();
        }
      },
      onPause: () async {
        if (_state == PlayerState.playing) await _player.pause();
      },
      onSeek: _player.seek,
    );
  }

  Future<void> _startPlayback() async {
    try {
      setState(() {
        _error = null;
        _loading = true;
      });
      final uri = widget.streamUri;
      final file = widget.file;
      if (uri != null || file != null) {
        await AudioPlaybackService.pauseAllExcept(_pauseCallback);
      }
      if (uri != null) {
        await _player.play(
          UrlSource(uri.toString(), mimeType: widget.item.mimeType),
        );
      } else if (file != null) {
        await _player.play(
          DeviceFileSource(file.path, mimeType: widget.item.mimeType),
        );
      } else {
        setState(() => _error = 'No audio source available.');
      }
      if (_error == null) widget.onPlayingChanged?.call(true);
    } catch (e) {
      if (mounted) setState(() => _error = 'Audio playback failed: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _togglePlayPause() async {
    try {
      if (_state == PlayerState.playing) {
        await _player.pause();
      } else {
        await AudioPlaybackService.pauseAllExcept(_pauseCallback);
        if (_state == PlayerState.completed ||
            (_duration > Duration.zero && _position >= _duration)) {
          await _player.seek(Duration.zero);
        }
        await _player.resume();
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not control playback: $e');
    }
  }

  Future<void> _seekBy(Duration delta) async {
    final targetMs = (_position.inMilliseconds + delta.inMilliseconds).clamp(
      0,
      _duration > Duration.zero ? _duration.inMilliseconds : 1 << 30,
    );
    final target = Duration(milliseconds: targetMs);
    await _player.seek(target);
    widget.onPositionChanged?.call(target);
  }

  Future<void> _cycleSpeed() async {
    const speeds = [1.0, 1.25, 1.5, 2.0];
    final idx = speeds.indexOf(_rate);
    final next = speeds[(idx + 1) % speeds.length];
    await _player.setPlaybackRate(next);
    if (mounted) setState(() => _rate = next);
  }

  Future<void> _toggleMute() async {
    final next = !_muted;
    await _player.setVolume(next ? 0.0 : 1.0);
    if (mounted) setState(() => _muted = next);
  }

  String _formatDuration(Duration d) {
    final total = d.inSeconds;
    final hours = total ~/ 3600;
    final mins = (total % 3600) ~/ 60;
    final secs = total % 60;
    final mm = mins.toString().padLeft(hours > 0 ? 2 : 1, '0');
    final ss = secs.toString().padLeft(2, '0');
    return hours > 0 ? '$hours:$mm:$ss' : '$mm:$ss';
  }

  @override
  void dispose() {
    _unregisterPauseListener();
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    unawaited(_player.dispose());
    unawaited(MediaSessionService.instance.clear(_mediaSessionOwner));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _metadataService,
      builder: (context, _) {
        final meta =
            _metadataService.cachedFor(widget.item.name) ??
            _metadataService.fallbackFor(widget.item.name);
        final theme = Theme.of(context);
        final accent = theme.colorScheme.primary;
        final isDark = theme.brightness == Brightness.dark;
        final maxMs = _duration.inMilliseconds > 0
            ? _duration.inMilliseconds.toDouble()
            : 1.0;
        final currentMs = _dragging
            ? _dragValue.clamp(0.0, maxMs)
            : _position.inMilliseconds.toDouble().clamp(0.0, maxMs);
        final isPlaying = _state == PlayerState.playing;

        return LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 740;
            final artworkSize = math
                .min(
                  math.min(
                    constraints.maxWidth * (wide ? 0.38 : 0.72),
                    constraints.maxHeight * (wide ? 0.72 : 0.38),
                  ),
                  340.0,
                )
                .clamp(168.0, 340.0)
                .toDouble();
            final artwork = _buildArtwork(
              artworkSize,
              accent,
              isPlaying,
              artworkUrl: meta.artworkUrl,
            );
            final panel = _buildControlPanel(
              context,
              accent: accent,
              isPlaying: isPlaying,
              maxMs: maxMs,
              currentMs: currentMs,
              wide: wide,
              meta: meta,
            );

            return DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0, -0.8),
                  radius: 1.45,
                  colors: [
                    accent.withValues(alpha: isDark ? 0.19 : 0.1),
                    theme.scaffoldBackgroundColor,
                  ],
                ),
              ),
              child: SafeArea(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1120),
                    child: SingleChildScrollView(
                      padding: EdgeInsets.symmetric(
                        horizontal: wide ? 44 : 22,
                        vertical: wide ? 24 : 20,
                      ),
                      child: wide
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Expanded(
                                  flex: 5,
                                  child: Center(child: artwork),
                                ),
                                const SizedBox(width: 56),
                                Expanded(flex: 6, child: panel),
                              ],
                            )
                          : Column(
                              children: [
                                artwork,
                                const SizedBox(height: 28),
                                panel,
                              ],
                            ),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildArtwork(
    double size,
    Color accent,
    bool isPlaying, {
    String? artworkUrl,
  }) {
    if (artworkUrl != null && artworkUrl.isNotEmpty) {
      return SizedBox.square(
        dimension: size,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(26),
            boxShadow: [
              BoxShadow(
                color: accent.withValues(alpha: 0.28),
                blurRadius: 38,
                offset: const Offset(0, 18),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(26),
            child: Image.network(
              artworkUrl,
              width: size,
              height: size,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              frameBuilder: (context, child, frame, wasSync) {
                if (wasSync || frame != null) return child;
                return _buildDefaultArtwork(size, accent, isPlaying);
              },
              errorBuilder: (_, _, _) =>
                  _buildDefaultArtwork(size, accent, isPlaying),
            ),
          ),
        ),
      );
    }
    return _buildDefaultArtwork(size, accent, isPlaying);
  }

  Widget _buildDefaultArtwork(double size, Color accent, bool isPlaying) {
    return SizedBox.square(
      dimension: size,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(26),
          boxShadow: [
            BoxShadow(
              color: accent.withValues(alpha: 0.28),
              blurRadius: 38,
              offset: const Offset(0, 18),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(26),
          child: Stack(
            fit: StackFit.expand,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      accent.withValues(alpha: 0.94),
                      Color.lerp(accent, const Color(0xFF15131E), 0.52)!,
                      const Color(0xFF12131A),
                    ],
                  ),
                ),
              ),
              Positioned(
                top: -size * 0.22,
                right: -size * 0.18,
                child: Container(
                  width: size * 0.72,
                  height: size * 0.72,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white.withValues(alpha: 0.1),
                  ),
                ),
              ),
              Center(
                child: AnimatedScale(
                  scale: isPlaying ? 1 : 0.94,
                  duration: const Duration(milliseconds: 350),
                  curve: Curves.easeOutCubic,
                  child: Container(
                    width: size * 0.59,
                    height: size * 0.59,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        colors: [
                          const Color(0xFF333340),
                          const Color(0xFF111116),
                        ],
                      ),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.22),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.3),
                          blurRadius: 22,
                          offset: const Offset(0, 12),
                        ),
                      ],
                    ),
                    child: Center(
                      child: Container(
                        width: size * 0.23,
                        height: size * 0.23,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: accent,
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.42),
                            width: 1.5,
                          ),
                        ),
                        child: Icon(
                          Icons.graphic_eq_rounded,
                          color: Colors.white,
                          size: size * 0.12,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 18,
                bottom: 17,
                child: Text(
                  'FERROGRAM  •  AUDIO',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.76),
                    fontSize: size * 0.031,
                    letterSpacing: 1.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildControlPanel(
    BuildContext context, {
    required Color accent,
    required bool isPlaying,
    required double maxMs,
    required double currentMs,
    required bool wide,
    required MusicMetadata meta,
  }) {
    final theme = Theme.of(context);
    final alignment = wide
        ? CrossAxisAlignment.start
        : CrossAxisAlignment.center;
    final textAlign = wide ? TextAlign.left : TextAlign.center;
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.62);
    final rateLabel =
        '${_rate == _rate.roundToDouble() ? _rate.toStringAsFixed(0) : _rate}×';

    return Column(
      crossAxisAlignment: alignment,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: wide ? MainAxisSize.max : MainAxisSize.min,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: _error != null ? theme.colorScheme.error : accent,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 9),
            Text(
              _error != null
                  ? 'PLAYBACK ISSUE'
                  : (isPlaying
                        ? 'NOW PLAYING'
                        : (_state == PlayerState.paused
                              ? 'PAUSED'
                              : 'READY WHEN YOU ARE')),
              style: theme.textTheme.labelSmall?.copyWith(
                color: muted,
                letterSpacing: 1.7,
                fontWeight: FontWeight.w800,
              ),
            ),
            if (wide) const Spacer(),
            if (_loading)
              SizedBox(
                width: 17,
                height: 17,
                child: CircularProgressIndicator(strokeWidth: 2, color: accent),
              ),
          ],
        ),
        SizedBox(height: wide ? 16 : 12),
        Text(
          widget.item.name,
          textAlign: textAlign,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.headlineSmall?.copyWith(
            fontSize: wide ? 29 : 24,
            height: 1.13,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.7,
          ),
        ),
        if (meta.artist != null && meta.artist!.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            meta.album != null && meta.album!.isNotEmpty
                ? '${meta.artist!}  •  ${meta.album!}'
                : meta.artist!,
            textAlign: textAlign,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(color: muted),
          ),
        ],
        const SizedBox(height: 12),
        Wrap(
          alignment: wide ? WrapAlignment.start : WrapAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            _statusChip(
              context,
              Icons.audiotrack_rounded,
              FormatUtils.formatBytes(widget.item.size),
            ),
            if (widget.isStreaming)
              _statusChip(context, Icons.wifi_tethering_rounded, 'Streaming'),
            if (widget.item.encrypted)
              _statusChip(context, Icons.lock_outline_rounded, 'Encrypted'),
          ],
        ),
        SizedBox(height: wide ? 27 : 21),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 4,
            activeTrackColor: accent,
            inactiveTrackColor: theme.colorScheme.onSurface.withValues(
              alpha: 0.16,
            ),
            thumbColor: theme.colorScheme.onSurface,
            overlayColor: accent.withValues(alpha: 0.16),
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
          ),
          child: Slider(
            value: currentMs,
            min: 0,
            max: maxMs,
            onChanged: _duration > Duration.zero
                ? (value) => setState(() {
                    _dragging = true;
                    _dragValue = value;
                  })
                : null,
            onChangeEnd: _duration > Duration.zero
                ? (value) async {
                    setState(() => _dragging = false);
                    final position = Duration(milliseconds: value.round());
                    await _player.seek(position);
                    widget.onPositionChanged?.call(position);
                  }
                : null,
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                _formatDuration(_position),
                style: theme.textTheme.labelSmall,
              ),
              Text(
                _duration > Duration.zero
                    ? _formatDuration(_duration)
                    : '--:--',
                style: theme.textTheme.labelSmall?.copyWith(color: muted),
              ),
            ],
          ),
        ),
        SizedBox(height: wide ? 24 : 18),
        Row(
          mainAxisAlignment: wide
              ? MainAxisAlignment.start
              : MainAxisAlignment.center,
          children: [
            IconButton.filledTonal(
              tooltip: 'Back 10 seconds',
              onPressed: () => _seekBy(const Duration(seconds: -10)),
              icon: const Icon(Icons.replay_10_rounded),
              style: IconButton.styleFrom(
                minimumSize: const Size(52, 52),
                foregroundColor: theme.colorScheme.onSurface,
                backgroundColor: theme.colorScheme.onSurface.withValues(
                  alpha: 0.08,
                ),
              ),
            ),
            SizedBox(width: wide ? 20 : 26),
            IconButton.filled(
              tooltip: isPlaying ? 'Pause' : 'Play',
              onPressed: _togglePlayPause,
              icon: Icon(
                isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                size: 35,
              ),
              style: IconButton.styleFrom(
                minimumSize: const Size(68, 68),
                foregroundColor: theme.colorScheme.onPrimary,
                backgroundColor: accent,
              ),
            ),
            SizedBox(width: wide ? 20 : 26),
            IconButton.filledTonal(
              tooltip: 'Forward 10 seconds',
              onPressed: () => _seekBy(const Duration(seconds: 10)),
              icon: const Icon(Icons.forward_10_rounded),
              style: IconButton.styleFrom(
                minimumSize: const Size(52, 52),
                foregroundColor: theme.colorScheme.onSurface,
                backgroundColor: theme.colorScheme.onSurface.withValues(
                  alpha: 0.08,
                ),
              ),
            ),
          ],
        ),
        SizedBox(height: wide ? 23 : 17),
        Wrap(
          alignment: wide ? WrapAlignment.start : WrapAlignment.center,
          spacing: 10,
          runSpacing: 10,
          children: [
            ActionChip(
              avatar: const Icon(Icons.speed_rounded, size: 18),
              label: Text(rateLabel),
              onPressed: _cycleSpeed,
            ),
            ActionChip(
              avatar: Icon(
                _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                size: 18,
              ),
              label: Text(_muted ? 'Muted' : 'Sound on'),
              onPressed: _toggleMute,
            ),
          ],
        ),
        if (_error != null) ...[
          const SizedBox(height: 18),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: theme.colorScheme.errorContainer,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.error_outline_rounded,
                  color: theme.colorScheme.onErrorContainer,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _error!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onErrorContainer,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Retry',
                  onPressed: _startPlayback,
                  icon: const Icon(Icons.refresh_rounded),
                  color: theme.colorScheme.onErrorContainer,
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _statusChip(BuildContext context, IconData icon, String label) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
      decoration: BoxDecoration(
        color: theme.colorScheme.onSurface.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: theme.colorScheme.onSurface.withValues(alpha: 0.08),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: theme.colorScheme.primary),
          const SizedBox(width: 6),
          Text(label, style: theme.textTheme.labelSmall),
        ],
      ),
    );
  }
}
