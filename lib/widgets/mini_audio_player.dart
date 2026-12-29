import 'package:flutter/material.dart';

import '../services/audio_playback_service.dart';

/// Sleek bottom mini-player docked above the screen edge whenever an audio
/// track or folder playlist is active in [AudioPlaybackService].
class MiniAudioPlayer extends StatelessWidget {
  const MiniAudioPlayer({
    super.key,
    required this.service,
  });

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
                            fontWeight:
                                isCurrent ? FontWeight.w700 : FontWeight.w500,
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

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: service,
      builder: (context, _) {
        final item = service.currentItem;
        if (item == null) return const SizedBox.shrink();

        final theme = Theme.of(context);
        final isDark = theme.brightness == Brightness.dark;
        final maxMs = service.duration.inMilliseconds > 0
            ? service.duration.inMilliseconds.toDouble()
            : 1.0;
        final progress = (service.position.inMilliseconds / maxMs).clamp(0.0, 1.0);

        return Material(
          color: theme.colorScheme.surface,
          elevation: 8,
          child: Container(
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(
                  color: theme.dividerColor.withValues(alpha: isDark ? 0.28 : 0.16),
                ),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                LinearProgressIndicator(
                  value: service.isLoading ? null : progress,
                  minHeight: 2.5,
                  backgroundColor:
                      theme.colorScheme.primary.withValues(alpha: 0.12),
                ),
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: Row(
                    children: [
                      Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primary
                              .withValues(alpha: isDark ? 0.2 : 0.12),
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
                          onTap: () => _showQueueSheet(context),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 2,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  item.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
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
                      IconButton(
                        tooltip: 'Previous',
                        icon: const Icon(Icons.skip_previous_rounded),
                        iconSize: 22,
                        visualDensity: VisualDensity.compact,
                        onPressed: service.hasPrevious ? service.previous : null,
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
                      IconButton(
                        tooltip: 'Next',
                        icon: const Icon(Icons.skip_next_rounded),
                        iconSize: 22,
                        visualDensity: VisualDensity.compact,
                        onPressed: service.hasNext ? service.next : null,
                      ),
                      IconButton(
                        tooltip: 'Playlist queue',
                        icon: const Icon(Icons.queue_music_rounded),
                        iconSize: 20,
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _showQueueSheet(context),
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
