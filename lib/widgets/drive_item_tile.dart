import 'dart:io';

import 'package:flutter/material.dart';

import '../models/drive_item.dart';
import '../models/storage_breakdown.dart';
import '../screens/markdown_editor_screen.dart';
import '../services/docx_codec.dart';
import '../services/format_utils.dart';
import '../services/pptx_codec.dart';
import '../services/xlsx_codec.dart';
import 'context_menu.dart';

enum DriveItemAction {
  open,
  select,
  download,
  toggleStar,
  toggleOffline,
  versionHistory,
  rename,
  move,
  details,
  delete,
  restore,
  deleteForever,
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
  final canPreview = item.isFile &&
      (isPdf ||
          cat == StorageCategory.images ||
          cat == StorageCategory.videos);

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
            if (item.isFile)
              const FerroMenuEntry(
                value: DriveItemAction.download,
                icon: Icons.download_rounded,
                label: 'Download',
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

  @override
  State<DriveItemTile> createState() => _DriveItemTileState();
}

class _DriveItemTileState extends State<DriveItemTile> {
  bool _hovered = false;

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
    final iconColor = FormatUtils.colorForMime(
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
      return MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onSecondaryTapUp: (details) => _onRightClick(context, details),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: borderColor,
                width: selected ? 1.8 : 1,
              ),
              boxShadow: _hovered || selected
                  ? [
                      BoxShadow(
                        color: selected
                            ? theme.colorScheme.primary.withValues(alpha: 0.2)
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
                onLongPress: widget.onLongPress,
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
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Container(
                                  width: 48,
                                  height: 48,
                                  decoration: BoxDecoration(
                                    color: iconColor.withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                      color: iconColor.withValues(alpha: 0.22),
                                    ),
                                  ),
                                  child: Icon(icon, color: iconColor, size: 26),
                                ),
                                const Spacer(),
                                if (item.starred)
                                  const Padding(
                                    padding: EdgeInsets.only(right: 2),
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
                                    padding: EdgeInsets.only(right: 2),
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
                                    padding: const EdgeInsets.only(right: 2),
                                    child: Tooltip(
                                      message: 'AES-256-GCM encrypted',
                                      child: Icon(
                                        Icons.lock_rounded,
                                        size: 17,
                                        color: theme.colorScheme.secondary,
                                      ),
                                    ),
                                  ),
                                if (widget.selectionMode ||
                                    (selected && !widget.selectionMode))
                                  Padding(
                                    padding: const EdgeInsets.only(right: 4),
                                    child: _checkCircle(context),
                                  )
                                else ...[
                                  if (_hovered && widget.onToggleSelect != null)
                                    _checkCircle(context),
                                  _menuButton(context),
                                ],
                              ],
                            ),
                            const Spacer(),
                            Padding(
                              padding: const EdgeInsets.only(right: 10),
                              child: Text(
                                item.name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                  height: 1.25,
                                ),
                              ),
                            ),
                            const SizedBox(height: 6),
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
                          ],
                        ),
                      ),
              ),
            ),
          ),
        ),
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

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onSecondaryTapUp: (details) => _onRightClick(context, details),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          margin: const EdgeInsets.symmetric(vertical: 4),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: borderColor,
              width: selected ? 1.8 : 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Material(
            color: Colors.transparent,
            child: ListTile(
              onTap: widget.onTap,
              onLongPress: widget.onLongPress,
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
                        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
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
                        color:
                            theme.colorScheme.secondary.withValues(alpha: 0.14),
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
              subtitle: Text(
                item.isFolder
                    ? 'Folder · ${FormatUtils.formatDate(item.updatedAt)}'
                    : '${FormatUtils.formatBytes(item.size)}'
                        '${item.chunks.length > 1 ? ' · ${item.chunks.length} chunks' : ''}'
                        ' · ${FormatUtils.formatDate(item.updatedAt)}',
                style: theme.textTheme.bodySmall,
              ),
              trailing: widget.selectionMode
                  ? const SizedBox(width: 12)
                  : _menuButton(context),
            ),
          ),
        ),
      ),
    );
  }
}
