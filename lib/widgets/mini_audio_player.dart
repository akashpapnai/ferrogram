import 'package:flutter/material.dart';

import '../models/drive_item.dart';
import '../services/audio_playback_service.dart';
import '../services/music_metadata_service.dart';
import 'music_player_components.dart';

enum _PlayerTab { playing, queue }

String _formatTrackTime(Duration d) {
  final total = d.inSeconds;
  final m = (total ~/ 60).toString();
  final s = (total % 60).toString().padLeft(2, '0');
  return '$m:$s';
}

/// Sleek bottom mini-player docked above the screen edge whenever an audio
/// track or folder playlist is active in [AudioPlaybackService].
class MiniAudioPlayer extends StatelessWidget {
  MiniAudioPlayer({
    super.key,
    required this.service,
    MusicMetadataService? metadataService,
  }) : metadataService = metadataService ?? MusicMetadataService.instance;

  final AudioPlaybackService service;
  final MusicMetadataService metadataService;

  static void showExpandedPlayer(
    BuildContext context, {
    required AudioPlaybackService service,
    MusicMetadataService? metadataService,
  }) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _ExpandedPlayerSheet(
        service: service,
        metadataService: metadataService ?? MusicMetadataService.instance,
      ),
    );
  }

  void _showExpandedPlayer(BuildContext context) {
    showExpandedPlayer(
      context,
      service: service,
      metadataService: metadataService,
    );
  }

  void _showQueueSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) =>
          _UpNextSheet(service: service, metadataService: metadataService),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([service, metadataService]),
      builder: (context, _) {
        final item = service.currentItem;
        if (item == null) return const SizedBox.shrink();

        // Prefetch cover art silently in the background.
        metadataService.prefetch(item.name);
        final meta =
            metadataService.cachedFor(item.name) ??
            metadataService.fallbackFor(item.name);

        final theme = Theme.of(context);
        final isDark = theme.brightness == Brightness.dark;
        final accent = theme.colorScheme.primary;
        final compact = MediaQuery.of(context).size.width < 560;
        final maxMs = service.duration.inMilliseconds > 0
            ? service.duration.inMilliseconds.toDouble()
            : 1.0;
        final progress = (service.position.inMilliseconds / maxMs).clamp(
          0.0,
          1.0,
        );

        final subtitle = service.error != null
            ? service.error!
            : (meta.artist != null && meta.artist!.isNotEmpty
                  ? meta.artist!
                  : '${_formatTrackTime(service.position)} / ${_formatTrackTime(service.duration)}'
                        '${service.queue.length > 1 ? ' · ${service.currentIndex + 1}/${service.queue.length}' : ''}');

        return Material(
          color: theme.colorScheme.surface,
          elevation: 8,
          child: Container(
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(
                  color: theme.dividerColor.withValues(
                    alpha: isDark ? 0.28 : 0.16,
                  ),
                ),
              ),
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: [
                  accent.withValues(alpha: isDark ? 0.08 : 0.05),
                  Colors.transparent,
                ],
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (service.isLoading)
                  LinearProgressIndicator(
                    minHeight: 2.5,
                    backgroundColor: accent.withValues(alpha: 0.12),
                  )
                else
                  SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 2.5,
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 4,
                      ),
                      overlayShape: const RoundSliderOverlayShape(
                        overlayRadius: 10,
                      ),
                      activeTrackColor: accent,
                      inactiveTrackColor: accent.withValues(alpha: 0.16),
                      thumbColor: accent,
                    ),
                    child: Slider(
                      value: progress,
                      semanticFormatterCallback: (value) {
                        final position = Duration(
                          milliseconds:
                              (service.duration.inMilliseconds * value).round(),
                        );
                        return '${_formatTrackTime(position)} of ${_formatTrackTime(service.duration)}';
                      },
                      onChanged: service.duration > Duration.zero
                          ? (value) => service.seekTo(
                              Duration(
                                milliseconds:
                                    (service.duration.inMilliseconds * value)
                                        .round(),
                              ),
                            )
                          : null,
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 2, 8, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => _showExpandedPlayer(context),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 2,
                              vertical: 2,
                            ),
                            child: Row(
                              children: [
                                TrackArtwork(
                                  size: 42,
                                  artworkUrl: meta.artworkUrl,
                                  borderRadius: 11,
                                ),
                                const SizedBox(width: 11),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        item.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.bodyMedium
                                            ?.copyWith(
                                              fontWeight: FontWeight.w700,
                                              letterSpacing: -0.1,
                                            ),
                                      ),
                                      const SizedBox(height: 1),
                                      Text(
                                        subtitle,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              fontSize: 11.5,
                                              color: service.error != null
                                                  ? theme.colorScheme.error
                                                  : theme.colorScheme.onSurface
                                                        .withValues(
                                                          alpha: 0.62,
                                                        ),
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      if (!compact)
                        IconButton(
                          tooltip: 'Previous (P / Shift+←)',
                          icon: const Icon(Icons.skip_previous_rounded),
                          iconSize: 22,
                          visualDensity: VisualDensity.compact,
                          onPressed: service.hasPrevious
                              ? service.previous
                              : null,
                        ),
                      IconButton.filledTonal(
                        tooltip: service.isPlaying
                            ? 'Pause (Space)'
                            : 'Play (Space)',
                        style: IconButton.styleFrom(
                          minimumSize: const Size(38, 38),
                          padding: EdgeInsets.zero,
                          backgroundColor: accent.withValues(
                            alpha: isDark ? 0.22 : 0.14,
                          ),
                          foregroundColor: accent,
                        ),
                        icon: Icon(
                          service.isPlaying
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                        ),
                        iconSize: 24,
                        onPressed: service.togglePlayPause,
                      ),
                      if (!compact)
                        IconButton(
                          tooltip: 'Next (N / Shift+→)',
                          icon: const Icon(Icons.skip_next_rounded),
                          iconSize: 22,
                          visualDensity: VisualDensity.compact,
                          onPressed: service.hasNext ? service.next : null,
                        ),
                      if (!compact)
                        IconButton(
                          tooltip: 'Up next',
                          icon: const Icon(Icons.queue_music_rounded),
                          iconSize: 21,
                          visualDensity: VisualDensity.compact,
                          onPressed: () => _showQueueSheet(context),
                        )
                      else
                        PopupMenuButton<String>(
                          tooltip: 'More player options',
                          onSelected: (action) {
                            switch (action) {
                              case 'previous':
                                if (service.hasPrevious) service.previous();
                              case 'next':
                                if (service.hasNext) service.next();
                              case 'queue':
                                _showQueueSheet(context);
                            }
                          },
                          itemBuilder: (_) => [
                            if (service.hasPrevious)
                              const PopupMenuItem(
                                value: 'previous',
                                child: Text('Previous track'),
                              ),
                            if (service.hasNext)
                              const PopupMenuItem(
                                value: 'next',
                                child: Text('Next track'),
                              ),
                            const PopupMenuItem(
                              value: 'queue',
                              child: Text('Up next'),
                            ),
                          ],
                          child: const Padding(
                            padding: EdgeInsets.all(8),
                            child: Icon(Icons.more_vert_rounded, size: 20),
                          ),
                        ),
                      IconButton(
                        tooltip: 'Close player',
                        icon: const Icon(Icons.close_rounded),
                        iconSize: 20,
                        visualDensity: VisualDensity.compact,
                        onPressed: service.stopAndClear,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _UpNextSheet extends StatelessWidget {
  const _UpNextSheet({required this.service, required this.metadataService});

  final AudioPlaybackService service;
  final MusicMetadataService metadataService;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([service, metadataService]),
      builder: (context, _) {
        final theme = Theme.of(context);
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.82,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: _UpNextPane(
                    service: service,
                    metadataService: metadataService,
                    showHeader: true,
                    onClose: () => Navigator.of(context).pop(),
                  ),
                ),
                Divider(
                  height: 1,
                  color: theme.colorScheme.outline.withValues(alpha: 0.35),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ExpandedPlayerSheet extends StatefulWidget {
  const _ExpandedPlayerSheet({
    required this.service,
    required this.metadataService,
  });

  final AudioPlaybackService service;
  final MusicMetadataService metadataService;

  @override
  State<_ExpandedPlayerSheet> createState() => _ExpandedPlayerSheetState();
}

class _ExpandedPlayerSheetState extends State<_ExpandedPlayerSheet> {
  late _PlayerTab _tab;

  @override
  void initState() {
    super.initState();
    _tab = _PlayerTab.playing;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.service, widget.metadataService]),
      builder: (context, _) {
        final service = widget.service;
        final item = service.currentItem;
        if (item == null) return const SizedBox.shrink();

        widget.metadataService.prefetch(item.name);
        final meta =
            widget.metadataService.cachedFor(item.name) ??
            widget.metadataService.fallbackFor(item.name);

        final theme = Theme.of(context);
        final isDark = theme.brightness == Brightness.dark;
        final accent = theme.colorScheme.primary;
        final surfaceBg = isDark
            ? const Color(0xFF0E131C)
            : const Color(0xFFF7F9FC);
        final highlightedSurface = Color.alphaBlend(
          accent.withValues(alpha: isDark ? 0.22 : 0.12),
          surfaceBg,
        );

        return FractionallySizedBox(
          heightFactor: 0.94,
          child: ClipRRect(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: surfaceBg,
                gradient: RadialGradient(
                  center: const Alignment(0, -0.88),
                  radius: 1.4,
                  colors: [highlightedSurface, surfaceBg],
                ),
              ),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 12, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: _TabPillBar(
                            selected: _tab,
                            queueCount: service.queue.length,
                            onSelected: (next) => setState(() => _tab = next),
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton(
                          tooltip: 'Minimize player',
                          onPressed: () => Navigator.of(context).pop(),
                          icon: const Icon(Icons.keyboard_arrow_down_rounded),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      child: switch (_tab) {
                        _PlayerTab.playing => KeyedSubtree(
                          key: const ValueKey('tab-playing'),
                          child: _buildNowPlayingPane(
                            context,
                            service,
                            item,
                            meta,
                            accent,
                            theme,
                          ),
                        ),
                        _PlayerTab.queue => KeyedSubtree(
                          key: const ValueKey('tab-queue'),
                          child: _UpNextPane(
                            service: service,
                            metadataService: widget.metadataService,
                            showHeader: false,
                          ),
                        ),
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildNowPlayingPane(
    BuildContext context,
    AudioPlaybackService service,
    DriveItem item,
    MusicMetadata meta,
    Color accent,
    ThemeData theme,
  ) {
    final isDark = theme.brightness == Brightness.dark;
    final maxMs = service.duration.inMilliseconds > 0
        ? service.duration.inMilliseconds.toDouble()
        : 1.0;
    final progress = (service.position.inMilliseconds / maxMs).clamp(0.0, 1.0);
    final artSize = (MediaQuery.sizeOf(context).width - 80)
        .clamp(160.0, 290.0)
        .toDouble();
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.62);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 14, 24, 24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            children: [
              TrackArtwork(
                size: artSize,
                artworkUrl: meta.artworkUrl,
                borderRadius: 24,
                showShadow: true,
              ),
              const SizedBox(height: 28),
              Text(
                item.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.5,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                [
                  if (meta.artist != null && meta.artist!.isNotEmpty)
                    meta.artist!,
                  if (meta.album != null && meta.album!.isNotEmpty) meta.album!,
                  if ((meta.artist == null || meta.artist!.isEmpty) &&
                      service.queue.length > 1)
                    'Track ${service.currentIndex + 1} of ${service.queue.length}',
                ].join('  •  ').ifEmpty('Audio track'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(color: muted),
              ),
              const SizedBox(height: 22),
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 4,
                  activeTrackColor: accent,
                  inactiveTrackColor: theme.colorScheme.onSurface.withValues(
                    alpha: 0.14,
                  ),
                  thumbColor: theme.colorScheme.onSurface,
                  overlayColor: accent.withValues(alpha: 0.16),
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 6,
                  ),
                ),
                child: Slider(
                  value: progress,
                  onChanged: service.duration > Duration.zero
                      ? (value) => service.seekTo(
                          Duration(milliseconds: (maxMs * value).round()),
                        )
                      : null,
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      _formatTrackTime(service.position),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: muted,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    Text(
                      service.duration > Duration.zero
                          ? _formatTrackTime(service.duration)
                          : '--:--',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: muted,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    tooltip: 'Shuffle (S)',
                    color: service.shuffle ? accent : muted,
                    onPressed: service.toggleShuffle,
                    icon: const Icon(Icons.shuffle_rounded, size: 22),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: 'Previous',
                    iconSize: 34,
                    onPressed: service.hasPrevious ? service.previous : null,
                    icon: const Icon(Icons.skip_previous_rounded),
                  ),
                  const SizedBox(width: 14),
                  Container(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: accent.withValues(alpha: isDark ? 0.42 : 0.3),
                          blurRadius: 22,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: IconButton.filled(
                      tooltip: service.isPlaying ? 'Pause' : 'Play',
                      style: IconButton.styleFrom(
                        minimumSize: const Size(68, 68),
                        backgroundColor: accent,
                        foregroundColor: theme.colorScheme.onPrimary,
                      ),
                      onPressed: service.togglePlayPause,
                      icon: Icon(
                        service.isPlaying
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        size: 36,
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  IconButton(
                    tooltip: 'Next',
                    iconSize: 34,
                    onPressed: service.hasNext ? service.next : null,
                    icon: const Icon(Icons.skip_next_rounded),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: 'Repeat: ${service.repeatMode.name} (R)',
                    color: service.repeatMode != AudioRepeatMode.off
                        ? accent
                        : muted,
                    onPressed: service.cycleRepeatMode,
                    icon: Icon(
                      service.repeatMode == AudioRepeatMode.one
                          ? Icons.repeat_one_rounded
                          : Icons.repeat_rounded,
                      size: 22,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 22),
              ActionChip(
                avatar: const Icon(Icons.queue_music_rounded, size: 17),
                label: Text('Up next (${service.queue.length})'),
                onPressed: () => setState(() => _tab = _PlayerTab.queue),
              ),
              if (service.error != null) ...[
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.errorContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    service.error!,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: theme.colorScheme.onErrorContainer),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _TabPillBar extends StatelessWidget {
  const _TabPillBar({
    required this.selected,
    required this.queueCount,
    required this.onSelected,
  });

  final _PlayerTab selected;
  final int queueCount;
  final ValueChanged<_PlayerTab> onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final accent = theme.colorScheme.primary;

    Widget pill(_PlayerTab tab, String label, IconData icon) {
      final active = selected == tab;
      return Expanded(
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => onSelected(tab),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
            decoration: BoxDecoration(
              color: active
                  ? accent.withValues(alpha: isDark ? 0.22 : 0.14)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  icon,
                  size: 16,
                  color: active
                      ? accent
                      : theme.colorScheme.onSurface.withValues(alpha: 0.62),
                ),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                      color: active
                          ? accent
                          : theme.colorScheme.onSurface.withValues(alpha: 0.72),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: theme.colorScheme.onSurface.withValues(
          alpha: isDark ? 0.06 : 0.05,
        ),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(
          color: theme.colorScheme.outline.withValues(alpha: 0.25),
        ),
      ),
      child: Row(
        children: [
          pill(_PlayerTab.playing, 'Playing', Icons.graphic_eq_rounded),
          pill(
            _PlayerTab.queue,
            'Up next ($queueCount)',
            Icons.queue_music_rounded,
          ),
        ],
      ),
    );
  }
}

/// Modernized "Up next" queue panel with a pinned Now Playing card,
/// shuffle/repeat pill toggles, cover thumbnails, and clean rounded rows.
class _UpNextPane extends StatelessWidget {
  const _UpNextPane({
    required this.service,
    required this.metadataService,
    required this.showHeader,
    this.onClose,
  });

  final AudioPlaybackService service;
  final MusicMetadataService metadataService;
  final bool showHeader;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final accent = theme.colorScheme.primary;
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.6);
    final queue = service.queue;
    final currentIndex = service.currentIndex;
    final currentItem = service.currentItem;

    final upcomingIndices = <int>[];
    for (var i = 0; i < queue.length; i++) {
      if (i != currentIndex) upcomingIndices.add(i);
    }

    final repeatLabel = switch (service.repeatMode) {
      AudioRepeatMode.off => 'Repeat off',
      AudioRepeatMode.all => 'Repeat all',
      AudioRepeatMode.one => 'Repeat one',
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(20, showHeader ? 4 : 8, 14, 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          'Up next',
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.4,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: accent.withValues(
                              alpha: isDark ? 0.2 : 0.12,
                            ),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            '${queue.length}',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: accent,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      queue.length <= 1
                          ? 'Single track queued'
                          : 'Playing ${currentIndex + 1} of ${queue.length}',
                      style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    ),
                  ],
                ),
              ),
              if (onClose != null)
                IconButton(
                  tooltip: 'Close queue',
                  icon: const Icon(Icons.close_rounded, size: 20),
                  onPressed: onClose,
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Row(
            children: [
              Expanded(
                child: _QueueTogglePill(
                  icon: Icons.shuffle_rounded,
                  label: service.shuffle ? 'Shuffle on' : 'Shuffle',
                  active: service.shuffle,
                  onTap: service.toggleShuffle,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _QueueTogglePill(
                  icon: service.repeatMode == AudioRepeatMode.one
                      ? Icons.repeat_one_rounded
                      : Icons.repeat_rounded,
                  label: repeatLabel,
                  active: service.repeatMode != AudioRepeatMode.off,
                  onTap: service.cycleRepeatMode,
                ),
              ),
            ],
          ),
        ),
        Flexible(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
            children: [
              if (currentItem != null) ...[
                _queueSectionLabel('NOW PLAYING', muted),
                const SizedBox(height: 6),
                _buildCurrentCard(
                  context,
                  currentItem,
                  accent,
                  isDark,
                  theme,
                  muted,
                ),
                const SizedBox(height: 16),
              ],
              if (upcomingIndices.isNotEmpty) ...[
                Row(
                  children: [
                    _queueSectionLabel('IN QUEUE', muted),
                    const Spacer(),
                    Text(
                      '${upcomingIndices.length} more',
                      style: theme.textTheme.labelSmall?.copyWith(color: muted),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                for (final idx in upcomingIndices) ...[
                  _buildQueueRow(context, queue[idx], idx, theme, muted),
                  const SizedBox(height: 6),
                ],
              ] else
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28),
                  child: Column(
                    children: [
                      Icon(
                        Icons.library_music_outlined,
                        size: 36,
                        color: muted.withValues(alpha: 0.55),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'No other tracks in this queue.',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: muted,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _queueSectionLabel(String label, Color color) {
    return Text(
      label,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w800,
        letterSpacing: 0.9,
        color: color,
      ),
    );
  }

  Widget _buildCurrentCard(
    BuildContext context,
    DriveItem item,
    Color accent,
    bool isDark,
    ThemeData theme,
    Color muted,
  ) {
    metadataService.prefetch(item.name);
    final meta =
        metadataService.cachedFor(item.name) ??
        metadataService.fallbackFor(item.name);

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: isDark ? 0.14 : 0.09),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: accent.withValues(alpha: isDark ? 0.36 : 0.28),
        ),
      ),
      child: Row(
        children: [
          TrackArtwork(size: 52, artworkUrl: meta.artworkUrl, borderRadius: 13),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    if (meta.artist != null && meta.artist!.isNotEmpty)
                      meta.artist!,
                    '${_formatTrackTime(service.position)} / ${_formatTrackTime(service.duration)}',
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: muted,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          IconButton.filled(
            tooltip: service.isPlaying ? 'Pause' : 'Play',
            style: IconButton.styleFrom(
              minimumSize: const Size(40, 40),
              padding: EdgeInsets.zero,
              backgroundColor: accent,
              foregroundColor: theme.colorScheme.onPrimary,
            ),
            onPressed: service.togglePlayPause,
            icon: Icon(
              service.isPlaying
                  ? Icons.pause_rounded
                  : Icons.play_arrow_rounded,
              size: 22,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQueueRow(
    BuildContext context,
    DriveItem item,
    int index,
    ThemeData theme,
    Color muted,
  ) {
    final isDark = theme.brightness == Brightness.dark;
    final meta =
        metadataService.cachedFor(item.name) ??
        metadataService.fallbackFor(item.name);

    return Material(
      color: theme.colorScheme.onSurface.withValues(
        alpha: isDark ? 0.045 : 0.035,
      ),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => service.skipToIndex(index),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          child: Row(
            children: [
              SizedBox(
                width: 24,
                child: Text(
                  '${index + 1}',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: muted,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              const SizedBox(width: 6),
              TrackArtwork(
                size: 40,
                artworkUrl: meta.artworkUrl,
                borderRadius: 10,
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    if (meta.artist != null && meta.artist!.isNotEmpty)
                      Text(
                        meta.artist!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: muted,
                          fontSize: 11.5,
                        ),
                      ),
                  ],
                ),
              ),
              Icon(Icons.play_arrow_rounded, size: 20, color: muted),
            ],
          ),
        ),
      ),
    );
  }
}

class _QueueTogglePill extends StatelessWidget {
  const _QueueTogglePill({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final accent = theme.colorScheme.primary;
    return Material(
      color: active
          ? accent.withValues(alpha: isDark ? 0.2 : 0.12)
          : theme.colorScheme.onSurface.withValues(
              alpha: isDark ? 0.06 : 0.045,
            ),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: active
                  ? accent.withValues(alpha: 0.45)
                  : theme.colorScheme.outline.withValues(alpha: 0.28),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 17,
                color: active
                    ? accent
                    : theme.colorScheme.onSurface.withValues(alpha: 0.72),
              ),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: active
                        ? accent
                        : theme.colorScheme.onSurface.withValues(alpha: 0.8),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

extension on String {
  String ifEmpty(String fallback) => trim().isEmpty ? fallback : this;
}
