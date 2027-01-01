import 'dart:async';

import 'package:flutter/material.dart';

import '../models/drive_item.dart';
import '../services/format_utils.dart';
import '../state/drive_controller.dart';

Future<void> showSyncConflictReviewSheet(
  BuildContext context,
  DriveController controller,
) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 720),
    builder: (_) => SyncConflictReviewSheet(controller: controller),
  );
}

class SyncConflictReviewSheet extends StatelessWidget {
  const SyncConflictReviewSheet({super.key, required this.controller});

  final DriveController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final maxHeight = MediaQuery.sizeOf(context).height * 0.82;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final conflicts = controller.syncConflicts;
        return SafeArea(
          child: SizedBox(
            height: maxHeight,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
                  child: Row(
                    children: [
                      const Icon(Icons.sync_problem_rounded),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Review sync conflicts',
                          style: theme.textTheme.titleLarge,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Close',
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Text(
                    'Both devices changed these files independently. Choose a version, or keep both. Sync pauses until every conflict is resolved.',
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: conflicts.isEmpty
                      ? const Center(
                          child: Text('There are no sync conflicts to review.'),
                        )
                      : ListView(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                          children: [
                            for (final conflict in conflicts)
                              Card(
                                margin: const EdgeInsets.only(bottom: 12),
                                child: Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        conflict.localItem.name,
                                        style: theme.textTheme.titleMedium
                                            ?.copyWith(
                                              fontWeight: FontWeight.w700,
                                            ),
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        'This device · ${FormatUtils.formatDate(conflict.localItem.updatedAt)} · ${FormatUtils.formatBytes(conflict.localItem.size)}',
                                      ),
                                      const SizedBox(height: 3),
                                      Text(
                                        'Other device · ${FormatUtils.formatDate(conflict.remoteItem.updatedAt)} · ${FormatUtils.formatBytes(conflict.remoteItem.size)}',
                                      ),
                                      const SizedBox(height: 12),
                                      Wrap(
                                        alignment: WrapAlignment.end,
                                        spacing: 8,
                                        runSpacing: 4,
                                        children: [
                                          TextButton(
                                            onPressed: () => unawaited(
                                              controller.resolveSyncConflict(
                                                conflict,
                                                SyncConflictResolution
                                                    .keepLocal,
                                              ),
                                            ),
                                            child: const Text('Keep this copy'),
                                          ),
                                          TextButton(
                                            onPressed: () => unawaited(
                                              controller.resolveSyncConflict(
                                                conflict,
                                                SyncConflictResolution
                                                    .useRemote,
                                              ),
                                            ),
                                            child: const Text('Use other copy'),
                                          ),
                                          FilledButton.tonal(
                                            onPressed: () => unawaited(
                                              controller.resolveSyncConflict(
                                                conflict,
                                                SyncConflictResolution.keepBoth,
                                              ),
                                            ),
                                            child: const Text('Keep both'),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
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
