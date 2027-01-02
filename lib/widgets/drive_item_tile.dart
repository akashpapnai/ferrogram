import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/drive_item.dart';
import '../models/storage_breakdown.dart';
import '../screens/markdown_editor_screen.dart';
import '../services/docx_codec.dart';
import '../services/format_utils.dart';
import '../services/pptx_codec.dart';
import '../services/text_preview_service.dart';
import '../services/xlsx_codec.dart';
import '../services/zip_service.dart';
import 'context_menu.dart';

enum DriveItemAction {
  open,
  openWith,
  select,
  download,
  downloadAsZip,
  toggleStar,
  toggleOffline,
  editTags,
  setFolderColor,
  toggleVault,
  versionHistory,
  rename,
  move,
  details,
  delete,
  restore,
  deleteForever,
}

Color? parseFolderColorHex(String? hex) {
  if (hex == null || hex.isEmpty) return null;
  final clean = hex.startsWith('#') ? hex.substring(1) : hex;
  if (clean.length != 6) return null;
  final val = int.tryParse(clean, radix: 16);
  if (val == null) return null;
  return Color(0xFF000000 | val);
}

Future<void> showDriveItemContextMenu({
  required BuildContext context,
  required Offset globalPosition,
  required DriveItem item,
  required void Function(DriveItemAction action) onAction,
  bool inTrash = false,
  bool showSelect = true,
}) async {
  final icon = FormatUtils.iconForMime(
    item.mimeType,
    isFolder: item.isFolder,
    fileName: item.name,
  );
  final iconColor = FormatUtils.colorForMime(
    item.mimeType,
    isFolder: item.isFolder,
    fileName: item.name,
    folderColor: Theme.of(context).colorScheme.primary,
  );
  final cat = StorageCategory.classify(
    mimeType: item.mimeType,
    fileName: item.name,
  );
  final lowerName = item.name.toLowerCase();
  final lowerMime = (item.mimeType ?? '').toLowerCase();
  final isWordDoc = item.isFile &&
      DocxCodec.isDocxMimeOrName(mimeType: item.mimeType, fileName: item.name);
  final isExcelDoc = item.isFile &&
      XlsxCodec.isSpreadsheetMimeOrName(
        mimeType: item.mimeType,
        fileName: item.name,
      );
  final isPowerPointDoc = item.isFile &&
      PptxCodec.isPptxMimeOrName(mimeType: item.mimeType, fileName: item.name);
  final isMarkdownDoc = item.isFile &&
      MarkdownEditorScreen.isMarkdownMimeOrName(
        mimeType: item.mimeType,
        fileName: item.name,
      );
  final isOfficeEditable =
      isWordDoc || isExcelDoc || isPowerPointDoc || isMarkdownDoc;
  final isPdf = item.isFile &&
      (lowerMime == 'application/pdf' || lowerName.endsWith('.pdf'));
  final isZip = item.isFile &&
      ZipService.isZipFile(mimeType: item.mimeType, fileName: item.name);
  final isTextCode = item.isFile &&
      TextPreviewService.isTextOrCode(
        mimeType: item.mimeType,
        fileName: item.name,
      );
  final canPreview = item.isFile &&
      (isPdf ||
          isZip ||
          isTextCode ||
          cat == StorageCategory.images ||
          cat == StorageCategory.videos ||
          cat == StorageCategory.audio);

  final selected = await showFerroContextMenu<DriveItemAction>(
    context: context,
    globalPosition: globalPosition,
    header: item.name,
    headerIcon: icon,
    headerIconColor: iconColor,
    entries: inTrash
        ? [
            if (showSelect)
              const FerroMenuEntry(
                value: DriveItemAction.select,
                icon: Icons.check_circle_outline_rounded,
                label: 'Select',
              ),
            const FerroMenuEntry(
              value: DriveItemAction.restore,
              icon: Icons.restore_from_trash_rounded,
              label: 'Restore',
            ),
            const FerroMenuEntry(
              value: DriveItemAction.details,
              icon: Icons.info_outline_rounded,
              label: 'Details',
            ),
            const FerroMenuEntry(
              value: DriveItemAction.deleteForever,
              icon: Icons.delete_forever_outlined,
              label: 'Delete forever',
              destructive: true,
              dividerBefore: true,
            ),
          ]
        : [
            if (item.isFolder)
              const FerroMenuEntry(
                value: DriveItemAction.open,
                icon: Icons.folder_open_rounded,
                label: 'Open',
              ),
            if (isOfficeEditable)
              const FerroMenuEntry(
                value: DriveItemAction.open,
                icon: Icons.edit_document,
                label: 'Open & edit',
              ),
            if (canPreview)
              const FerroMenuEntry(
                value: DriveItemAction.open,
                icon: Icons.visibility_outlined,
                label: 'Preview',
              ),
            if (showSelect)
              const FerroMenuEntry(
                value: DriveItemAction.select,
                icon: Icons.check_circle_outline_rounded,
                label: 'Select',
              ),
            if (item.isFolder)
              const FerroMenuEntry(
                value: DriveItemAction.downloadAsZip,
                icon: Icons.folder_zip_outlined,
                label: 'Download as ZIP',
              ),
            if (item.isFile)
              FerroMenuEntry(
                value: DriveItemAction.openWith,
                icon: Platform.isAndroid
                    ? Icons.share_outlined
                    : Icons.open_in_new_rounded,
                label: Platform.isAndroid ? 'Share…' : 'Open with…',
              ),
            if (item.isFile)
              const FerroMenuEntry(
                value: DriveItemAction.download,
                icon: Icons.download_rounded,
                label: 'Download',
              ),
            FerroMenuEntry(
              value: DriveItemAction.editTags,
              icon: Icons.label_outline_rounded,
              label: item.tags.isEmpty ? 'Add tags…' : 'Tags (${item.tags.length})…',
            ),
            if (item.isFolder)
              const FerroMenuEntry(
                value: DriveItemAction.setFolderColor,
                icon: Icons.palette_outlined,
                label: 'Folder color…',
              ),
            if (item.isFolder)
              const FerroMenuEntry(
                value: DriveItemAction.toggleVault,
                icon: Icons.lock_outline_rounded,
                label: 'Vault lock…',
              ),
            FerroMenuEntry(
              value: DriveItemAction.toggleStar,
              icon: item.starred
                  ? Icons.star_rounded
                  : Icons.star_outline_rounded,
              iconColor: item.starred ? const Color(0xFFF5B301) : null,
              label: item.starred ? 'Remove from Starred' : 'Add to Starred',
            ),
            if (item.isFile)
              FerroMenuEntry(
                value: DriveItemAction.toggleOffline,
                icon: item.pinnedOffline
                    ? Icons.offline_pin_rounded
                    : Icons.offline_pin_outlined,
                iconColor: item.pinnedOffline ? const Color(0xFF2AB7A9) : null,
                label: item.pinnedOffline
                    ? 'Remove offline copy'
                    : 'Make available offline',
              ),
            if (item.isFile && item.revisions.isNotEmpty)
              FerroMenuEntry(
                value: DriveItemAction.versionHistory,
                icon: Icons.history_rounded,
                label: 'Version history (${item.revisions.length})',
              ),
            const FerroMenuEntry(
              value: DriveItemAction.rename,
              icon: Icons.edit_outlined,
              label: 'Rename',
            ),
            const FerroMenuEntry(
              value: DriveItemAction.move,
              icon: Icons.drive_file_move_outlined,
              label: 'Move',
            ),
            const FerroMenuEntry(
              value: DriveItemAction.details,
              icon: Icons.info_outline_rounded,
              label: 'Details',
            ),
            const FerroMenuEntry(
              value: DriveItemAction.delete,
              icon: Icons.delete_outline_rounded,
              label: 'Move to Trash',
              destructive: true,
              dividerBefore: true,
            ),
          ],
  );

  if (selected != null && context.mounted) {
    onAction(selected);
  }
}

