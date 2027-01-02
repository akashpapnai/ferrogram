import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/pending_upload.dart';
import '../models/transfer_task.dart';
import '../services/format_utils.dart';
import '../state/drive_controller.dart';
import '../widgets/empty_state.dart';

class TransfersSheet extends StatelessWidget {
  const TransfersSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<DriveController>();
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return ValueListenableBuilder<int>(
      valueListenable: controller.transfersTick,
      builder: (context, _, _) {
        final transfers = controller.transfers;
        final activeTasks = transfers.where((t) => t.isActive).toList()
          ..sort((a, b) {
            int rank(TransferStatus s) => switch (s) {
                  TransferStatus.running => 0,
                  TransferStatus.paused => 1,
                  TransferStatus.queued => 2,
                  _ => 3,
                };
            final byStatus = rank(a.status).compareTo(rank(b.status));
            if (byStatus != 0) return byStatus;
            if (a.status == TransferStatus.running) {
              // Float actively transferring files (highest speed, then progress) to top.
              final aMoving = a.bytesPerSecond > 0;
              final bMoving = b.bytesPerSecond > 0;
              if (aMoving != bMoving) return aMoving ? -1 : 1;
              if (aMoving && bMoving) {
                final bySpeed = b.bytesPerSecond.compareTo(a.bytesPerSecond);
                if (bySpeed != 0) return bySpeed;
              }
              return b.progress.compareTo(a.progress);
            }
            return 0;
          });
        final finishedTasks = transfers.where((t) => t.isFinished).toList();
        final pendingUploads = controller.pendingUploads;

        final totalActiveBytes =
            activeTasks.fold<int>(0, (sum, t) => sum + t.totalBytes);
        final doneActiveBytes =
            activeTasks.fold<int>(0, (sum, t) => sum + t.transferredBytes);
        final overallProgress = totalActiveBytes > 0
            ? (doneActiveBytes / totalActiveBytes).clamp(0.0, 1.0)
            : 0.0;
        final combinedSpeed = activeTasks
            .where((t) => t.status == TransferStatus.running)
            .fold<double>(0, (sum, t) => sum + t.bytesPerSecond);

        return SafeArea(
      child: DraggableScrollableSheet(
        initialChildSize: 0.56,
        minChildSize: 0.36,
        maxChildSize: 0.9,
        expand: false,
        builder: (context, scrollController) {
          return Column(
            children: [
              // Modern header
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 6, 14, 14),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary
                            .withValues(alpha: isDark ? 0.18 : 0.12),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        Icons.swap_vert_rounded,
                        color: theme.colorScheme.primary,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(
                                'Transfers',
                                style: theme.textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.4,
                                ),
                              ),
                              if (activeTasks.isNotEmpty) ...[
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: theme.colorScheme.primary
                                        .withValues(alpha: isDark ? 0.22 : 0.12),
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                  child: Text(
                                    '${activeTasks.length} active',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                      color: theme.colorScheme.primary,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          if (transfers.isNotEmpty)
                            Text(
                              activeTasks.isNotEmpty
                                  ? '${FormatUtils.formatBytes(doneActiveBytes)} of ${FormatUtils.formatBytes(totalActiveBytes)}'
                                      '${combinedSpeed > 0 ? ' · ${FormatUtils.formatSpeed(combinedSpeed)}' : ''}'
                                  : '${finishedTasks.length} ${finishedTasks.length == 1 ? 'transfer' : 'transfers'} completed',
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontSize: 12.5,
                                color: theme.colorScheme.onSurface
                                    .withValues(alpha: 0.6),
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (activeTasks.isNotEmpty) ...[
                      Material(
                        color: theme.colorScheme.onSurface
                            .withValues(alpha: isDark ? 0.08 : 0.05),
                        borderRadius: BorderRadius.circular(11),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(11),
                          onTap: activeTasks.any(
                            (t) =>
                                t.status == TransferStatus.running ||
                                t.status == TransferStatus.queued,
                          )
                              ? controller.pauseAllTransfers
                              : controller.resumeAllTransfers,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 7,
                            ),
                            child: Text(
                              activeTasks.any(
                                (t) =>
                                    t.status == TransferStatus.running ||
                                    t.status == TransferStatus.queued,
                              )
                                  ? 'Pause all'
                                  : 'Resume all',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: theme.colorScheme.onSurface
                                    .withValues(alpha: 0.85),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    if (finishedTasks.isNotEmpty) ...[
                      Material(
                        color: theme.colorScheme.onSurface
                            .withValues(alpha: isDark ? 0.08 : 0.05),
                        borderRadius: BorderRadius.circular(11),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(11),
                          onTap: controller.clearCompletedTransfers,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 7,
                            ),
                            child: Text(
                              'Clear done',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: theme.colorScheme.onSurface
                                    .withValues(alpha: 0.85),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Tooltip(
                      message: 'Close',
                      child: Material(
                        color: theme.colorScheme.onSurface
                            .withValues(alpha: isDark ? 0.08 : 0.06),
                        shape: const CircleBorder(),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: () => Navigator.pop(context),
                          child: const SizedBox(
                            width: 36,
                            height: 36,
                            child: Icon(Icons.close_rounded, size: 19),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (activeTasks.length > 1)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: LinearProgressIndicator(
                      value: overallProgress,
                      minHeight: 5,
                      backgroundColor: theme.colorScheme.primary
                          .withValues(alpha: isDark ? 0.16 : 0.12),
                    ),
                  ),
                ),
              const Divider(height: 1),
              Expanded(
                child: transfers.isEmpty && pendingUploads.isEmpty
                    ? const EmptyState(
                        icon: Icons.swap_vert_rounded,
                        title: 'No transfers yet',
                        subtitle:
                            'Upload or download files to track live progress here.',
                      )
                    : Builder(
                        builder: (context) {
                          // Build a flat virtualized item list so queues with
                          // 69–500+ transfers only instantiate visible cards.
                          final rows = <Object>[];
                          if (pendingUploads.isNotEmpty) {
                            rows.add('RESUMABLE UPLOADS');
                            rows.addAll(pendingUploads);
                          }
                          if (activeTasks.isNotEmpty) {
                            if (finishedTasks.isNotEmpty ||
                                pendingUploads.isNotEmpty) {
                              rows.add('IN PROGRESS');
                            }
                            rows.addAll(activeTasks);
                          }
                          if (finishedTasks.isNotEmpty) {
                            if (activeTasks.isNotEmpty ||
                                pendingUploads.isNotEmpty) {
                              rows.add('RECENT');
                            }
                            rows.addAll(finishedTasks);
                          }
                          return ListView.builder(
                            controller: scrollController,
                            addAutomaticKeepAlives: false,
                            padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
                            itemCount: rows.length,
                            itemBuilder: (_, index) {
                              final entry = rows[index];
                              if (entry is String) {
                                return Padding(
                                  padding: EdgeInsets.only(
                                    top: index == 0 ? 0 : 6,
                                  ),
                                  child: _sectionLabel(theme, entry),
                                );
                              }
                              if (entry is PendingUpload) {
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 10),
                                  child: _PendingUploadCard(pending: entry),
                                );
                              }
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: _TransferCard(
                                  task: entry as TransferTask,
                                ),
                              );
                            },
                          );
                        },
                      ),
              ),
            ],
          );
        },
      ),
    );
      },
    );
  }

  Widget _sectionLabel(ThemeData theme, String label) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          fontSize: 11,
          letterSpacing: 1.0,
          fontWeight: FontWeight.w700,
          color: theme.colorScheme.onSurface.withValues(alpha: 0.45),
        ),
      ),
    );
  }
}

