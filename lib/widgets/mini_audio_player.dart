import 'package:flutter/material.dart';

import '../services/audio_playback_service.dart';

/// Sleek bottom mini-player docked above the screen edge whenever an audio
/// track or folder playlist is active in [AudioPlaybackService].
class MiniAudioPlayer extends StatelessWidget {
  const MiniAudioPlayer({super.key, required this.service});

  final AudioPlaybackService service;

  String _fmt(Duration d) {
    final total = d.inSeconds;
    final m = (total ~/ 60).toString();
    final s = (total % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  void _showQueueSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => AnimatedBuilder(
        animation: service,
        builder: (context, _) {
          final theme = Theme.of(context);
          return SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
                  child: Row(
                    children: [
                      const Icon(Icons.queue_music_rounded),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Up Next (${service.queue.length})',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Shuffle',
                        icon: Icon(
                          Icons.shuffle_rounded,
                          color: service.shuffle
                              ? theme.colorScheme.primary
                              : null,
                        ),
                        onPressed: service.toggleShuffle,
                      ),
                      IconButton(
                        tooltip: 'Repeat: ${service.repeatMode.name}',
                        icon: Icon(
                          service.repeatMode == AudioRepeatMode.one
                              ? Icons.repeat_one_rounded
                              : Icons.repeat_rounded,
                          color: service.repeatMode != AudioRepeatMode.off
                              ? theme.colorScheme.primary
                              : null,
                        ),
                        onPressed: service.cycleRepeatMode,
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: service.queue.length,
                    itemBuilder: (_, index) {
                      final item = service.queue[index];
                      final isCurrent = index == service.currentIndex;
                      return ListTile(
                        leading: Icon(
                          isCurrent
                              ? (service.isPlaying
                                    ? Icons.equalizer_rounded
                                    : Icons.pause_circle_outline_rounded)
                              : Icons.music_note_rounded,
                          color: isCurrent ? theme.colorScheme.primary : null,
                        ),
                        title: Text(
                          item.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: isCurrent
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: isCurrent ? theme.colorScheme.primary : null,
                          ),
                        ),
                        onTap: () => service.skipToIndex(index),
                      );
                    },
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _showExpandedPlayer(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => AnimatedBuilder(
        animation: service,
        builder: (context, _) {
          final item = service.currentItem;
          if (item == null) return const SizedBox.shrink();

          final theme = Theme.of(context);
          final maxMs = service.duration.inMilliseconds > 0
              ? service.duration.inMilliseconds.toDouble()
              : 1.0;
          final progress = (service.position.inMilliseconds / maxMs).clamp(
            0.0,
            1.0,
          );
          final artSize = (MediaQuery.sizeOf(context).width - 72)
              .clamp(0.0, 260.0)
              .toDouble();

          return FractionallySizedBox(
            heightFactor: 0.94,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
              child: Column(
                children: [
                  Row(
                    children: [
                      const Icon(Icons.graphic_eq_rounded),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: Text(
                          'Now playing',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Minimize player',
                        onPressed: () => Navigator.of(sheetContext).pop(),
                        icon: const Icon(Icons.keyboard_arrow_down_rounded),
                      ),
                    ],
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      child: Column(
                        children: [
                          const SizedBox(height: 12),
                          Container(
                            width: artSize,
                            height: artSize,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  theme.colorScheme.primary.withValues(
                                    alpha: 0.8,
                                  ),
                                  theme.colorScheme.tertiary.withValues(
                                    alpha: 0.55,
                                  ),
                                ],
                              ),
                              borderRadius: BorderRadius.circular(24),
                            ),
                            child: Icon(
                              Icons.music_note_rounded,
                              size: artSize * 0.34,
                              color: Colors.white.withValues(alpha: 0.9),
                            ),
                          ),
                          const SizedBox(height: 24),
                          Text(
                            item.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            service.queue.length > 1
                                ? 'Track ${service.currentIndex + 1} of ${service.queue.length}'
                                : 'Now playing',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurface.withValues(
                                alpha: 0.65,
                              ),
                            ),
                          ),
                          const SizedBox(height: 18),
                          Slider(
                            value: progress,
                            onChanged: service.duration > Duration.zero
                                ? (value) => service.seekTo(
                                    Duration(
                                      milliseconds: (maxMs * value).round(),
                                    ),
                                  )
                                : null,
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(_fmt(service.position)),
                                Text(_fmt(service.duration)),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              IconButton(
                                tooltip: 'Shuffle',
                                color: service.shuffle
                                    ? theme.colorScheme.primary
                                    : null,
                                onPressed: service.toggleShuffle,
                                icon: const Icon(Icons.shuffle_rounded),
                              ),
                              IconButton(
                                tooltip: 'Previous',
                                iconSize: 34,
                                onPressed: service.hasPrevious
                                    ? service.previous
                                    : null,
                                icon: const Icon(Icons.skip_previous_rounded),
                              ),
                              const SizedBox(width: 12),
                              FilledButton(
                                style: FilledButton.styleFrom(
                                  shape: const CircleBorder(),
                                  padding: const EdgeInsets.all(18),
                                ),
                                onPressed: service.togglePlayPause,
                                child: Icon(
                                  service.isPlaying
                                      ? Icons.pause_rounded
                                      : Icons.play_arrow_rounded,
                                  size: 32,
                                ),
                              ),
                              const SizedBox(width: 12),
                              IconButton(
                                tooltip: 'Next',
                                iconSize: 34,
                                onPressed: service.hasNext
                                    ? service.next
                                    : null,
                                icon: const Icon(Icons.skip_next_rounded),
                              ),
                              IconButton(
                                tooltip: 'Repeat: ${service.repeatMode.name}',
                                color: service.repeatMode != AudioRepeatMode.off
                                    ? theme.colorScheme.primary
                                    : null,
                                onPressed: service.cycleRepeatMode,
                                icon: Icon(
                                  service.repeatMode == AudioRepeatMode.one
                                      ? Icons.repeat_one_rounded
                                      : Icons.repeat_rounded,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                            onPressed: () => _showQueueSheet(sheetContext),
                            icon: const Icon(Icons.queue_music_rounded),
                            label: Text('Up next (${service.queue.length})'),
                          ),
                          if (service.error != null) ...[
                            const SizedBox(height: 12),
                            Text(
                              service.error!,
                              textAlign: TextAlign.center,
                              style: TextStyle(color: theme.colorScheme.error),
                            ),
                          ],
                          const SizedBox(height: 16),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: service,
      builder: (context, _) {
        final item = service.currentItem;
        if (item == null) return const SizedBox.shrink();

        final theme = Theme.of(context);
        final isDark = theme.brightness == Brightness.dark;
        final compact = MediaQuery.of(context).size.width < 560;
        final maxMs = service.duration.inMilliseconds > 0
            ? service.duration.inMilliseconds.toDouble()
            : 1.0;
        final progress = (service.position.inMilliseconds / maxMs).clamp(
          0.0,
          1.0,
        );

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
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (service.isLoading)
                  LinearProgressIndicator(
                    minHeight: 2.5,
                    backgroundColor: theme.colorScheme.primary.withValues(
                      alpha: 0.12,
                    ),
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
                      activeTrackColor: theme.colorScheme.primary,
                      inactiveTrackColor: theme.colorScheme.primary.withValues(
                        alpha: 0.16,
                      ),
                      thumbColor: theme.colorScheme.primary,
                    ),
                    child: Slider(
                      value: progress,
                      semanticFormatterCallback: (value) {
                        final position = Duration(
                          milliseconds:
                              (service.duration.inMilliseconds * value).round(),
                        );
                        return '${_fmt(position)} of ${_fmt(service.duration)}';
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
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primary.withValues(
                            alpha: isDark ? 0.2 : 0.12,
                          ),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(
                          Icons.music_note_rounded,
                          color: theme.colorScheme.primary,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: () => _showExpandedPlayer(context),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 2,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        item.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.bodyMedium
                                            ?.copyWith(
                                              fontWeight: FontWeight.w600,
                                            ),
                                      ),
                                    ),
                                    Icon(
                                      Icons.open_in_full_rounded,
                                      size: 13,
                                      color: theme.colorScheme.onSurface
                                          .withValues(alpha: 0.55),
                                    ),
                                  ],
                                ),
                                Text(
                                  service.error ??
                                      '${_fmt(service.position)} / ${_fmt(service.duration)}'
                                          '${service.queue.length > 1 ? ' · ${service.currentIndex + 1}/${service.queue.length}' : ''}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    fontSize: 11.5,
                                    color: service.error != null
                                        ? theme.colorScheme.error
                                        : theme.colorScheme.onSurface
                                              .withValues(alpha: 0.62),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (!compact)
                        IconButton(
                          tooltip: 'Previous',
                          icon: const Icon(Icons.skip_previous_rounded),
                          iconSize: 22,
                          visualDensity: VisualDensity.compact,
                          onPressed: service.hasPrevious
                              ? service.previous
                              : null,
                        ),
                      IconButton(
                        tooltip: service.isPlaying ? 'Pause' : 'Play',
                        icon: Icon(
                          service.isPlaying
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                        ),
                        iconSize: 26,
                        visualDensity: VisualDensity.compact,
                        onPressed: service.togglePlayPause,
                      ),
                      if (!compact)
                        IconButton(
                          tooltip: 'Next',
                          icon: const Icon(Icons.skip_next_rounded),
                          iconSize: 22,
                          visualDensity: VisualDensity.compact,
                          onPressed: service.hasNext ? service.next : null,
                        ),
                      if (!compact)
                        IconButton(
                          tooltip: 'Playlist queue',
                          icon: const Icon(Icons.queue_music_rounded),
                          iconSize: 20,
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
                              case 'expand':
                                _showExpandedPlayer(context);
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
                              value: 'expand',
                              child: Text('Expand player'),
                            ),
                            const PopupMenuItem(
                              value: 'queue',
                              child: Text('Up next'),
                            ),
                          ],
                          child: const Padding(
                            padding: EdgeInsets.all(10),
                            child: Icon(Icons.more_vert_rounded),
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