class DriveItemTile extends StatefulWidget {
  const DriveItemTile({
    super.key,
    required this.item,
    required this.gridMode,
    required this.onTap,
    required this.onAction,
    this.inTrash = false,
    this.thumbnailFile,
    this.selected = false,
    this.selectionMode = false,
    this.onToggleSelect,
    this.onLongPress,
    this.onSecondaryTap,
    this.enableInternalDrag = false,
    this.dragItemsBuilder,
    this.onDropItems,
    this.onInternalDragChanged,
    this.searchSnippet,
  });

  final DriveItem item;
  final bool gridMode;
  final VoidCallback onTap;
  final void Function(DriveItemAction action) onAction;
  final bool inTrash;
  final File? thumbnailFile;
  final bool selected;
  final bool selectionMode;
  final VoidCallback? onToggleSelect;
  final VoidCallback? onLongPress;
  final void Function(Offset globalPosition)? onSecondaryTap;
  final bool enableInternalDrag;
  final List<DriveItem> Function()? dragItemsBuilder;
  final void Function(List<DriveItem> items)? onDropItems;
  final void Function(bool active)? onInternalDragChanged;
  final String? searchSnippet;

  @override
  State<DriveItemTile> createState() => _DriveItemTileState();
}

class _DriveItemTileState extends State<DriveItemTile> {
  bool _hovered = false;
  bool _dragMoved = false;
  Offset? _dragStartPosition;
  static const double _dragSelectThreshold = 18.0;