class _PendingUploadCard extends StatelessWidget {
  const _PendingUploadCard({required this.pending});

  final PendingUpload pending;

  @override
  Widget build(BuildContext context) {
    final controller = context.read<DriveController>();
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final pct = (pending.progress * 100).round();

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(
          alpha: isDark ? 0.45 : 0.65,
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: theme.colorScheme.primary.withValues(alpha: 0.25),
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.cloud_upload_outlined,
            color: theme.colorScheme.primary,
            size: 22,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  pending.effectiveName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '${pending.completedChunks}/${pending.totalChunks} chunks saved ($pct%) · ${FormatUtils.formatBytes(pending.uploadedRawBytes)} / ${FormatUtils.formatBytes(pending.fileSize)}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.68),
                  ),
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: pending.progress,
                    minHeight: 4,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Tooltip(
            message: 'Resume upload',
            child: IconButton(
              icon: const Icon(Icons.play_arrow_rounded),
              color: theme.colorScheme.primary,
              onPressed: () => controller.resumePendingUpload(pending),
            ),
          ),
          Tooltip(
            message: 'Discard checkpoint',
            child: IconButton(
              icon: const Icon(Icons.delete_outline_rounded, size: 20),
              onPressed: () => controller.discardPendingUpload(pending),
            ),
          ),
        ],
      ),
    );
  }
}

