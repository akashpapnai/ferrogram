import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/drive_item.dart';
import '../state/drive_controller.dart';
import 'media_viewer_screen.dart';

enum _MediaTimelineFilter { all, photos, videos }

class MediaTimelineScreen extends StatefulWidget {
  const MediaTimelineScreen({super.key, required this.onOpenMedia});

  final void Function(List<DriveItem> items, int index) onOpenMedia;

  @override
  State<MediaTimelineScreen> createState() => _MediaTimelineScreenState();
}

class _MediaTimelineScreenState extends State<MediaTimelineScreen> {
  static const int _pageSize = 120;

  final ScrollController _scrollCtrl = ScrollController();
  final Set<String> _selectedIds = <String>{};
  Future<List<DriveItem>>? _itemsFuture;
  _MediaTimelineFilter _filter = _MediaTimelineFilter.all;
  int _visibleLimit = _pageSize;

  bool get _selectionMode => _selectedIds.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _itemsFuture ??= context.read<DriveController>().loadGalleryItems();
  }

  @override
  void dispose() {
    _scrollCtrl
      ..removeListener(_onScroll)
      ..dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    if (pos.pixels >= pos.maxScrollExtent - 400) {
      setState(() => _visibleLimit += _pageSize);
    }
  }

  List<DriveItem> _applyFilter(List<DriveItem> all) {
    return switch (_filter) {
      _MediaTimelineFilter.all => all,
      _MediaTimelineFilter.photos =>
        all.where((i) => !MediaViewerScreen.isVideo(i)).toList(),
      _MediaTimelineFilter.videos =>
        all.where(MediaViewerScreen.isVideo).toList(),
    };
  }

  void _toggleSelection(String id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
      } else {
        _selectedIds.add(id);
      }
    });
  }

  void _clearSelection() {
    if (_selectedIds.isEmpty) return;
    setState(_selectedIds.clear);
  }

  Future<void> _deleteSelected(
    DriveController controller,
    List<DriveItem> allItems,
  ) async {
    final chosen = allItems.where((i) => _selectedIds.contains(i.id)).toList();
    if (chosen.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          chosen.length == 1
              ? 'Move "${chosen.first.name}" to Trash?'
              : 'Move ${chosen.length} items to Trash?',
        ),
        content: const Text('You can restore these items anytime from Trash.'),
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
    if (confirmed != true || !mounted) return;
    await controller.moveItemsToTrash(chosen);
    if (!mounted) return;
    setState(() {
      _selectedIds.clear();
      _itemsFuture = controller.loadGalleryItems();
    });
  }

  Future<void> _refresh(DriveController controller) async {
    setState(() {
      _selectedIds.clear();
      _visibleLimit = _pageSize;
      _itemsFuture = controller.loadGalleryItems();
    });
    await _itemsFuture;
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<DriveController>();
    final columns = MediaQuery.sizeOf(context).width >= 700 ? 5 : 3;

    return FutureBuilder<List<DriveItem>>(
      future: _itemsFuture,
      builder: (context, snapshot) {
        final allItems = snapshot.data ?? const <DriveItem>[];
        final filtered = _applyFilter(allItems);
        final visibleItems = filtered.length > _visibleLimit
            ? filtered.sublist(0, _visibleLimit)
            : filtered;
        final hasMore = filtered.length > visibleItems.length;

        final groupedItems = <DateTime, List<DriveItem>>{};
        for (final item in visibleItems) {
          final date = item.createdAt.toLocal();
          final day = DateTime(date.year, date.month, date.day);
          groupedItems.putIfAbsent(day, () => []).add(item);
        }
        final dates = groupedItems.keys.toList()
          ..sort((a, b) => b.compareTo(a));

        return Scaffold(
          appBar: _selectionMode
              ? AppBar(
                  leading: IconButton(
                    tooltip: 'Clear selection',
                    icon: const Icon(Icons.close_rounded),
                    onPressed: _clearSelection,
                  ),
                  title: Text('${_selectedIds.length} selected'),
                  actions: [
                    IconButton(
                      tooltip: 'Select all',
                      icon: Icon(
                        _selectedIds.length == filtered.length &&
                                filtered.isNotEmpty
                            ? Icons.deselect_rounded
                            : Icons.select_all_rounded,
                      ),
                      onPressed: filtered.isEmpty
                          ? null
                          : () {
                              setState(() {
                                if (_selectedIds.length == filtered.length) {
                                  _selectedIds.clear();
                                } else {
                                  _selectedIds
                                    ..clear()
                                    ..addAll(filtered.map((e) => e.id));
                                }
                              });
                            },
                    ),
                    IconButton(
                      tooltip: 'Move to Trash',
                      icon: const Icon(Icons.delete_outline_rounded),
                      onPressed: controller.busy
                          ? null
                          : () => _deleteSelected(controller, allItems),
                    ),
                  ],
                )
              : AppBar(title: const Text('Photos & videos')),
          body: Column(
            children: [
              if (snapshot.hasData && allItems.isNotEmpty)
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Row(
                    children: [
                      _filterChip(
                        label: 'All (${allItems.length})',
                        selected: _filter == _MediaTimelineFilter.all,
                        onSelected: () => setState(() {
                          _filter = _MediaTimelineFilter.all;
                          _visibleLimit = _pageSize;
                          _selectedIds.clear();
                        }),
                      ),
                      const SizedBox(width: 8),
                      _filterChip(
                        label: 'Photos',
                        icon: Icons.image_outlined,
                        selected: _filter == _MediaTimelineFilter.photos,
                        onSelected: () => setState(() {
                          _filter = _MediaTimelineFilter.photos;
                          _visibleLimit = _pageSize;
                          _selectedIds.clear();
                        }),
                      ),
                      const SizedBox(width: 8),
                      _filterChip(
                        label: 'Videos',
                        icon: Icons.videocam_outlined,
                        selected: _filter == _MediaTimelineFilter.videos,
                        onSelected: () => setState(() {
                          _filter = _MediaTimelineFilter.videos;
                          _visibleLimit = _pageSize;
                          _selectedIds.clear();
                        }),
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: snapshot.hasError
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            'Could not load photos and videos: ${snapshot.error}',
                          ),
                        ),
                      )
                    : !snapshot.hasData
                    ? const Center(child: CircularProgressIndicator())
                    : filtered.isEmpty
                    ? Center(
                        child: Text(
                          switch (_filter) {
                            _MediaTimelineFilter.all =>
                              'Photos and videos will appear here after syncing.',
                            _MediaTimelineFilter.photos =>
                              'No photos found yet.',
                            _MediaTimelineFilter.videos =>
                              'No videos found yet.',
                          },
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: () => _refresh(controller),
                        child: CustomScrollView(
                          controller: _scrollCtrl,
                          slivers: [
                            for (final date in dates) ...[
                              SliverPadding(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  16,
                                  16,
                                  8,
                                ),
                                sliver: SliverToBoxAdapter(
                                  child: Text(
                                    DateFormat.yMMMMd().format(date),
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium
                                        ?.copyWith(fontWeight: FontWeight.w700),
                                  ),
                                ),
                              ),
                              SliverPadding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                ),
                                sliver: SliverGrid(
                                  delegate: SliverChildBuilderDelegate((
                                    context,
                                    index,
                                  ) {
                                    final item = groupedItems[date]![index];
                                    final isSelected = _selectedIds.contains(
                                      item.id,
                                    );
                                    return _MediaTimelineTile(
                                      item: item,
                                      selected: isSelected,
                                      selectionMode: _selectionMode,
                                      onTap: () {
                                        if (_selectionMode) {
                                          _toggleSelection(item.id);
                                        } else {
                                          widget.onOpenMedia(
                                            filtered,
                                            filtered.indexOf(item),
                                          );
                                        }
                                      },
                                      onLongPress: () {
                                        HapticFeedback.selectionClick();
                                        _toggleSelection(item.id);
                                      },
                                    );
                                  }, childCount: groupedItems[date]!.length),
                                  gridDelegate:
                                      SliverGridDelegateWithFixedCrossAxisCount(
                                        crossAxisCount: columns,
                                        mainAxisSpacing: 4,
                                        crossAxisSpacing: 4,
                                      ),
                                ),
                              ),
                            ],
                            if (hasMore)
                              SliverPadding(
                                padding: const EdgeInsets.all(16),
                                sliver: SliverToBoxAdapter(
                                  child: Center(
                                    child: OutlinedButton(
                                      onPressed: () => setState(
                                        () => _visibleLimit += _pageSize,
                                      ),
                                      child: Text(
                                        'Load more (${filtered.length - visibleItems.length} remaining)',
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            const SliverPadding(
                              padding: EdgeInsets.only(bottom: 24),
                            ),
                          ],
                        ),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _filterChip({
    required String label,
    IconData? icon,
    required bool selected,
    required VoidCallback onSelected,
  }) {
    return FilterChip(
      selected: selected,
      avatar: icon != null ? Icon(icon, size: 17) : null,
      label: Text(label),
      onSelected: (_) => onSelected(),
    );
  }
}

class _MediaTimelineTile extends StatelessWidget {
  const _MediaTimelineTile({
    required this.item,
    required this.selected,
    required this.selectionMode,
    required this.onTap,
    required this.onLongPress,
  });

  final DriveItem item;
  final bool selected;
  final bool selectionMode;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<DriveController>();
    final theme = Theme.of(context);
    final thumbnail = controller.getCachedThumbnail(item);
    if (thumbnail == null && !controller.isThumbnailChecked(item)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) {
          controller.ensureThumbnail(item, allowOffscreenFolder: true);
        }
      });
    }

    final fallback = Center(
      child: Icon(
        MediaViewerScreen.isVideo(item)
            ? Icons.videocam_rounded
            : Icons.image_rounded,
        size: 36,
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );

    return Semantics(
      button: true,
      selected: selected,
      label: item.name,
      child: Material(
        color: theme.colorScheme.surfaceContainerHighest,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (thumbnail != null)
                Image.file(
                  thumbnail,
                  fit: BoxFit.cover,
                  cacheWidth: 400,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => fallback,
                )
              else
                fallback,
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
              if (selected)
                Container(
                  color: theme.colorScheme.primary.withValues(alpha: 0.28),
                ),
              if (selectionMode || selected)
                Positioned(
                  top: 6,
                  left: 6,
                  child: Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      color: selected
                          ? theme.colorScheme.primary
                          : Colors.black45,
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 1.8),
                    ),
                    child: selected
                        ? const Icon(
                            Icons.check_rounded,
                            size: 16,
                            color: Colors.white,
                          )
                        : null,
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
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: Colors.white,
                      ),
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