  bool get _canDragInternally => widget.enableInternalDrag && !widget.inTrash;

  bool get _canAcceptInternalDrop =>
      widget.item.isFolder && !widget.inTrash && widget.onDropItems != null;

  List<DriveItem> _resolveDragPayload() {
    final builder = widget.dragItemsBuilder;
    if (builder != null) {
      final list = builder();
      if (list.isNotEmpty) return list;
    }
    return [widget.item];
  }

  Widget _buildDragFeedback(
    BuildContext context,
    List<DriveItem> payload,
    IconData icon,
    Color iconColor,
  ) {
    final theme = Theme.of(context);
    final label = payload.length == 1
        ? payload.first.name
        : '${payload.length} items';
    return Material(
      color: Colors.transparent,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 240),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface.withValues(alpha: 0.96),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: theme.colorScheme.primary,
            width: 1.6,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.28),
              blurRadius: 16,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: iconColor, size: 22),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _wrapDragAndDrop({
    required BuildContext context,
    required Widget Function(bool isDropTarget) builder,
    required IconData icon,
    required Color iconColor,
  }) {
    Widget wrapDraggable(Widget child) {
      if (!_canDragInternally) return child;
      final payload = _resolveDragPayload();
      return Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (e) {
          _dragStartPosition = e.position;
          _dragMoved = false;
        },
        onPointerMove: (e) {
          final start = _dragStartPosition;
          if (!_dragMoved &&
              start != null &&
              (e.position - start).distance > _dragSelectThreshold) {
            _dragMoved = true;
          }
        },
        child: LongPressDraggable<List<DriveItem>>(
          data: payload,
          dragAnchorStrategy: pointerDragAnchorStrategy,
          onDragStarted: () {
            HapticFeedback.mediumImpact();
            widget.onInternalDragChanged?.call(true);
          },
          onDragEnd: (details) {
            widget.onInternalDragChanged?.call(false);
            final shouldToggleSelect = !details.wasAccepted && !_dragMoved;
            _dragStartPosition = null;
            _dragMoved = false;
            if (shouldToggleSelect) {
              widget.onLongPress?.call();
            }
          },
          feedback: Transform.translate(
            offset: const Offset(-24, -56),
            child: _buildDragFeedback(context, payload, icon, iconColor),
          ),
          childWhenDragging: Opacity(
            opacity: 0.38,
            child: child,
          ),
          child: child,
        ),
      );
    }

    if (!_canAcceptInternalDrop) {
      return wrapDraggable(builder(false));
    }

    return DragTarget<List<DriveItem>>(
      onWillAcceptWithDetails: (details) {
        final data = details.data;
        if (data.isEmpty) return false;
        if (data.any((d) => d.id == widget.item.id)) return false;
        if (data.every((d) => d.parentId == widget.item.id)) return false;
        return true;
      },
      onAcceptWithDetails: (details) {
        widget.onDropItems?.call(details.data);
      },
      builder: (context, candidateData, _) {
        final isDropTarget = candidateData.isNotEmpty;
        return wrapDraggable(builder(isDropTarget));
      },
    );
  }

  bool get _isVideo =>
      widget.item.isFile &&
      StorageCategory.classify(
            mimeType: widget.item.mimeType,
            fileName: widget.item.name,
          ) ==
          StorageCategory.videos;

  bool get _isPdf =>
      widget.item.isFile &&
      ((widget.item.mimeType ?? '').toLowerCase() == 'application/pdf' ||
          widget.item.name.toLowerCase().endsWith('.pdf'));

  Widget _buildSnippetText(ThemeData theme, String snippet) {
    final baseStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurface.withValues(alpha: 0.72),
      fontStyle: FontStyle.italic,
      height: 1.25,
    );
    final matchStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.primary,
      backgroundColor: theme.colorScheme.primary.withValues(alpha: 0.14),
      fontWeight: FontWeight.w700,
      fontStyle: FontStyle.normal,
      height: 1.25,
    );
    final spans = <InlineSpan>[];
    var cursor = 0;
    while (cursor < snippet.length) {
      final start = snippet.indexOf('«', cursor);
      if (start < 0) {
        spans.add(TextSpan(text: snippet.substring(cursor), style: baseStyle));
        break;
      }
      if (start > cursor) {
        spans.add(
          TextSpan(text: snippet.substring(cursor, start), style: baseStyle),
        );
      }
      final end = snippet.indexOf('»', start + 1);
      if (end < 0) {
        spans.add(TextSpan(text: snippet.substring(start), style: baseStyle));
        break;
      }
      spans.add(
        TextSpan(text: snippet.substring(start + 1, end), style: matchStyle),
      );
      cursor = end + 1;
    }
    return Text.rich(
      TextSpan(children: spans),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }

  Widget _checkCircle(BuildContext context, {bool overImage = false}) {
    final theme = Theme.of(context);
    final selected = widget.selected;
    final bg = selected
        ? theme.colorScheme.primary
        : (overImage
            ? Colors.black.withValues(alpha: 0.45)
            : theme.colorScheme.surface.withValues(alpha: 0.92));
    final border = selected
        ? theme.colorScheme.primary
        : (overImage
            ? Colors.white.withValues(alpha: 0.85)
            : theme.colorScheme.onSurface.withValues(alpha: 0.35));

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onToggleSelect,
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: 24,
          height: 24,
          decoration: BoxDecoration(
            color: bg,
            shape: BoxShape.circle,
            border: Border.all(color: border, width: 1.8),
            boxShadow: overImage
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.28),
                      blurRadius: 6,
                    ),
                  ]
                : const [],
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
    );
  }

  Widget _menuButton(BuildContext context, {bool overImage = false}) {
    final fg = overImage
        ? Colors.white
        : Theme.of(context)
            .colorScheme
            .onSurface
            .withValues(alpha: _hovered ? 0.9 : 0.6);

    return Builder(
      builder: (btnContext) => IconButton(
        icon: Icon(Icons.more_vert_rounded, size: 21, color: fg),
        tooltip: 'More actions',
        style: overImage
            ? IconButton.styleFrom(
                backgroundColor: Colors.black.withValues(alpha: 0.48),
                minimumSize: const Size(34, 34),
                padding: EdgeInsets.zero,
              )
            : null,
        onPressed: () {
          final obj = btnContext.findRenderObject();
          if (obj is! RenderBox || !obj.hasSize || !obj.attached) return;
          final origin = obj.localToGlobal(
            Offset(obj.size.width * 0.4, obj.size.height * 0.85),
          );
          showDriveItemContextMenu(
            context: context,
            globalPosition: origin,
            item: widget.item,
            onAction: widget.onAction,
            inTrash: widget.inTrash,
          );
        },
      ),
    );
  }

  void _onRightClick(BuildContext context, TapUpDetails details) {
    if (widget.onSecondaryTap != null) {
      widget.onSecondaryTap!(details.globalPosition);
      return;
    }
    showDriveItemContextMenu(
      context: context,
      globalPosition: details.globalPosition,
      item: widget.item,
      onAction: widget.onAction,
      inTrash: widget.inTrash,
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final icon = FormatUtils.iconForMime(
      item.mimeType,
      isFolder: item.isFolder,
      fileName: item.name,
    );
    final customFolderColor =
        item.isFolder ? parseFolderColorHex(item.colorHex) : null;
    final iconColor = customFolderColor ??
        FormatUtils.colorForMime(
          item.mimeType,
          isFolder: item.isFolder,
          fileName: item.name,
          folderColor: theme.colorScheme.primary,
        );
    final thumb = widget.thumbnailFile;
    final selected = widget.selected;
    final showCheckbox =
        selected || widget.selectionMode || (_hovered && widget.onToggleSelect != null);

    final borderColor = selected
        ? theme.colorScheme.primary
        : (_hovered
            ? theme.colorScheme.primary.withValues(alpha: 0.48)
            : theme.colorScheme.outline);
    final cardBg = selected
        ? Color.alphaBlend(
            theme.colorScheme.primary.withValues(alpha: isDark ? 0.16 : 0.08),
            theme.colorScheme.surface,
          )
        : (_hovered
            ? (isDark ? const Color(0xFF19202D) : const Color(0xFFFDFDFE))
            : theme.colorScheme.surface);

    if (widget.gridMode) {
      return _wrapDragAndDrop(
        context: context,
        icon: icon,
        iconColor: iconColor,
        builder: (isDropTarget) {
          final effectiveBorderColor = isDropTarget
              ? theme.colorScheme.primary
              : borderColor;
          final effectiveCardBg = isDropTarget
              ? Color.alphaBlend(
                  theme.colorScheme.primary.withValues(
                    alpha: isDark ? 0.28 : 0.14,
                  ),
                  theme.colorScheme.surface,
                )
              : cardBg;
          return MouseRegion(
            onEnter: (_) => setState(() => _hovered = true),
            onExit: (_) => setState(() => _hovered = false),
            child: GestureDetector(
              onSecondaryTapUp: (details) => _onRightClick(context, details),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                decoration: BoxDecoration(
                  color: effectiveCardBg,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: effectiveBorderColor,
                    width: isDropTarget ? 2.2 : (selected ? 1.8 : 1),
                  ),
                  boxShadow: _hovered || selected || isDropTarget
                      ? [
                          BoxShadow(
                            color: selected || isDropTarget
                                ? theme.colorScheme.primary.withValues(
                                    alpha: isDropTarget ? 0.34 : 0.2,
                                  )
                                : Colors.black.withValues(
                                    alpha: isDark ? 0.35 : 0.08,
                                  ),
                            blurRadius: 18,
                            offset: const Offset(0, 6),
                          ),
                        ]
                      : const [],
                ),
                clipBehavior: Clip.antiAlias,
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: widget.onTap,
                    onLongPress: _canDragInternally ? null : widget.onLongPress,
                    child: thumb != null
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                Image.file(
                                  thumb,
                                  fit: BoxFit.cover,
                                  alignment: _isPdf
                                      ? Alignment.topCenter
                                      : Alignment.center,
                                  cacheWidth: 400,
                                  gaplessPlayback: true,
                                  errorBuilder: (_, _, _) => Container(
                                    color: iconColor.withValues(alpha: 0.14),
                                    child: Icon(
                                      icon,
                                      color: iconColor,
                                      size: 36,
                                    ),
                                  ),
                                ),
                                if (selected)
                                  Container(
                                    color: theme.colorScheme.primary
                                        .withValues(alpha: 0.18),
                                  ),
                                if (_isPdf)
                                  Positioned(
                                    bottom: 8,
                                    left: 8,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFD93838),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: const Text(
                                        'PDF',
                                        style: TextStyle(
                                          color: Colors.white,
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: 0.4,
                                        ),
                                      ),
                                    ),
                                  ),
                                if (_isVideo)
                                  Center(
                                    child: Container(
                                      width: 44,
                                      height: 44,
                                      decoration: BoxDecoration(
                                        color:
                                            Colors.black.withValues(alpha: 0.56),
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: Colors.white
                                              .withValues(alpha: 0.45),
                                        ),
                                      ),
                                      child: const Icon(
                                        Icons.play_arrow_rounded,
                                        color: Colors.white,
                                        size: 26,
                                      ),
                                    ),
                                  ),
                                if (showCheckbox)
                                  Positioned(
                                    top: 4,
                                    left: 4,
                                    child:
                                        _checkCircle(context, overImage: true),
                                  ),
                                if (!widget.selectionMode)
                                  Positioned(
                                    top: 6,
                                    right: 6,
                                    child: _menuButton(context, overImage: true),
                                  ),
                                if (item.starred || item.pinnedOffline || item.encrypted)
                                  Positioned(
                                    bottom: 8,
                                    right: 8,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (item.starred)
                                          Container(
                                            margin: const EdgeInsets.only(left: 4),
                                            padding: const EdgeInsets.all(4.5),
                                            decoration: BoxDecoration(
                                              color: Colors.black
                                                  .withValues(alpha: 0.58),
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                            ),
                                            child: const Icon(
                                              Icons.star_rounded,
                                              size: 14,
                                              color: Color(0xFFF5B301),
                                            ),
                                          ),
                                        if (item.pinnedOffline)
                                          Container(
                                            margin: const EdgeInsets.only(left: 4),
                                            padding: const EdgeInsets.all(4.5),
                                            decoration: BoxDecoration(
                                              color: Colors.black
                                                  .withValues(alpha: 0.58),
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                            ),
                                            child: const Icon(
                                              Icons.offline_pin_rounded,
                                              size: 14,
                                              color: Color(0xFF2AB7A9),
                                            ),
                                          ),
                                        if (item.encrypted)
                                          Container(
                                            margin: const EdgeInsets.only(left: 4),
                                            padding: const EdgeInsets.all(4.5),
                                            decoration: BoxDecoration(
                                              color: Colors.black
                                                  .withValues(alpha: 0.58),
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                            ),
                                            child: Icon(
                                              Icons.lock_rounded,
                                              size: 14,
                                              color: theme.colorScheme.secondary,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '${FormatUtils.formatBytes(item.size)} · ${FormatUtils.formatDate(item.updatedAt)}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    fontSize: 12.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      )
                    : Padding(
                        padding: const EdgeInsets.fromLTRB(16, 14, 6, 14),
                        child: LayoutBuilder(
                          builder: (context, cardConstraints) {
                            final maxH = cardConstraints.maxHeight;
                            final isCompactH = maxH.isFinite && maxH < 158;
                            final iconBoxSize = (maxH.isFinite && maxH < 140)
                                ? 40.0
                                : 48.0;
                            final showTags =
                                item.tags.isNotEmpty &&
                                (!maxH.isFinite || maxH >= 100);
                            final titleLines =
                                (isCompactH && showTags) ||
                                    (maxH.isFinite && maxH < 118)
                                ? 1
                                : 2;
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      width: iconBoxSize,
                                      height: iconBoxSize,
                                      decoration: BoxDecoration(
                                        color: iconColor.withValues(
                                          alpha: 0.14,
                                        ),
                                        borderRadius: BorderRadius.circular(14),
                                        border: Border.all(
                                          color: iconColor.withValues(
                                            alpha: 0.22,
                                          ),
                                        ),
                                      ),
                                      child: Icon(
                                        icon,
                                        color: iconColor,
                                        size: iconBoxSize * 0.54,
                                      ),
                                    ),
                                Expanded(
                                  child: Align(
                                    alignment: Alignment.centerRight,
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment: Alignment.centerRight,
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          if (item.starred)
                                            const Padding(
                                              padding:
                                                  EdgeInsets.only(right: 2),
                                              child: Tooltip(
                                                message: 'Starred',
                                                child: Icon(
                                                  Icons.star_rounded,
                                                  size: 18,
                                                  color: Color(0xFFF5B301),
                                                ),
                                              ),
                                            ),
                                          if (item.pinnedOffline)
                                            const Padding(
                                              padding:
                                                  EdgeInsets.only(right: 2),
                                              child: Tooltip(
                                                message: 'Available offline',
                                                child: Icon(
                                                  Icons.offline_pin_rounded,
                                                  size: 17,
                                                  color: Color(0xFF2AB7A9),
                                                ),
                                              ),
                                            ),
                                          if (item.encrypted)
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                right: 2,
                                              ),
                                              child: Tooltip(
                                                message:
                                                    'AES-256-GCM encrypted',
                                                child: Icon(
                                                  Icons.lock_rounded,
                                                  size: 17,
                                                  color: theme
                                                      .colorScheme.secondary,
                                                ),
                                              ),
                                            ),
                                          if (widget.selectionMode ||
                                              (selected &&
                                                  !widget.selectionMode))
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                right: 4,
                                              ),
                                              child: _checkCircle(context),
                                            )
                                          else ...[
                                            if (_hovered &&
                                                widget.onToggleSelect != null)
                                              _checkCircle(context),
                                            _menuButton(context),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                                const Spacer(),
                                Padding(
                                  padding: const EdgeInsets.only(right: 10),
                                  child: Text(
                                    item.name,
                                    maxLines: titleLines,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      fontWeight: FontWeight.w600,
                                      height: 1.25,
                                    ),
                                  ),
                                ),
                                SizedBox(height: isCompactH ? 4 : 6),
                                Padding(
                                  padding: const EdgeInsets.only(right: 10),
                                  child: Text(
                                    item.isFolder
                                        ? 'Folder'
                                        : '${FormatUtils.formatBytes(item.size)} · ${FormatUtils.formatDate(item.updatedAt)}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall,
                                  ),
                                ),
                                if (showTags) ...[
                                  SizedBox(height: isCompactH ? 4 : 5),
                                  Padding(
                                    padding: const EdgeInsets.only(right: 10),
                                    child: _tagChipsRow(
                                      theme,
                                      item.tags,
                                      maxVisible: isCompactH ? 1 : 2,
                                      singleLine: isCompactH,
                                    ),
                                  ),
                                ],
                              ],
                            );
                          },
                        ),
                      ),
              ),
            ),
          ),
        ),
      );
        },
      );
    }

    Widget leadingWidget;
    if (selected) {
      leadingWidget = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onToggleSelect,
        child: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: theme.colorScheme.primary,
            shape: BoxShape.circle,
          ),
          child: const Icon(
            Icons.check_rounded,
            color: Colors.white,
            size: 24,
          ),
        ),
      );
    } else if (widget.selectionMode) {
      leadingWidget = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onToggleSelect,
        child: Container(
          width: 44,
          height: 44,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.35),
              width: 2,
            ),
          ),
        ),
      );
    } else {
      final baseIcon = thumb != null
          ? ClipRRect(
              borderRadius: BorderRadius.circular(11),
              child: SizedBox(
                width: 44,
                height: 44,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Image.file(
                      thumb,
                      fit: BoxFit.cover,
                      alignment: _isPdf ? Alignment.topCenter : Alignment.center,
                      cacheWidth: 128,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) => Container(
                        color: iconColor.withValues(alpha: 0.14),
                        child: Icon(icon, color: iconColor, size: 22),
                      ),
                    ),
                    if (_isVideo)
                      Container(
                        color: Colors.black.withValues(alpha: 0.32),
                        child: const Icon(
                          Icons.play_arrow_rounded,
                          color: Colors.white,
                          size: 22,
                        ),
                      ),
                  ],
                ),
              ),
            )
          : Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: iconColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: iconColor.withValues(alpha: 0.22),
                ),
              ),
              child: Icon(icon, color: iconColor, size: 22),
            );

      leadingWidget = _hovered && widget.onToggleSelect != null
          ? GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onToggleSelect,
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(child: _checkCircle(context)),
              ),
            )
          : baseIcon;
    }

    return _wrapDragAndDrop(
      context: context,
      icon: icon,
      iconColor: iconColor,
      builder: (isDropTarget) {
        final effectiveBorderColor = isDropTarget
            ? theme.colorScheme.primary
            : borderColor;
        final effectiveCardBg = isDropTarget
            ? Color.alphaBlend(
                theme.colorScheme.primary.withValues(
                  alpha: isDark ? 0.28 : 0.14,
                ),
                theme.colorScheme.surface,
              )
            : cardBg;
        return MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            onSecondaryTapUp: (details) => _onRightClick(context, details),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              margin: const EdgeInsets.symmetric(vertical: 4),
              decoration: BoxDecoration(
                color: effectiveCardBg,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: effectiveBorderColor,
                  width: isDropTarget ? 2.2 : (selected ? 1.8 : 1),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Material(
                color: Colors.transparent,
                child: ListTile(
                  onTap: widget.onTap,
                  onLongPress: _canDragInternally ? null : widget.onLongPress,
                  contentPadding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
                  leading: leadingWidget,
                  title: Row(
                    children: [
                      Flexible(
                        child: Text(
                          item.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                          ),
                        ),
                      ),
                      if (item.starred) ...[
                        const SizedBox(width: 6),
                        const Tooltip(
                          message: 'Starred',
                          child: Icon(
                            Icons.star_rounded,
                            size: 17,
                            color: Color(0xFFF5B301),
                          ),
                        ),
                      ],
                      if (item.pinnedOffline) ...[
                        const SizedBox(width: 6),
                        const Tooltip(
                          message: 'Available offline',
                          child: Icon(
                            Icons.offline_pin_rounded,
                            size: 16,
                            color: Color(0xFF2AB7A9),
                          ),
                        ),
                      ],
                      if (item.encrypted) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.secondary.withValues(
                              alpha: 0.14,
                            ),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.lock_rounded,
                                size: 12,
                                color: theme.colorScheme.secondary,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                'ENC',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: theme.colorScheme.secondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        item.isFolder
                            ? 'Folder · ${FormatUtils.formatDate(item.updatedAt)}'
                            : '${FormatUtils.formatBytes(item.size)}'
                                  '${item.chunks.length > 1 ? ' · ${item.chunks.length} chunks' : ''}'
                                  ' · ${FormatUtils.formatDate(item.updatedAt)}',
                        style: theme.textTheme.bodySmall,
                      ),
                      if (widget.searchSnippet != null &&
                          widget.searchSnippet!.trim().isNotEmpty) ...[
                        const SizedBox(height: 3),
                        _buildSnippetText(theme, widget.searchSnippet!),
                      ],
                      if (item.tags.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        _tagChipsRow(theme, item.tags, maxVisible: 3),
                      ],
                    ],
                  ),
                  trailing: widget.selectionMode
                      ? const SizedBox(width: 46, height: 46)
                      : _menuButton(context),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _tagChipsRow(
    ThemeData theme,
    List<String> tags, {
    required int maxVisible,
    bool singleLine = false,
  }) {
    final visible = tags.take(maxVisible).toList();
    final extra = tags.length - visible.length;
    final chipBg = theme.colorScheme.primary.withValues(alpha: 0.13);
    final chipFg = theme.colorScheme.primary;
    final chips = <Widget>[
      for (final t in visible)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
          decoration: BoxDecoration(
            color: chipBg,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            '#$t',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: chipFg,
            ),
          ),
        ),
      if (extra > 0)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
          decoration: BoxDecoration(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            '+$extra',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
            ),
          ),
        ),
    ];
    if (singleLine) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (chips.isNotEmpty) Flexible(child: chips.first),
          for (var i = 1; i < chips.length; i++) ...[
            const SizedBox(width: 4),
            chips[i],
          ],
        ],
      );
    }
    return Wrap(
      spacing: 4,
      runSpacing: 3,
      children: chips,
    );
  }
}
