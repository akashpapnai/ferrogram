import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';

import '../models/drive_item.dart';
import '../services/format_utils.dart';

/// Cross-platform inline audio player supporting direct HTTP Range streaming
/// (both unencrypted and AES-256-GCM encrypted streams via `MediaStreamServer`)
/// as well as local cached playback.
class AudioPreview extends StatefulWidget {
  const AudioPreview({
    super.key,
    required this.item,
    this.streamUri,
    this.file,
    this.isStreaming = false,
  });

  final DriveItem item;
  final Uri? streamUri;
  final File? file;
  final bool isStreaming;

  @override
  State<AudioPreview> createState() => _AudioPreviewState();
}

class _AudioPreviewState extends State<AudioPreview> {
  final AudioPlayer _player = AudioPlayer();
  final List<StreamSubscription<dynamic>> _subs = [];

  PlayerState _state = PlayerState.stopped;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _muted = false;
  double _rate = 1.0;
  bool _dragging = false;
  double _dragValue = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    _subs.add(_player.onPlayerStateChanged.listen((s) {
      if (mounted) setState(() => _state = s);
    }));
    _subs.add(_player.onPositionChanged.listen((pos) {
      if (mounted && !_dragging) setState(() => _position = pos);
    }));
    _subs.add(_player.onDurationChanged.listen((dur) {
      if (mounted) setState(() => _duration = dur);
    }));
    _subs.add(_player.onPlayerComplete.listen((_) {
      if (mounted) {
        setState(() {
          _state = PlayerState.completed;
          _position = _duration;
        });
      }
    }));
    _startPlayback();
  }

  Future<void> _startPlayback() async {
    try {
      setState(() => _error = null);
      final uri = widget.streamUri;
      final file = widget.file;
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
    } catch (e) {
      if (mounted) setState(() => _error = 'Audio playback failed: $e');
    }
  }

  Future<void> _togglePlayPause() async {
    try {
      if (_state == PlayerState.playing) {
        await _player.pause();
      } else {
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
    final targetMs = (_position.inMilliseconds + delta.inMilliseconds)
        .clamp(0, _duration > Duration.zero ? _duration.inMilliseconds : 1 << 30);
    await _player.seek(Duration(milliseconds: targetMs));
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
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    unawaited(_player.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final maxMs =
        _duration.inMilliseconds > 0 ? _duration.inMilliseconds.toDouble() : 1.0;
    final currentMs = _dragging
        ? _dragValue.clamp(0.0, maxMs)
        : _position.inMilliseconds.toDouble().clamp(0.0, maxMs);
    final isPlaying = _state == PlayerState.playing;

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 32),
            decoration: BoxDecoration(
              color: const Color(0xFF141923),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.45),
                  blurRadius: 32,
                  offset: const Offset(0, 12),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 112,
                  height: 112,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        const Color(0xFF58A6FF).withValues(alpha: 0.35),
                        accent.withValues(alpha: 0.25),
                      ],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(28),
                    border: Border.all(
                      color: const Color(0xFF58A6FF).withValues(alpha: 0.4),
                    ),
                  ),
                  child: const Icon(
                    Icons.music_note_rounded,
                    size: 54,
                    color: Color(0xFF79C0FF),
                  ),
                ),
                const SizedBox(height: 22),
                Text(
                  widget.item.name,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  alignment: WrapAlignment.center,
                  children: [
                    _pill(FormatUtils.formatBytes(widget.item.size)),
                    if (widget.isStreaming) _pill('Streaming', color: const Color(0xFF3FB950)),
                    if (widget.item.encrypted)
                      _pill('AES-256-GCM', color: const Color(0xFFD29922)),
                  ],
                ),
                if (_error != null) ...[
                  const SizedBox(height: 16),
                  Text(
                    _error!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.redAccent, fontSize: 13),
                  ),
                  const SizedBox(height: 10),
                  TextButton.icon(
                    onPressed: _startPlayback,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Retry'),
                  ),
                ],
                const SizedBox(height: 24),
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 4,
                    thumbShape:
                        const RoundSliderThumbShape(enabledThumbRadius: 7),
                    activeTrackColor: accent,
                    inactiveTrackColor: Colors.white.withValues(alpha: 0.16),
                    thumbColor: accent,
                  ),
                  child: Slider(
                    value: currentMs,
                    min: 0,
                    max: maxMs,
                    onChanged: _duration > Duration.zero
                        ? (v) => setState(() {
                              _dragging = true;
                              _dragValue = v;
                            })
                        : null,
                    onChangeEnd: _duration > Duration.zero
                        ? (v) async {
                            setState(() => _dragging = false);
                            await _player.seek(Duration(milliseconds: v.round()));
                          }
                        : null,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        _formatDuration(_position),
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.72),
                          fontSize: 12.5,
                        ),
                      ),
                      Text(
                        _duration > Duration.zero
                            ? _formatDuration(_duration)
                            : '--:--',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.72),
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    TextButton(
                      onPressed: _cycleSpeed,
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.white70,
                        minimumSize: const Size(52, 36),
                      ),
                      child: Text(
                        '${_rate == _rate.roundToDouble() ? _rate.toStringAsFixed(0) : _rate}x',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      tooltip: 'Back 10 seconds',
                      color: Colors.white,
                      iconSize: 28,
                      onPressed: () => _seekBy(const Duration(seconds: -10)),
                      icon: const Icon(Icons.replay_10_rounded),
                    ),
                    const SizedBox(width: 8),
                    Material(
                      color: accent,
                      shape: const CircleBorder(),
                      child: IconButton(
                        tooltip: isPlaying ? 'Pause' : 'Play',
                        color: Colors.white,
                        iconSize: 38,
                        padding: const EdgeInsets.all(14),
                        onPressed: _togglePlayPause,
                        icon: Icon(
                          isPlaying
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      tooltip: 'Forward 10 seconds',
                      color: Colors.white,
                      iconSize: 28,
                      onPressed: () => _seekBy(const Duration(seconds: 10)),
                      icon: const Icon(Icons.forward_10_rounded),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      tooltip: _muted ? 'Unmute' : 'Mute',
                      color: Colors.white70,
                      onPressed: _toggleMute,
                      icon: Icon(
                        _muted
                            ? Icons.volume_off_rounded
                            : Icons.volume_up_rounded,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _pill(String text, {Color? color}) {
    final c = color ?? Colors.white70;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.withValues(alpha: 0.3)),
      ),
      child: Text(
        text,
        style: TextStyle(color: c, fontSize: 12, fontWeight: FontWeight.w600),
      ),
    );
  }
}
