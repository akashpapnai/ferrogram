import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/storage_breakdown.dart';
import '../services/format_utils.dart';
import '../state/drive_controller.dart';
import '../widgets/empty_state.dart';

class StorageScreen extends StatefulWidget {
  const StorageScreen({super.key});

  @override
  State<StorageScreen> createState() => _StorageScreenState();
}

class _StorageScreenState extends State<StorageScreen> {
  StorageCategory? _selected;

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<DriveController>();
    final breakdown = controller.storageBreakdown;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Storage breakdown')),
      body: breakdown.totalFiles == 0
          ? const EmptyState(
              icon: Icons.pie_chart_outline_rounded,
              title: 'No files yet',
              subtitle:
                  'Upload files to see how much space each category uses.',
            )
          : LayoutBuilder(
              builder: (context, constraints) {
                final isWide = constraints.maxWidth >= 880;
                final horizontalPadding =
                    constraints.maxWidth >= 600 ? 28.0 : 16.0;

                final chartCard = _buildChartCard(breakdown, theme);
                final categoriesCard = _buildCategoriesCard(breakdown, theme);
                final largestCard = _buildLargestFilesCard(breakdown, theme);
                final duplicatesCard =
                    _buildDuplicatesCard(controller, breakdown, theme);

                return SingleChildScrollView(
                  padding: EdgeInsets.symmetric(
                    horizontal: horizontalPadding,
                    vertical: 20,
                  ),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: isWide ? 1080 : 720,
                      ),
                      child: isWide
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  flex: 5,
                                  child: chartCard,
                                ),
                                const SizedBox(width: 24),
                                Expanded(
                                  flex: 6,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      categoriesCard,
                                      const SizedBox(height: 24),
                                      largestCard,
                                      if (duplicatesCard != null) ...[
                                        const SizedBox(height: 24),
                                        duplicatesCard,
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                chartCard,
                                const SizedBox(height: 20),
                                categoriesCard,
                                const SizedBox(height: 20),
                                largestCard,
                                if (duplicatesCard != null) ...[
                                  const SizedBox(height: 20),
                                  duplicatesCard,
                                ],
                              ],
                            ),
                    ),
                  ),
                );
              },
            ),
    );
  }

  Widget _buildChartCard(StorageBreakdown breakdown, ThemeData theme) {
    final active = _selected == null
        ? null
        : breakdown.categories
            .where((c) => c.category == _selected)
            .firstOrNull;

    final centerValue = active != null
        ? FormatUtils.formatBytes(active.bytes)
        : FormatUtils.formatBytes(breakdown.totalBytes);
    final centerTitle = active != null ? active.category.label : 'Total used';
    final centerSub = active != null
        ? '${(active.fractionOf(breakdown.totalBytes) * 100).toStringAsFixed(1)}% · ${active.fileCount} ${active.fileCount == 1 ? 'file' : 'files'}'
        : '${breakdown.totalFiles} ${breakdown.totalFiles == 1 ? 'file' : 'files'}';

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            SizedBox(
              width: 260,
              height: 260,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  CustomPaint(
                    size: const Size.square(260),
                    painter: _DonutChartPainter(
                      categories: breakdown.categories,
                      totalBytes: breakdown.totalBytes,
                      selected: _selected,
                      trackColor: theme.colorScheme.outline.withValues(
                        alpha: 0.25,
                      ),
                    ),
                  ),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        centerTitle,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurface
                              .withValues(alpha: 0.65),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        centerValue,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                          color: active?.category.color,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        centerSub,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurface
                              .withValues(alpha: 0.6),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            // Slim stacked overview bar across all categories.
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                height: 12,
                child: Row(
                  children: [
                    for (final entry in breakdown.categories)
                      if (entry.bytes > 0)
                        Expanded(
                          flex: math.max(1, (entry.fractionOf(breakdown.totalBytes) * 1000).round()),
                          child: Container(
                            color: _selected == null || _selected == entry.category
                                ? entry.category.color
                                : entry.category.color.withValues(alpha: 0.25),
                          ),
                        ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              _selected == null
                  ? 'Tap a category to inspect its share'
                  : 'Tap again to show total usage',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCategoriesCard(StorageBreakdown breakdown, ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionLabel(theme, 'BY CATEGORY'),
        Card(
          child: Column(
            children: [
              for (var i = 0; i < breakdown.categories.length; i++) ...[
                if (i > 0) const Divider(height: 1),
                _buildCategoryRow(breakdown.categories[i], breakdown.totalBytes, theme),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildCategoryRow(
    CategoryUsage usage,
    int totalBytes,
    ThemeData theme,
  ) {
    final pct = usage.fractionOf(totalBytes);
    final isSelected = _selected == usage.category;
    final color = usage.category.color;

    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => setState(() {
        _selected = isSelected ? null : usage.category;
      }),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: isSelected ? color.withValues(alpha: 0.10) : null,
        ),
        child: Column(
          children: [
            Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Icon(usage.category.icon, color: color, size: 22),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        usage.category.label,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        '${usage.fileCount} ${usage.fileCount == 1 ? 'file' : 'files'}',
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      FormatUtils.formatBytes(usage.bytes),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      '${(pct * 100).toStringAsFixed(1)}%',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: color,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: pct,
                minHeight: 7,
                backgroundColor: color.withValues(alpha: 0.14),
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLargestFilesCard(StorageBreakdown breakdown, ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionLabel(theme, 'LARGEST FILES'),
        Card(
          child: Column(
            children: [
              for (var i = 0; i < breakdown.largestFiles.length; i++) ...[
                if (i > 0) const Divider(height: 1),
                Builder(
                  builder: (context) {
                    final file = breakdown.largestFiles[i];
                    final cat = StorageCategory.classify(
                      mimeType: file.mimeType,
                      fileName: file.name,
                    );
                    return ListTile(
                      leading: Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: cat.color.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(11),
                        ),
                        child: Icon(cat.icon, color: cat.color, size: 22),
                      ),
                      title: Text(
                        file.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(cat.label),
                      trailing: Text(
                        FormatUtils.formatBytes(file.size),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    );
                  },
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget? _buildDuplicatesCard(
    DriveController controller,
    StorageBreakdown breakdown,
    ThemeData theme,
  ) {
    final groups = breakdown.duplicateGroups;
    if (groups.isEmpty) return null;

    final dupCount = breakdown.duplicateFileCount;
    final reclaimable = FormatUtils.formatBytes(
      breakdown.reclaimableDuplicateBytes,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionLabel(theme, 'DUPLICATE FILES (SHA-256)'),
        Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 12, 12),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: Colors.amber.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(11),
                      ),
                      child: const Icon(
                        Icons.copy_all_rounded,
                        color: Colors.amber,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '$dupCount duplicate ${dupCount == 1 ? 'file' : 'files'}',
                            style: theme.textTheme.bodyLarge?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            '$reclaimable reclaimable across ${groups.length} ${groups.length == 1 ? 'group' : 'groups'}',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: controller.busy
                          ? null
                          : () async {
                              final confirmed = await showDialog<bool>(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: const Text('Move duplicate copies to Trash?'),
                                  content: Text(
                                    'Keeps the oldest copy in each group and moves $dupCount duplicate ${dupCount == 1 ? 'file' : 'files'} to Trash.',
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () => Navigator.pop(ctx, false),
                                      child: const Text('Cancel'),
                                    ),
                                    FilledButton(
                                      onPressed: () => Navigator.pop(ctx, true),
                                      child: const Text('Move to Trash'),
                                    ),
                                  ],
                                ),
                              );
                              if (confirmed == true && mounted) {
                                await controller.trashDuplicateExtras();
                              }
                            },
                      icon: const Icon(Icons.cleaning_services_outlined, size: 18),
                      label: const Text('Clean up'),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              for (var i = 0; i < groups.take(8).length; i++) ...[
                if (i > 0) const Divider(height: 1),
                ListTile(
                  dense: true,
                  title: Text(
                    groups[i].files.map((f) => f.name).join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    '${groups[i].files.length} copies · ${FormatUtils.formatBytes(groups[i].fileSize)} each',
                  ),
                  trailing: Text(
                    FormatUtils.formatBytes(groups[i].reclaimableBytes),
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: Colors.amber,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _sectionLabel(ThemeData theme, String label) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          letterSpacing: 1.0,
          fontWeight: FontWeight.w700,
          color: theme.colorScheme.onSurface.withValues(alpha: 0.55),
        ),
      ),
    );
  }
}

class _DonutChartPainter extends CustomPainter {
  _DonutChartPainter({
    required this.categories,
    required this.totalBytes,
    required this.selected,
    required this.trackColor,
  });

  final List<CategoryUsage> categories;
  final int totalBytes;
  final StorageCategory? selected;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    const strokeWidth = 28.0;
    final radius = (size.shortestSide - strokeWidth) / 2 - 4;
    final rect = Rect.fromCircle(center: center, radius: radius);

    final trackPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..color = trackColor;
    canvas.drawCircle(center, radius, trackPaint);

    if (totalBytes <= 0 || categories.isEmpty) return;

    final gap = categories.length > 1 ? 0.035 : 0.0;
    var startAngle = -math.pi / 2;

    for (final entry in categories) {
      if (entry.bytes <= 0) continue;
      final fullSweep = entry.fractionOf(totalBytes) * 2 * math.pi;
      final sweep = math.max(0.02, fullSweep - gap);
      final isSelected = selected == entry.category;
      final isDimmed = selected != null && !isSelected;

      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = isSelected ? strokeWidth + 6 : strokeWidth
        ..strokeCap = StrokeCap.butt
        ..color = isDimmed
            ? entry.category.color.withValues(alpha: 0.25)
            : entry.category.color;

      canvas.drawArc(rect, startAngle + gap / 2, sweep, false, paint);
      startAngle += fullSweep;
    }
  }

  @override
  bool shouldRepaint(covariant _DonutChartPainter oldDelegate) {
    return oldDelegate.totalBytes != totalBytes ||
        oldDelegate.selected != selected ||
        oldDelegate.trackColor != trackColor ||
        oldDelegate.categories != categories;
  }
}
