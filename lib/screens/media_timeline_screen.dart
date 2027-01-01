import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/drive_item.dart';
import '../state/drive_controller.dart';
import 'media_viewer_screen.dart';

class MediaTimelineScreen extends StatefulWidget {
  const MediaTimelineScreen({super.key, required this.onOpenMedia});

  final void Function(List<DriveItem> items, int index) onOpenMedia;

  @override
  State<MediaTimelineScreen> createState() => _MediaTimelineScreenState();
}

class _MediaTimelineScreenState extends State<MediaTimelineScreen> {
  Future<List<DriveItem>>? _itemsFuture;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _itemsFuture ??= context.read<DriveController>().loadGalleryItems();
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<DriveController>();
    final columns = MediaQuery.sizeOf(context).width >= 700 ? 5 : 3;
    return Scaffold(
      appBar: AppBar(title: const Text('Photos & videos')),
      body: FutureBuilder<List<DriveItem>>(
        future: _itemsFuture,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  'Could not load photos and videos: ${snapshot.error}',
                ),
              ),
            );
          }
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final items = snapshot.data!;
          if (items.isEmpty) {
            return const Center(
              child: Text('Photos and videos will appear here after syncing.'),
            );
          }

          final groupedItems = <DateTime, List<DriveItem>>{};
          for (final item in items) {
            final date = item.createdAt.toLocal();
            final day = DateTime(date.year, date.month, date.day);
            groupedItems.putIfAbsent(day, () => []).add(item);
          }
          final dates = groupedItems.keys.toList()
            ..sort((a, b) => b.compareTo(a));

          return RefreshIndicator(
            onRefresh: () async {
              setState(() {
                _itemsFuture = controller.loadGalleryItems();
              });
              await _itemsFuture;
            },
            child: CustomScrollView(
              slivers: [
                for (final date in dates) ...[
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
                    sliver: SliverToBoxAdapter(
                      child: Text(
                        DateFormat.yMMMMd().format(date),
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    sliver: SliverGrid(
                      delegate: SliverChildBuilderDelegate((context, index) {
                        final group = groupedItems[date]!;
                        final item = group[index];
                        return _MediaTimelineTile(
                          item: item,
                          onTap: () =>
                              widget.onOpenMedia(items, items.indexOf(item)),
                        );
                      }, childCount: groupedItems[date]!.length),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: columns,
                        mainAxisSpacing: 4,
                        crossAxisSpacing: 4,
                      ),
                    ),
                  ),
                ],
                const SliverPadding(padding: EdgeInsets.only(bottom: 24)),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _MediaTimelineTile extends StatelessWidget {
  const _MediaTimelineTile({required this.item, required this.onTap});

  final DriveItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<DriveController>();
    final thumbnail = controller.getCachedThumbnail(item);
    if (thumbnail == null && !controller.isThumbnailChecked(item)) {
      controller.ensureThumbnail(item, allowOffscreenFolder: true);
    }

    return Semantics(
      button: true,
      label: item.name,
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: InkWell(
          onTap: onTap,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (thumbnail != null && thumbnail.existsSync())
                Image.file(thumbnail, fit: BoxFit.cover)
              else
                Center(
                  child: Icon(
                    MediaViewerScreen.isVideo(item)
                        ? Icons.videocam_rounded
                        : Icons.image_rounded,
                    size: 36,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              if (MediaViewerScreen.isVideo(item))
                const Align(
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.play_circle_fill_rounded,
                    color: Colors.white,
                    size: 42,
                    shadows: [Shadow(blurRadius: 5, color: Colors.black54)],
                  ),
                ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: DecoratedBox(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Colors.black54],
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(6, 14, 6, 5),
                    child: Text(
                      item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall
                          ?.copyWith(color: Colors.white),
                    ),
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
