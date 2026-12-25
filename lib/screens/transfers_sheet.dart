import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/transfer_task.dart';
import '../services/format_utils.dart';
import '../state/drive_controller.dart';
import '../widgets/empty_state.dart';

class TransfersSheet extends StatelessWidget {
  const TransfersSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<DriveController>();
    final transfers = controller.transfers;
    final theme = Theme.of(context);

    return SafeArea(
      child: DraggableScrollableSheet(
        initialChildSize: 0.55,
        minChildSize: 0.35,
        maxChildSize: 0.9,
        expand: false,
        builder: (context, scrollController) {
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 12, 10),
                child: Row(
                  children: [
                    Text(
                      'Transfers',
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    if (transfers.any((t) => t.isFinished))
                      TextButton(
                        onPressed: controller.clearCompletedTransfers,
                        child: const Text('Clear finished'),
                      ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: transfers.isEmpty
                    ? const EmptyState(
                        icon: Icons.swap_vert_rounded,
                        title: 'No transfers yet',
                        subtitle:
                            'Upload or download files to track live progress here.',
                      )
                    : ListView.separated(
                        controller: scrollController,
                        padding: const EdgeInsets.all(16),
                        itemCount: transfers.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 10),
                        itemBuilder: (context, index) {
                          final task = transfers[index];
                          final isUpload =
                              task.direction == TransferDirection.upload;
                          final statusColor = switch (task.status) {
                            TransferStatus.completed => const Color(0xFF3FB950),
                            TransferStatus.failed => Colors.redAccent,
                            TransferStatus.cancelled =>
                              theme.colorScheme.onSurface.withValues(alpha: 0.5),
                            TransferStatus.paused => Colors.amber,
                            _ => theme.colorScheme.primary,
                          };
                          final barValue = switch (task.status) {
                            TransferStatus.completed => 1.0,
                            TransferStatus.running ||
                            TransferStatus.paused =>
                              task.progress,
                            _ => 0.0,
                          };

                          return Card(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Container(
                                        width: 36,
                                        height: 36,
                                        decoration: BoxDecoration(
                                          color: statusColor.withValues(
                                            alpha: 0.15,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            11,
                                          ),
                                        ),
                                        child: Icon(
                                          isUpload
                                              ? Icons.upload_rounded
                                              : Icons.download_rounded,
                                          size: 20,
                                          color: statusColor,
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          task.fileName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      Text(
                                        '${(task.progress * 100).toStringAsFixed(0)}%',
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                          color: statusColor,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      if (task.isActive) ...[
                                        const SizedBox(width: 4),
                                        IconButton(
                                          tooltip: task.status ==
                                                  TransferStatus.paused
                                              ? 'Resume'
                                              : 'Pause',
                                          icon: Icon(
                                            task.status == TransferStatus.paused
                                                ? Icons.play_arrow_rounded
                                                : Icons.pause_rounded,
                                            size: 24,
                                          ),
                                          onPressed: () {
                                            if (task.status ==
                                                TransferStatus.paused) {
                                              controller
                                                  .resumeTransfer(task.id);
                                            } else {
                                              controller.pauseTransfer(task.id);
                                            }
                                          },
                                        ),
                                        IconButton(
                                          tooltip: 'Cancel',
                                          icon: const Icon(
                                            Icons.close_rounded,
                                            size: 22,
                                            color: Colors.redAccent,
                                          ),
                                          onPressed: () =>
                                              controller.cancelTransfer(task.id),
                                        ),
                                      ] else
                                        const SizedBox(width: 6),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: LinearProgressIndicator(
                                      value: barValue,
                                      minHeight: 6,
                                      borderRadius: BorderRadius.circular(4),
                                      color: statusColor,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: Builder(
                                      builder: (context) {
                                        if (task.error != null) {
                                          return Text(
                                            task.error!,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
                                              color: Colors.redAccent,
                                            ),
                                          );
                                        }
                                        final speedText =
                                            task.status == TransferStatus.running
                                                ? FormatUtils.formatSpeed(
                                                    task.bytesPerSecond,
                                                  )
                                                : '';
                                        final etaText =
                                            task.status == TransferStatus.running
                                                ? FormatUtils.formatEta(
                                                    task.totalBytes -
                                                        task.transferredBytes,
                                                    task.bytesPerSecond,
                                                  )
                                                : '';
                                        final parts = [
                                          task.detail ?? task.status.name,
                                          '${FormatUtils.formatBytes(task.transferredBytes)} / ${FormatUtils.formatBytes(task.totalBytes)}',
                                          if (speedText.isNotEmpty) speedText,
                                          if (etaText.isNotEmpty) etaText,
                                        ];
                                        return Text(
                                          parts.join(' · '),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                            color: theme.colorScheme.onSurface
                                                .withValues(alpha: 0.65),
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}