class _TransferCard extends StatelessWidget {
  const _TransferCard({required this.task});

  final TransferTask task;

  @override
  Widget build(BuildContext context) {
    final controller = context.read<DriveController>();
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isUpload = task.direction == TransferDirection.upload;
    final isPaused = task.status == TransferStatus.paused;
    final isRunning = task.status == TransferStatus.running;
    final isDone = task.status == TransferStatus.completed;
    final isFailed = task.status == TransferStatus.failed;
    final isCancelled = task.status == TransferStatus.cancelled;

    final fileIcon = FormatUtils.iconForMime(
      null,
      isFolder: false,
      fileName: task.fileName,
    );
    final fileColor = FormatUtils.colorForMime(
      null,
      isFolder: false,
      fileName: task.fileName,
    );

    final statusColor = switch (task.status) {
      TransferStatus.completed => const Color(0xFF3FB950),
      TransferStatus.failed => const Color(0xFFF85149),
      TransferStatus.cancelled =>
        theme.colorScheme.onSurface.withValues(alpha: 0.45),
      TransferStatus.paused => const Color(0xFFE3A008),
      _ => isUpload ? theme.colorScheme.primary : theme.colorScheme.secondary,
    };

    final statusLabel = switch (task.status) {
      TransferStatus.completed => 'Done',
      TransferStatus.failed => 'Failed',
      TransferStatus.cancelled => 'Cancelled',
      TransferStatus.paused => 'Paused',
      TransferStatus.queued => 'Queued',
      TransferStatus.running =>
        (task.detail != null && task.detail!.isNotEmpty)
            ? task.detail!.replaceAll('…', '')
            : (isUpload ? 'Uploading' : 'Downloading'),
    };

    final barValue = isDone
        ? 1.0
        : ((isRunning && task.transferredBytes == 0 && task.totalBytes > 0)
            ? null
            : (isRunning || isPaused ? task.progress : 0.0));

    final speedText =
        isRunning ? FormatUtils.formatSpeed(task.bytesPerSecond) : '';
    final etaText = isRunning
        ? FormatUtils.formatEta(
            task.totalBytes - task.transferredBytes,
            task.bytesPerSecond,
          )
        : '';

    final cardBg = isDark ? const Color(0xFF161D2A) : Colors.white;
    final borderColor = task.isActive
        ? statusColor.withValues(alpha: isDark ? 0.36 : 0.28)
        : theme.colorScheme.outline.withValues(alpha: isDark ? 0.7 : 0.9);

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: borderColor, width: 1.1),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.22 : 0.04),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              // File icon with small direction indicator badge
              SizedBox(
                width: 44,
                height: 44,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: fileColor.withValues(alpha: isDark ? 0.16 : 0.12),
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(
                          color: fileColor.withValues(alpha: 0.24),
                        ),
                      ),
                      child: Icon(fileIcon, color: fileColor, size: 22),
                    ),
                    Positioned(
                      right: -2,
                      bottom: -2,
                      child: Container(
                        width: 19,
                        height: 19,
                        decoration: BoxDecoration(
                          color: statusColor,
                          shape: BoxShape.circle,
                          border: Border.all(color: cardBg, width: 2),
                        ),
                        child: Icon(
                          isDone
                              ? Icons.check_rounded
                              : isFailed
                                  ? Icons.priority_high_rounded
                                  : isCancelled
                                      ? Icons.close_rounded
                                      : (isUpload
                                          ? Icons.arrow_upward_rounded
                                          : Icons.arrow_downward_rounded),
                          size: 11,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      task.fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                      ),
                    ),
                    const SizedBox(height: 5),
                    if (task.error != null)
                      Text(
                        task.error!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: const Color(0xFFF85149),
                          fontSize: 12.5,
                        ),
                      )
                    else
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _metaChip(
                            label: statusLabel,
                            color: statusColor,
                            isDark: isDark,
                            tinted: true,
                          ),
                          _metaChip(
                            label:
                                '${FormatUtils.formatBytes(task.transferredBytes)} / ${FormatUtils.formatBytes(task.totalBytes)}',
                            color: theme.colorScheme.onSurface,
                            isDark: isDark,
                          ),
                          if (speedText.isNotEmpty)
                            _metaChip(
                              label: speedText,
                              color: theme.colorScheme.onSurface,
                              isDark: isDark,
                            ),
                          if (etaText.isNotEmpty)
                            _metaChip(
                              label: etaText,
                              color: statusColor,
                              isDark: isDark,
                            ),
                        ],
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              // Percentage pill + action controls
              if (task.isActive) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: isDark ? 0.18 : 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '${(task.progress * 100).toStringAsFixed(0)}%',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: statusColor,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                _circleAction(
                  tooltip: isPaused ? 'Resume' : 'Pause',
                  icon: isPaused
                      ? Icons.play_arrow_rounded
                      : Icons.pause_rounded,
                  fg: theme.colorScheme.onSurface,
                  bg: theme.colorScheme.onSurface
                      .withValues(alpha: isDark ? 0.1 : 0.06),
                  onTap: () {
                    if (isPaused) {
                      controller.resumeTransfer(task.id);
                    } else {
                      controller.pauseTransfer(task.id);
                    }
                  },
                ),
                const SizedBox(width: 6),
                _circleAction(
                  tooltip: 'Cancel',
                  icon: Icons.close_rounded,
                  fg: const Color(0xFFF85149),
                  bg: const Color(0xFFF85149)
                      .withValues(alpha: isDark ? 0.16 : 0.1),
                  onTap: () => controller.cancelTransfer(task.id),
                ),
              ] else if (isDone)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF3FB950)
                        .withValues(alpha: isDark ? 0.18 : 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.check_rounded,
                        size: 14,
                        color: Color(0xFF3FB950),
                      ),
                      SizedBox(width: 4),
                      Text(
                        '100%',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF3FB950),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          if (task.isActive || isDone) ...[
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: barValue,
                minHeight: 7,
                color: statusColor,
                backgroundColor:
                    statusColor.withValues(alpha: isDark ? 0.16 : 0.12),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _metaChip({
    required String label,
    required Color color,
    required bool isDark,
    bool tinted = false,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: tinted
            ? color.withValues(alpha: isDark ? 0.18 : 0.12)
            : color.withValues(alpha: isDark ? 0.08 : 0.05),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: tinted ? FontWeight.w700 : FontWeight.w500,
          color: tinted ? color : color.withValues(alpha: 0.72),
        ),
      ),
    );
  }

  Widget _circleAction({
    required String tooltip,
    required IconData icon,
    required Color fg,
    required Color bg,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: bg,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 34,
            height: 34,
            child: Icon(icon, size: 18, color: fg),
          ),
        ),
      ),
    );
  }
}
