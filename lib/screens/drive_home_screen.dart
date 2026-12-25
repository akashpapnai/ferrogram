import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

import '../models/drive_item.dart';
import '../services/format_utils.dart';
import '../state/drive_controller.dart';
import '../widgets/context_menu.dart';
import '../widgets/drive_item_tile.dart';
import '../widgets/empty_state.dart';
import 'media_viewer_screen.dart';
import 'settings_screen.dart';
import 'storage_screen.dart';
import 'transfers_sheet.dart';

class DriveHomeScreen extends StatefulWidget {
  const DriveHomeScreen({super.key});

  @override
  State<DriveHomeScreen> createState() => _DriveHomeScreenState();
}

class _DriveHomeScreenState extends State<DriveHomeScreen>
    with WidgetsBindingObserver {
  static const MethodChannel _androidDropChannel =
      MethodChannel('com.ferrogram.ferrogram/android_drop');

  final _searchCtrl = TextEditingController();
  final _searchFocusNode = FocusNode();
  final _keyboardFocusNode = FocusNode();
  final Set<String> _selectedIds = <String>{};
  String? _selectionAnchorId;
  bool _isDragging = false;
  bool _handlingShare = false;
  StreamSubscription<List<SharedMediaFile>>? _shareSub;

  bool get _selectionMode => _selectedIds.isNotEmpty;

  bool get _isTextFieldFocused {
    if (_searchFocusNode.hasFocus) return true;
    final focusedWidget = FocusManager.instance.primaryFocus?.context?.widget;
    return focusedWidget is EditableText;
  }

  List<DriveItem> _selectedItems(DriveController controller) {
    if (_selectedIds.isEmpty) return const [];
    return controller.items.where((i) => _selectedIds.contains(i.id)).toList();
  }

  void _clearSelection() {
    if (_selectedIds.isEmpty && _selectionAnchorId == null) return;
    setState(() {
      _selectedIds.clear();
      _selectionAnchorId = null;
    });
  }

  void _selectAll(DriveController controller) {
    final items = controller.items;
    if (items.isEmpty) return;
    setState(() {
      final allSelected =
          items.every((item) => _selectedIds.contains(item.id));
      if (allSelected) {
        _selectedIds.clear();
        _selectionAnchorId = null;
      } else {
        _selectedIds
          ..clear()
          ..addAll(items.map((item) => item.id));
        _selectionAnchorId ??= items.first.id;
      }
    });
  }

  void _toggleSelection(
    DriveItem item, {
    required List<DriveItem> visibleItems,
    bool range = false,
  }) {
    setState(() {
      if (range && _selectionAnchorId != null) {
        final anchorIndex =
            visibleItems.indexWhere((e) => e.id == _selectionAnchorId);
        final targetIndex = visibleItems.indexWhere((e) => e.id == item.id);
        if (anchorIndex != -1 && targetIndex != -1) {
          final start = anchorIndex < targetIndex ? anchorIndex : targetIndex;
          final end = anchorIndex < targetIndex ? targetIndex : anchorIndex;
          for (var i = start; i <= end; i++) {
            _selectedIds.add(visibleItems[i].id);
          }
          return;
        }
      }

      if (_selectedIds.contains(item.id)) {
        _selectedIds.remove(item.id);
      } else {
        _selectedIds.add(item.id);
      }
      _selectionAnchorId = item.id;
    });
  }

  KeyEventResult _handleKeyEvent(
    DriveController controller,
    FocusNode node,
    KeyEvent event,
  ) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final isCtrlOrMeta = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;

    if (isCtrlOrMeta &&
        key == LogicalKeyboardKey.keyA &&
        !_isTextFieldFocused &&
        controller.items.isNotEmpty) {
      _selectAll(controller);
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.escape && _selectionMode) {
      _clearSelection();
      return KeyEventResult.handled;
    }

    if ((key == LogicalKeyboardKey.delete ||
            key == LogicalKeyboardKey.backspace) &&
        _selectionMode &&
        !_isTextFieldFocused) {
      final selected = _selectedItems(controller);
      if (selected.isNotEmpty) {
        if (controller.viewingTrash) {
          _confirmDeleteMultipleForever(controller, selected);
        } else {
          _confirmMoveMultipleToTrash(controller, selected);
        }
        return KeyEventResult.handled;
      }
    }

    return KeyEventResult.ignored;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (Platform.isAndroid || Platform.isIOS) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _setupShareListener();
      });
    }
    if (Platform.isAndroid) {
      _androidDropChannel.setMethodCallHandler(_handleAndroidDropCall);
    }
  }

  Future<void> _handleAndroidDropCall(MethodCall call) async {
    if (!mounted) return;
    final controller = context.read<DriveController>();
    final activeRoute = ModalRoute.of(context)?.isCurrent ?? true;

    switch (call.method) {
      case 'onDragEntered':
        if (!controller.viewingTrash && activeRoute && !_isDragging) {
          setState(() => _isDragging = true);
        }
      case 'onDragExited':
        if (_isDragging) setState(() => _isDragging = false);
      case 'onFilesDropped':
        if (_isDragging) setState(() => _isDragging = false);
        if (controller.viewingTrash || !activeRoute) return;
        final rawPaths = call.arguments;
        if (rawPaths is List) {
          for (final entry in rawPaths) {
            if (entry is String && entry.isNotEmpty) {
              await controller.uploadLocalFile(
                entry,
                onConflict: _promptDuplicateConflict,
              );
            }
          }
        }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      context.read<DriveController>().syncFromTelegramIfNewer();
    }
  }

  void _setupShareListener() {
    _shareSub = ReceiveSharingIntent.instance.getMediaStream().listen(
      (files) => _handleIncomingSharedFiles(files),
      onError: (_) {},
    );

    ReceiveSharingIntent.instance.getInitialMedia().then(
      (files) => _handleIncomingSharedFiles(files),
      onError: (_) {},
    );
  }

  Future<void> _handleIncomingSharedFiles(List<SharedMediaFile> shared) async {
    if (!mounted || shared.isEmpty || _handlingShare) return;

    final filePaths = shared
        .where((s) =>
            s.type == SharedMediaType.file ||
            s.type == SharedMediaType.image ||
            s.type == SharedMediaType.video)
        .map((s) => s.path)
        .where((path) => path.isNotEmpty)
        .toList();

    if (filePaths.isEmpty) {
      await ReceiveSharingIntent.instance.reset();
      return;
    }

    _handlingShare = true;
    try {
      final controller = context.read<DriveController>();
      final destination = await _promptShareDestinationFolder(
        controller,
        filePaths,
      );
      await ReceiveSharingIntent.instance.reset();
      if (!mounted || destination == null || !destination.confirmed) return;

      for (final filePath in filePaths) {
        final type = await FileSystemEntity.type(filePath, followLinks: false);
        if (type == FileSystemEntityType.directory) {
          await controller.uploadLocalFolder(
            filePath,
            onConflict: _promptDuplicateConflict,
          );
        } else if (type == FileSystemEntityType.file) {
          await controller.uploadLocalFile(
            filePath,
            parentId: destination.folderId,
            useCurrentFolder: false,
            onConflict: _promptDuplicateConflict,
          );
        }
      }
    } finally {
      _handlingShare = false;
    }
  }

  Future<({bool confirmed, String? folderId})?> _promptShareDestinationFolder(
    DriveController controller,
    List<String> filePaths,
  ) async {
    final folders = await controller.listAllFolders();
    if (!mounted) return null;

    final titleText = filePaths.length == 1
        ? 'Upload "${p.basename(filePaths.first)}"'
        : 'Upload ${filePaths.length} shared files';

    return showDialog<({bool confirmed, String? folderId})>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(
              Icons.cloud_upload_outlined,
              color: Theme.of(ctx).colorScheme.primary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                titleText,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 360,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 340),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Choose destination folder in FerroGram:',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: 10),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      ListTile(
                        leading: const Icon(Icons.home_outlined),
                        title: const Text('My Drive (Root)'),
                        onTap: () => Navigator.pop(
                          ctx,
                          (confirmed: true, folderId: null),
                        ),
                      ),
                      for (final folder in folders)
                        ListTile(
                          leading: const Icon(
                            Icons.folder_rounded,
                            color: Color(0xFFE07A3F),
                          ),
                          title: Text(
                            folder.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () => Navigator.pop(
                            ctx,
                            (confirmed: true, folderId: folder.id),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          OutlinedButton.icon(
            onPressed: () async {
              final nameCtrl = TextEditingController();
              final newName = await showDialog<String>(
                context: ctx,
                builder: (createCtx) => AlertDialog(
                  title: const Text('New folder'),
                  content: TextField(
                    controller: nameCtrl,
                    autofocus: true,
                    decoration: const InputDecoration(
                      labelText: 'Folder name',
                      hintText: 'e.g. Shared',
                    ),
                    onSubmitted: (v) => Navigator.pop(createCtx, v),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(createCtx),
                      child: const Text('Cancel'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(createCtx, nameCtrl.text),
                      child: const Text('Create & upload'),
                    ),
                  ],
                ),
              );
              nameCtrl.dispose();
              if (newName != null && newName.trim().isNotEmpty) {
                final created = await controller.createFolder(
                  newName,
                  parentId: null,
                  useCurrentFolder: false,
                );
                if (created != null && ctx.mounted) {
                  Navigator.pop(ctx, (confirmed: true, folderId: created.id));
                }
              }
            },
            icon: const Icon(Icons.create_new_folder_outlined),
            label: const Text('New folder'),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (Platform.isAndroid) {
      _androidDropChannel.setMethodCallHandler(null);
    }
    _shareSub?.cancel();
    _searchCtrl.dispose();
    _searchFocusNode.dispose();
    _keyboardFocusNode.dispose();
    super.dispose();
  }

  Future<DuplicateResolution> _promptDuplicateConflict(
    DriveItem existing,
    String suggestedName,
    String targetFolderName,
  ) async {
    final kind = existing.isFolder ? 'folder' : 'file';
    final result = await showDialog<DuplicateResolution>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(
              Icons.warning_amber_rounded,
              color: Theme.of(ctx).colorScheme.primary,
              size: 28,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '"${existing.name}" already exists',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        content: Text(
          existing.isFolder
              ? 'A $kind named "${existing.name}" already exists in "$targetFolderName". Replacing it will delete the existing folder and its contents.\n\nKeep both will rename the new one to "$suggestedName".'
              : 'A $kind named "${existing.name}" already exists in "$targetFolderName".\n\nChoose whether to replace it, keep both as "$suggestedName", or skip.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, DuplicateResolution.skip),
            child: const Text('Skip'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx, DuplicateResolution.rename),
            child: const Text('Keep both'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, DuplicateResolution.overwrite),
            child: const Text('Replace'),
          ),
        ],
      ),
    );
    return result ?? DuplicateResolution.skip;
  }

  Future<void> _handleUpload(DriveController controller) async {
    final files = await FilePicker.pickFiles();
    if (files.isEmpty) return;
    for (final f in files) {
      final path = f.path;
      if (path != null && path.isNotEmpty) {
        // Queue uploads sequentially to be gentle on Telegram FloodWait limits.
        await controller.uploadLocalFile(
          path,
          onConflict: _promptDuplicateConflict,
        );
      }
    }
  }

  Future<void> _handleUploadFolder(DriveController controller) async {
    Uri? dirUri;
    try {
      dirUri = await FilePicker.pickDirectory(
        dialogTitle: 'Choose folder to upload',
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not pick folder: $e')),
        );
      }
      return;
    }

    if (dirUri == null) return;
    if (dirUri.scheme != 'file') {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Folder upload requires a local file path on this platform.',
            ),
          ),
        );
      }
      return;
    }

    await controller.uploadLocalFolder(
      dirUri.toFilePath(),
      onConflict: _promptDuplicateConflict,
    );
  }

  void _showUploadMenu(DriveController controller) {
    final theme = Theme.of(context);
    final folderName = controller.breadcrumbs.last.name;
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Add to "$folderName"',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: _buildSheetActionTile(
                      theme: theme,
                      icon: Icons.upload_file_rounded,
                      label: 'File',
                      color: theme.colorScheme.primary,
                      onTap: () {
                        Navigator.pop(ctx);
                        _handleUpload(controller);
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _buildSheetActionTile(
                      theme: theme,
                      icon: Icons.drive_folder_upload_rounded,
                      label: 'Folder',
                      color: const Color(0xFF2AB7A9),
                      onTap: () {
                        Navigator.pop(ctx);
                        _handleUploadFolder(controller);
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _buildSheetActionTile(
                      theme: theme,
                      icon: Icons.create_new_folder_rounded,
                      label: 'New folder',
                      color: const Color(0xFF5B8DEF),
                      onTap: () {
                        Navigator.pop(ctx);
                        _showNewFolderDialog(controller);
                      },
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSheetActionTile({
    required ThemeData theme,
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Material(
      color: theme.colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(15),
                ),
                child: Icon(icon, color: color, size: 25),
              ),
              const SizedBox(height: 10),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _handleDroppedItems(
    DriveController controller,
    List<DropItem> items,
  ) async {
    if (items.isEmpty) return;

    for (final item in items) {
      final path = item.path;
      if (path.isEmpty) continue;

      final type = await FileSystemEntity.type(path, followLinks: false);
      if (item is DropItemDirectory || type == FileSystemEntityType.directory) {
        await controller.uploadLocalFolder(
          path,
          onConflict: _promptDuplicateConflict,
        );
      } else if (type == FileSystemEntityType.file) {
        await controller.uploadLocalFile(
          path,
          onConflict: _promptDuplicateConflict,
        );
      }
    }
  }

  Future<void> _handleDownload(
    DriveController controller,
    DriveItem item,
  ) async {
    await _handleDownloadMultiple(controller, [item]);
  }

  Future<void> _handleDownloadMultiple(
    DriveController controller,
    List<DriveItem> items,
  ) async {
    final files = items.where((i) => i.isFile).toList();
    if (files.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Select at least one file to download.'),
          ),
        );
      }
      return;
    }

    final dialogTitle = files.length == 1
        ? 'Choose folder to save "${files.first.name}"'
        : 'Choose folder to save ${files.length} files';

    String? targetDir;
    try {
      final dirUri = await FilePicker.pickDirectory(
        dialogTitle: dialogTitle,
      );
      if (dirUri != null && dirUri.scheme == 'file') {
        targetDir = dirUri.toFilePath();
      }
    } catch (_) {
      targetDir = null;
    }

    if (targetDir == null) {
      final fallback = Platform.isAndroid || Platform.isIOS
          ? await getApplicationDocumentsDirectory()
          : (await getDownloadsDirectory() ??
              await getApplicationDocumentsDirectory());
      targetDir = fallback.path;
    }

    if (_selectionMode) _clearSelection();

    for (final file in files) {
      final savePath = p.join(targetDir, file.name);
      await controller.downloadItem(file, savePath);
    }
  }

  Future<void> _showNewFolderDialog(DriveController controller) async {
    final textCtrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New folder'),
        content: TextField(
          controller: textCtrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Folder name',
            hintText: 'e.g. Photos',
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, textCtrl.text),
            child: const Text('Create'),
          ),
        ],
      ),
    );
    textCtrl.dispose();
    if (name != null && name.trim().isNotEmpty) {
      await controller.createFolder(name);
    }
  }

  Future<void> _showRenameDialog(
    DriveController controller,
    DriveItem item,
  ) async {
    final textCtrl = TextEditingController(text: item.name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Rename ${item.isFolder ? 'folder' : 'file'}'),
        content: TextField(
          controller: textCtrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'New name'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, textCtrl.text),
            child: const Text('Rename'),
          ),
        ],
      ),
    );
    textCtrl.dispose();
    if (name != null && name.trim().isNotEmpty) {
      await controller.renameItem(item, name);
    }
  }

  Future<void> _showMoveDialog(
    DriveController controller,
    DriveItem item,
  ) async {
    await _showMoveMultipleDialog(controller, [item]);
  }

  Future<void> _showMoveMultipleDialog(
    DriveController controller,
    List<DriveItem> items,
  ) async {
    if (items.isEmpty) return;
    final blockedIds =
        await controller.collectSubtreeIds(items.where((i) => i.isFolder));
    final folders = (await controller.listAllFolders())
        .where((f) => !blockedIds.contains(f.id))
        .toList();
    if (!mounted) return;

    final title = items.length == 1
        ? 'Move "${items.first.name}"'
        : 'Move ${items.length} items';

    final singleParentId = items.length == 1 ? items.first.parentId : null;

    final chosen = await showDialog<({bool selected, String? parentId})>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 340,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 360),
            child: ListView(
              shrinkWrap: true,
              children: [
                ListTile(
                  leading: const Icon(Icons.home_outlined),
                  title: const Text('My Drive (Root)'),
                  selected: items.length == 1 && singleParentId == null,
                  onTap: () =>
                      Navigator.pop(ctx, (selected: true, parentId: null)),
                ),
                for (final folder in folders)
                  ListTile(
                    leading: const Icon(Icons.folder_outlined),
                    title: Text(folder.name),
                    selected: items.length == 1 && singleParentId == folder.id,
                    onTap: () => Navigator.pop(
                      ctx,
                      (selected: true, parentId: folder.id),
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );

    if (chosen != null && chosen.selected) {
      await controller.moveItems(items, chosen.parentId);
      if (mounted && _selectionMode) _clearSelection();
    }
  }

  void _showDetailsDialog(DriveItem item) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(item.name),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _detailRow('Type', item.isFolder ? 'Folder' : (item.mimeType ?? 'File')),
            if (item.isFile) ...[
              _detailRow('Size', FormatUtils.formatBytes(item.size)),
              _detailRow('Chunks', '${item.chunks.length}'),
              _detailRow(
                'Encryption',
                item.encrypted ? 'AES-256-GCM' : 'None',
              ),
              _detailRow(
                'Telegram Msg IDs',
                item.chunks.map((c) => '#${c.messageId}').join(', '),
              ),
            ],
            _detailRow('Created', FormatUtils.formatDate(item.createdAt)),
            _detailRow('Updated', FormatUtils.formatDate(item.updatedAt)),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _detailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(
              label,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          Expanded(child: SelectableText(value)),
        ],
      ),
    );
  }

  Future<void> _confirmMoveToTrash(
    DriveController controller,
    DriveItem item,
  ) async {
    await _confirmMoveMultipleToTrash(controller, [item]);
  }

  Future<void> _confirmMoveMultipleToTrash(
    DriveController controller,
    List<DriveItem> items,
  ) async {
    if (items.isEmpty) return;
    final single = items.length == 1 ? items.first : null;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          single != null
              ? 'Move "${single.name}" to Trash?'
              : 'Move ${items.length} items to Trash?',
        ),
        content: Text(
          single != null
              ? (single.isFolder
                  ? 'This folder and everything inside it will be moved to Trash. You can restore it anytime.'
                  : 'This file will be moved to Trash. You can restore it anytime.')
              : 'Selected items (and anything inside selected folders) will be moved to Trash. You can restore them anytime.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Move to Trash'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await controller.moveItemsToTrash(items);
      if (mounted && _selectionMode) _clearSelection();
    }
  }

  Future<void> _confirmDeleteForever(
    DriveController controller,
    DriveItem item,
  ) async {
    await _confirmDeleteMultipleForever(controller, [item]);
  }

  Future<void> _confirmDeleteMultipleForever(
    DriveController controller,
    List<DriveItem> items,
  ) async {
    if (items.isEmpty) return;
    final single = items.length == 1 ? items.first : null;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          single != null
              ? 'Delete "${single.name}" forever?'
              : 'Delete ${items.length} items forever?',
        ),
        content: Text(
          single != null
              ? (single.isFolder
                  ? 'This permanently deletes the folder and all nested files from FerroGram and your Telegram channel. This cannot be undone.'
                  : 'This permanently deletes the file from FerroGram and your Telegram channel. This cannot be undone.')
              : 'This permanently deletes the selected items and all nested files from FerroGram and your Telegram channel. This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete forever'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await controller.deleteItemsForever(items, deleteRemote: true);
      if (mounted && _selectionMode) _clearSelection();
    }
  }

  Future<void> _confirmEmptyTrash(DriveController controller) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Empty Trash?'),
        content: const Text(
          'All items in Trash will be permanently deleted from FerroGram and your Telegram channel. This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Empty Trash'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await controller.emptyTrash();
    }
  }

  void _openTransfers() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const TransfersSheet(),
    );
  }

  void _openSettings() {
    Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => const SettingsScreen()),
    );
  }

  void _openStorageBreakdown() {
    Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => const StorageScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<DriveController>();
    final theme = Theme.of(context);
    final isWide = MediaQuery.of(context).size.width >= 820;

    // Surface transient errors / status notices as SnackBars.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (controller.error != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(controller.error!),
            backgroundColor: Colors.redAccent.shade700,
          ),
        );
        controller.clearError();
      } else if (controller.statusMessage != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(controller.statusMessage!)),
        );
        controller.clearStatus();
      }
    });

    final isDark = theme.brightness == Brightness.dark;
    final sidebarBg = isDark ? const Color(0xFF10151E) : Colors.white;
    final sidebar = _buildSidebar(controller, theme, isWide: isWide);
    final selectedItems = _selectedItems(controller);
    final selectionActive = selectedItems.isNotEmpty;
    final allSelected = controller.items.isNotEmpty &&
        selectedItems.length == controller.items.length;

    return PopScope(
      canPop: !selectionActive,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && selectionActive) {
          _clearSelection();
        }
      },
      child: Focus(
        focusNode: _keyboardFocusNode,
        autofocus: true,
        onKeyEvent: (node, event) => _handleKeyEvent(controller, node, event),
        child: Scaffold(
          drawer: isWide
              ? null
              : Drawer(
                  backgroundColor: sidebarBg,
                  child: SafeArea(child: sidebar),
                ),
          appBar: selectionActive
              ? _buildSelectionAppBar(
                  controller,
                  theme,
                  selectedItems,
                  allSelected: allSelected,
                  isWide: isWide,
                )
              : isWide
                  ? AppBar(
                      titleSpacing: 20,
                      title: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 460),
                        child: TextField(
                          controller: _searchCtrl,
                          focusNode: _searchFocusNode,
                          onChanged: controller.setSearchQuery,
                          decoration: InputDecoration(
                            hintText: 'Search files & folders…',
                            prefixIcon: const Icon(
                              Icons.search_rounded,
                              size: 21,
                            ),
                            suffixIcon: controller.searchQuery.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(
                                      Icons.close_rounded,
                                      size: 19,
                                    ),
                                    onPressed: () {
                                      _searchCtrl.clear();
                                      controller.setSearchQuery('');
                                    },
                                  )
                                : null,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 12,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide(
                                color: theme.colorScheme.outline,
                              ),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide(
                                color: theme.colorScheme.outline,
                              ),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide(
                                color: theme.colorScheme.primary,
                                width: 1.5,
                              ),
                            ),
                          ),
                        ),
                      ),
                      actions: [
                        IconButton(
                          tooltip: 'Sync now',
                          onPressed: controller.syncing
                              ? null
                              : () => controller.syncFromTelegramIfNewer(
                                    manual: true,
                                  ),
                          icon: controller.syncing
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                  ),
                                )
                              : const Icon(Icons.sync_rounded),
                        ),
                        IconButton(
                          tooltip:
                              controller.gridView ? 'List view' : 'Grid view',
                          onPressed: controller.toggleViewMode,
                          icon: Icon(
                            controller.gridView
                                ? Icons.view_list_rounded
                                : Icons.grid_view_rounded,
                          ),
                        ),
                        IconButton(
                          tooltip: 'Transfers',
                          onPressed: _openTransfers,
                          icon: Badge(
                            isLabelVisible: controller.activeTransferCount > 0,
                            label: Text('${controller.activeTransferCount}'),
                            child: const Icon(Icons.swap_vert_rounded),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Settings',
                          onPressed: _openSettings,
                          icon: const Icon(Icons.settings_outlined),
                        ),
                        const SizedBox(width: 8),
                      ],
                    )
                  : _buildMobileSearchAppBar(controller, theme),
      body: DropTarget(
        enable: !controller.viewingTrash &&
            (Platform.isLinux || Platform.isMacOS || Platform.isWindows) &&
            (ModalRoute.of(context)?.isCurrent ?? true),
        onDragEntered: (_) {
          if (!_isDragging) setState(() => _isDragging = true);
        },
        onDragExited: (_) {
          if (_isDragging) setState(() => _isDragging = false);
        },
        onDragDone: (details) {
          setState(() => _isDragging = false);
          _handleDroppedItems(controller, details.files);
        },
        child: Stack(
          children: [
            Row(
              children: [
                if (isWide) ...[
                  Container(
                    width: 276,
                    color: sidebarBg,
                    child: sidebar,
                  ),
                  const VerticalDivider(width: 1),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (controller.busy)
                        const LinearProgressIndicator(minHeight: 2),
                      _buildBreadcrumbBar(controller, theme, isWide: isWide),
                      if (controller.viewingTrash && controller.items.isNotEmpty)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surface,
                            border: Border(
                              top: BorderSide(color: theme.colorScheme.outline),
                            ),
                          ),
                          child: Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 12,
                            runSpacing: 8,
                            children: [
                              Text(
                                'Items stay in Telegram until deleted forever.',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurface
                                      .withValues(alpha: 0.7),
                                ),
                              ),
                              TextButton.icon(
                                style: TextButton.styleFrom(
                                  foregroundColor: Colors.redAccent,
                                ),
                                onPressed: controller.busy
                                    ? null
                                    : () => _confirmEmptyTrash(controller),
                                icon: const Icon(Icons.delete_forever_outlined),
                                label: const Text('Empty Trash'),
                              ),
                            ],
                          ),
                        ),
                      if (isWide) const Divider(height: 1),
                      Expanded(
                        child: GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onSecondaryTapUp: controller.viewingTrash
                              ? null
                              : (details) => _showCanvasContextMenu(
                                    controller,
                                    details.globalPosition,
                                  ),
                          child: controller.items.isEmpty
                              ? EmptyState(
                                icon: controller.viewingTrash
                                    ? Icons.delete_outline_rounded
                                    : (controller.searchQuery.isNotEmpty
                                        ? Icons.search_off_rounded
                                        : Icons.cloud_upload_outlined),
                                title: controller.viewingTrash
                                    ? 'Trash is empty'
                                    : (controller.searchQuery.isNotEmpty
                                        ? 'No matching items'
                                        : 'This folder is empty'),
                                subtitle: controller.viewingTrash
                                    ? 'Items you move to Trash appear here so you can restore or delete them permanently.'
                                    : (controller.searchQuery.isNotEmpty
                                        ? 'Try a different search term.'
                                        : 'Drag & drop files or folders here, or use the buttons below.'),
                                action: (controller.viewingTrash ||
                                        controller.searchQuery.isNotEmpty)
                                    ? null
                                    : Wrap(
                                        spacing: 12,
                                        runSpacing: 8,
                                        alignment: WrapAlignment.center,
                                        children: [
                                          FilledButton.icon(
                                            onPressed: () =>
                                                _handleUpload(controller),
                                            icon: const Icon(
                                              Icons.upload_rounded,
                                            ),
                                            label: const Text('Upload file'),
                                          ),
                                          OutlinedButton.icon(
                                            onPressed: () =>
                                                _handleUploadFolder(controller),
                                            icon: const Icon(
                                              Icons.drive_folder_upload_rounded,
                                            ),
                                            label: const Text('Upload folder'),
                                          ),
                                          OutlinedButton.icon(
                                            onPressed: () =>
                                                _showNewFolderDialog(
                                              controller,
                                            ),
                                            icon: const Icon(
                                              Icons.create_new_folder_outlined,
                                            ),
                                            label: const Text('New folder'),
                                          ),
                                        ],
                                      ),
                              )
                              : _buildItemsView(controller),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (_isDragging)
              Positioned.fill(
                child: IgnorePointer(
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                    child: Container(
                      color: theme.scaffoldBackgroundColor
                          .withValues(alpha: 0.90),
                      padding: const EdgeInsets.all(24),
                      child: Container(
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surface,
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(
                            color: theme.colorScheme.primary,
                            width: 2.5,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.25),
                              blurRadius: 32,
                              offset: const Offset(0, 12),
                            ),
                          ],
                        ),
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 88,
                                height: 88,
                                decoration: BoxDecoration(
                                  color: theme.colorScheme.primary
                                      .withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(24),
                                ),
                                child: Icon(
                                  Icons.cloud_upload_rounded,
                                  size: 46,
                                  color: theme.colorScheme.primary,
                                ),
                              ),
                              const SizedBox(height: 20),
                              Text(
                                'Drop files or folders to upload',
                                style: theme.textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'Uploading to "${controller.breadcrumbs.last.name}"',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: theme.colorScheme.onSurface
                                      .withValues(alpha: 0.65),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
      bottomNavigationBar: (isWide || selectionActive)
          ? null
          : _buildMobileBottomNav(controller, theme),
      floatingActionButton: (isWide || controller.viewingTrash || selectionActive)
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _showUploadMenu(controller),
              icon: const Icon(Icons.add_rounded),
              label: const Text('New'),
            ),
        ),
      ),
    );
  }

  PreferredSizeWidget _buildMobileSearchAppBar(
    DriveController controller,
    ThemeData theme,
  ) {
    final isDark = theme.brightness == Brightness.dark;
    final pillBg = theme.colorScheme.surfaceContainerHighest;

    return PreferredSize(
      preferredSize: const Size.fromHeight(72),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
          child: Row(
            children: [
              Expanded(
                child: Container(
                  height: 52,
                  decoration: BoxDecoration(
                    color: pillBg,
                    borderRadius: BorderRadius.circular(28),
                    border: Border.all(
                      color: theme.colorScheme.outline
                          .withValues(alpha: isDark ? 0.65 : 0.9),
                    ),
                  ),
                  child: Row(
                    children: [
                      Builder(
                        builder: (ctx) => IconButton(
                          tooltip: 'Menu',
                          onPressed: () => Scaffold.of(ctx).openDrawer(),
                          icon: const Icon(Icons.menu_rounded, size: 23),
                        ),
                      ),
                      Expanded(
                        child: TextField(
                          controller: _searchCtrl,
                          focusNode: _searchFocusNode,
                          onChanged: controller.setSearchQuery,
                          style: theme.textTheme.bodyMedium,
                          decoration: InputDecoration(
                            hintText: 'Search in FerroGram',
                            hintStyle: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurface
                                  .withValues(alpha: 0.5),
                            ),
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            filled: false,
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              vertical: 12,
                            ),
                          ),
                        ),
                      ),
                      if (controller.searchQuery.isNotEmpty)
                        IconButton(
                          tooltip: 'Clear search',
                          onPressed: () {
                            _searchCtrl.clear();
                            controller.setSearchQuery('');
                          },
                          icon: const Icon(Icons.close_rounded, size: 20),
                        )
                      else
                        IconButton(
                          tooltip: 'Sync now',
                          onPressed: controller.syncing
                              ? null
                              : () => controller.syncFromTelegramIfNewer(
                                    manual: true,
                                  ),
                          icon: controller.syncing
                              ? const SizedBox(
                                  width: 19,
                                  height: 19,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                  ),
                                )
                              : const Icon(Icons.sync_rounded, size: 22),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Material(
                color: pillBg,
                shape: CircleBorder(
                  side: BorderSide(
                    color: theme.colorScheme.outline
                        .withValues(alpha: isDark ? 0.65 : 0.9),
                  ),
                ),
                child: IconButton(
                  tooltip: 'Settings',
                  onPressed: _openSettings,
                  icon: const Icon(Icons.settings_outlined, size: 22),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMobileBottomNav(DriveController controller, ThemeData theme) {
    final selectedIndex = controller.viewingTrash ? 3 : 0;
    final isDark = theme.brightness == Brightness.dark;

    return Container(
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(
            color: theme.colorScheme.outline
                .withValues(alpha: isDark ? 0.7 : 0.9),
          ),
        ),
      ),
      child: NavigationBar(
        selectedIndex: selectedIndex,
        onDestinationSelected: (index) {
          switch (index) {
            case 0:
              _clearSelection();
              controller.openMyDrive();
            case 1:
              _openTransfers();
            case 2:
              _openStorageBreakdown();
            case 3:
              _clearSelection();
              controller.openTrash();
          }
        },
        destinations: [
          const NavigationDestination(
            icon: Icon(Icons.folder_outlined),
            selectedIcon: Icon(Icons.folder_rounded),
            label: 'Drive',
          ),
          NavigationDestination(
            icon: Badge(
              isLabelVisible: controller.activeTransferCount > 0,
              label: Text('${controller.activeTransferCount}'),
              child: const Icon(Icons.swap_vert_rounded),
            ),
            selectedIcon: Badge(
              isLabelVisible: controller.activeTransferCount > 0,
              label: Text('${controller.activeTransferCount}'),
              child: const Icon(Icons.swap_vert_rounded),
            ),
            label: 'Transfers',
          ),
          const NavigationDestination(
            icon: Icon(Icons.pie_chart_outline_rounded),
            selectedIcon: Icon(Icons.pie_chart_rounded),
            label: 'Storage',
          ),
          NavigationDestination(
            icon: Badge(
              isLabelVisible: controller.trashCount > 0,
              backgroundColor: const Color(0xFFCF3535),
              label: Text('${controller.trashCount}'),
              child: const Icon(Icons.delete_outline_rounded),
            ),
            selectedIcon: Badge(
              isLabelVisible: controller.trashCount > 0,
              backgroundColor: const Color(0xFFCF3535),
              label: Text('${controller.trashCount}'),
              child: const Icon(
                Icons.delete_rounded,
                color: Color(0xFFCF3535),
              ),
            ),
            label: 'Trash',
          ),
        ],
      ),
    );
  }

  PreferredSizeWidget _buildSelectionAppBar(
    DriveController controller,
    ThemeData theme,
    List<DriveItem> selectedItems, {
    required bool allSelected,
    required bool isWide,
  }) {
    final isDark = theme.brightness == Brightness.dark;
    final hasFiles = selectedItems.any((i) => i.isFile);
    final count = selectedItems.length;
    final barBg = Color.alphaBlend(
      theme.colorScheme.primary.withValues(alpha: isDark ? 0.22 : 0.12),
      theme.colorScheme.surface,
    );

    return AppBar(
      backgroundColor: barBg,
      leading: IconButton(
        tooltip: 'Clear selection (Esc)',
        onPressed: _clearSelection,
        icon: const Icon(Icons.close_rounded),
      ),
      title: Text(
        '$count selected',
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      actions: [
        IconButton(
          tooltip: allSelected ? 'Deselect all' : 'Select all (Ctrl+A)',
          onPressed: () => _selectAll(controller),
          icon: Icon(
            allSelected ? Icons.deselect_rounded : Icons.select_all_rounded,
          ),
        ),
        if (controller.viewingTrash) ...[
          IconButton(
            tooltip: 'Restore selected',
            onPressed: controller.busy
                ? null
                : () async {
                    await controller.restoreItems(selectedItems);
                    if (mounted) _clearSelection();
                  },
            icon: const Icon(Icons.restore_from_trash_rounded),
          ),
          IconButton(
            tooltip: 'Delete forever',
            color: Colors.redAccent,
            onPressed: controller.busy
                ? null
                : () => _confirmDeleteMultipleForever(
                      controller,
                      selectedItems,
                    ),
            icon: const Icon(Icons.delete_forever_outlined),
          ),
        ] else ...[
          if (hasFiles)
            IconButton(
              tooltip: 'Download selected files',
              onPressed: () =>
                  _handleDownloadMultiple(controller, selectedItems),
              icon: const Icon(Icons.download_rounded),
            ),
          IconButton(
            tooltip: 'Move selected',
            onPressed: controller.busy
                ? null
                : () => _showMoveMultipleDialog(controller, selectedItems),
            icon: const Icon(Icons.drive_file_move_outlined),
          ),
          IconButton(
            tooltip: 'Move to Trash (Delete)',
            color: Colors.redAccent,
            onPressed: controller.busy
                ? null
                : () => _confirmMoveMultipleToTrash(
                      controller,
                      selectedItems,
                    ),
            icon: const Icon(Icons.delete_outline_rounded),
          ),
        ],
        const SizedBox(width: 6),
      ],
    );
  }

  Widget _buildSidebar(
    DriveController controller,
    ThemeData theme, {
    required bool isWide,
  }) {
    final session = controller.session;
    final breakdown = controller.storageBreakdown;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.asset(
                  'assets/images/ferrogram_logo.png',
                  width: 44,
                  height: 44,
                  filterQuality: FilterQuality.high,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'FerroGram',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.4,
                      ),
                    ),
                    Text(
                      session?.channel?.title ?? 'FerroGramDrive',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurface
                            .withValues(alpha: 0.55),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 22),
          FilledButton.icon(
            onPressed: () {
              if (!isWide) Navigator.pop(context);
              _handleUpload(controller);
            },
            icon: const Icon(Icons.upload_rounded),
            label: const Text('Upload file'),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () {
                    if (!isWide) Navigator.pop(context);
                    _handleUploadFolder(controller);
                  },
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 12,
                    ),
                  ),
                  icon: const Icon(Icons.drive_folder_upload_rounded, size: 19),
                  label: const Text('Folder', maxLines: 1),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () {
                    if (!isWide) Navigator.pop(context);
                    _showNewFolderDialog(controller);
                  },
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 12,
                    ),
                  ),
                  icon: const Icon(Icons.create_new_folder_outlined, size: 19),
                  label: const Text('New', maxLines: 1),
                ),
              ),
            ],
          ),
          const SizedBox(height: 22),
          Padding(
            padding: const EdgeInsets.only(left: 10, bottom: 8),
            child: Text(
              'WORKSPACE',
              style: theme.textTheme.labelSmall?.copyWith(
                fontSize: 11.5,
                letterSpacing: 1.1,
                fontWeight: FontWeight.w700,
                color: theme.colorScheme.onSurface.withValues(alpha: 0.45),
              ),
            ),
          ),
          _buildNavItem(
            theme: theme,
            icon: Icons.folder_copy_rounded,
            label: 'My Drive',
            selected:
                !controller.viewingTrash && controller.currentFolderId == null,
            onTap: () {
              if (!isWide) Navigator.pop(context);
              _clearSelection();
              controller.openMyDrive();
            },
          ),
          _buildNavItem(
            theme: theme,
            icon: Icons.swap_vert_rounded,
            label: 'Transfers',
            badgeCount: controller.activeTransferCount,
            onTap: () {
              if (!isWide) Navigator.pop(context);
              _openTransfers();
            },
          ),
          _buildNavItem(
            theme: theme,
            icon: Icons.pie_chart_rounded,
            label: 'Storage',
            onTap: () {
              if (!isWide) Navigator.pop(context);
              _openStorageBreakdown();
            },
          ),
          _buildNavItem(
            theme: theme,
            icon: Icons.settings_rounded,
            label: 'Settings',
            onTap: () {
              if (!isWide) Navigator.pop(context);
              _openSettings();
            },
          ),
          const Spacer(),
          Card(
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () {
                if (!isWide) Navigator.pop(context);
                _openStorageBreakdown();
              },
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          controller.encryptByDefault && controller.hasPassphrase
                              ? Icons.shield_rounded
                              : Icons.cloud_outlined,
                          size: 17,
                          color: controller.encryptByDefault &&
                                  controller.hasPassphrase
                              ? theme.colorScheme.secondary
                              : theme.colorScheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            FormatUtils.formatBytes(controller.totalBytes),
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 18,
                          color: theme.colorScheme.onSurface
                              .withValues(alpha: 0.45),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(5),
                      child: SizedBox(
                        height: 7,
                        child: breakdown.totalBytes > 0
                            ? Row(
                                children: [
                                  for (final entry in breakdown.categories)
                                    if (entry.bytes > 0)
                                      Expanded(
                                        flex: (entry.fractionOf(
                                                  breakdown.totalBytes,
                                                ) *
                                                1000)
                                            .round()
                                            .clamp(1, 1000),
                                        child: Container(
                                          color: entry.category.color,
                                        ),
                                      ),
                                ],
                              )
                            : Container(
                                color: theme.colorScheme.outline
                                    .withValues(alpha: 0.4),
                              ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      controller.encryptByDefault && controller.hasPassphrase
                          ? 'AES-256-GCM encryption on'
                          : '${breakdown.totalFiles} ${breakdown.totalFiles == 1 ? 'file' : 'files'} indexed',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: controller.encryptByDefault &&
                                controller.hasPassphrase
                            ? theme.colorScheme.secondary
                            : theme.colorScheme.onSurface
                                .withValues(alpha: 0.55),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: controller.viewingTrash
                  ? const Color(0xFFA92622)
                  : const Color(0xFFCF3535),
              foregroundColor: Colors.white,
            ),
            onPressed: () {
              if (!isWide) Navigator.pop(context);
              _clearSelection();
              controller.openTrash();
            },
            icon: const Icon(Icons.delete_outline_rounded),
            label: Text(
              controller.trashCount > 0
                  ? 'Trash (${controller.trashCount})'
                  : 'Trash',
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNavItem({
    required ThemeData theme,
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool selected = false,
    int badgeCount = 0,
  }) {
    final activeColor = theme.colorScheme.primary;
    final fg = selected
        ? activeColor
        : theme.colorScheme.onSurface.withValues(alpha: 0.78);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: selected
            ? activeColor.withValues(alpha: 0.14)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: Row(
              children: [
                Icon(icon, size: 22, color: fg),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    label,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: fg,
                    ),
                  ),
                ),
                if (badgeCount > 0)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: activeColor,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      '$badgeCount',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBreadcrumbBar(
    DriveController controller,
    ThemeData theme, {
    required bool isWide,
  }) {
    final crumbs = controller.breadcrumbs;
    final itemCount = controller.items.length;
    return SizedBox(
      height: isWide ? 56 : 50,
      child: Row(
        children: [
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.symmetric(horizontal: isWide ? 16 : 12),
              itemCount: crumbs.length,
              separatorBuilder: (_, _) => Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: theme.colorScheme.onSurface.withValues(alpha: 0.4),
              ),
              itemBuilder: (context, index) {
                final crumb = crumbs[index];
                final isLast = index == crumbs.length - 1;
                return Center(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: isLast
                        ? null
                        : () {
                            _clearSelection();
                            controller.navigateToBreadcrumb(index);
                          },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 5,
                      ),
                      child: Text(
                        crumb.name,
                        style: (isWide
                                ? theme.textTheme.bodyLarge
                                : theme.textTheme.bodyMedium)
                            ?.copyWith(
                          fontWeight:
                              isLast ? FontWeight.w700 : FontWeight.w500,
                          color: isLast
                              ? theme.colorScheme.onSurface
                              : theme.colorScheme.onSurface
                                  .withValues(alpha: 0.58),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          if (itemCount > 0)
            Padding(
              padding: EdgeInsets.only(right: isWide ? 18 : 4),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: theme.colorScheme.outline.withValues(alpha: 0.7),
                  ),
                ),
                child: Text(
                  isWide
                      ? '$itemCount ${itemCount == 1 ? 'item' : 'items'}'
                      : '$itemCount',
                  style: theme.textTheme.labelSmall,
                ),
              ),
            ),
          if (!isWide)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: controller.gridView ? 'List view' : 'Grid view',
                onPressed: controller.toggleViewMode,
                icon: Icon(
                  controller.gridView
                      ? Icons.view_list_rounded
                      : Icons.grid_view_rounded,
                  size: 22,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _showCanvasContextMenu(
    DriveController controller,
    Offset globalPosition,
  ) async {
    final action = await showFerroContextMenu<String>(
      context: context,
      globalPosition: globalPosition,
      header: controller.breadcrumbs.last.name,
      headerIcon: Icons.folder_outlined,
      entries: [
        const FerroMenuEntry(
          value: 'upload_file',
          icon: Icons.upload_file_rounded,
          label: 'Upload file',
        ),
        const FerroMenuEntry(
          value: 'upload_folder',
          icon: Icons.drive_folder_upload_rounded,
          label: 'Upload folder',
        ),
        const FerroMenuEntry(
          value: 'new_folder',
          icon: Icons.create_new_folder_outlined,
          label: 'New folder',
        ),
        if (controller.items.isNotEmpty)
          const FerroMenuEntry(
            value: 'select_all',
            icon: Icons.select_all_rounded,
            label: 'Select all',
            dividerBefore: true,
          ),
        FerroMenuEntry(
          value: 'toggle_view',
          icon: controller.gridView
              ? Icons.view_list_rounded
              : Icons.grid_view_rounded,
          label: controller.gridView ? 'List view' : 'Grid view',
          dividerBefore: controller.items.isEmpty,
        ),
        const FerroMenuEntry(
          value: 'sync',
          icon: Icons.cloud_sync_outlined,
          label: 'Backup index',
        ),
      ],
    );

    if (!mounted || action == null) return;
    switch (action) {
      case 'upload_file':
        await _handleUpload(controller);
      case 'upload_folder':
        await _handleUploadFolder(controller);
      case 'new_folder':
        await _showNewFolderDialog(controller);
      case 'select_all':
        _selectAll(controller);
      case 'toggle_view':
        controller.toggleViewMode();
      case 'sync':
        await controller.pushIndexToTelegram();
    }
  }

  Widget _buildItemsView(DriveController controller) {
    final items = controller.items;
    final isWide = MediaQuery.of(context).size.width >= 820;
    final view = controller.gridView
        ? GridView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(
              isWide ? 16 : 14,
              isWide ? 16 : 8,
              isWide ? 16 : 14,
              isWide ? 24 : 104,
            ),
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: isWide ? 230 : 200,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              childAspectRatio: isWide ? 1.08 : 0.94,
            ),
            itemCount: items.length,
            itemBuilder: (context, index) =>
                _buildTile(controller, items[index]),
          )
        : ListView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(
              isWide ? 16 : 14,
              isWide ? 10 : 6,
              isWide ? 16 : 14,
              isWide ? 88 : 104,
            ),
            itemCount: items.length,
            itemBuilder: (context, index) =>
                _buildTile(controller, items[index]),
          );

    return RefreshIndicator(
      onRefresh: () => controller.syncFromTelegramIfNewer(manual: true),
      child: view,
    );
  }

  void _openMediaPreview(DriveController controller, DriveItem item) {
    if (MediaViewerScreen.isPdf(item) ||
        MediaViewerScreen.isSpreadsheet(item)) {
      Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => MediaViewerScreen(
            items: [item],
            initialIndex: 0,
            onDownload: (current) => _handleDownload(controller, current),
            onShowDetails: (current) => _showDetailsDialog(current),
          ),
        ),
      );
      return;
    }

    final mediaItems = controller.items
        .where((e) =>
            MediaViewerScreen.canPreview(e) &&
            !MediaViewerScreen.isPdf(e) &&
            !MediaViewerScreen.isSpreadsheet(e))
        .toList();
    final initialIndex = mediaItems.indexWhere((e) => e.id == item.id);
    if (mediaItems.isEmpty || initialIndex == -1) {
      _showDetailsDialog(item);
      return;
    }

    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => MediaViewerScreen(
          items: mediaItems,
          initialIndex: initialIndex,
          onDownload: (current) => _handleDownload(controller, current),
          onShowDetails: (current) => _showDetailsDialog(current),
        ),
      ),
    );
  }

  Future<void> _showBulkContextMenu(
    DriveController controller,
    List<DriveItem> selectedItems,
    Offset globalPosition,
  ) async {
    final count = selectedItems.length;
    final hasFiles = selectedItems.any((i) => i.isFile);
    final action = await showFerroContextMenu<String>(
      context: context,
      globalPosition: globalPosition,
      header: '$count items selected',
      headerIcon: Icons.checklist_rounded,
      entries: controller.viewingTrash
          ? const [
              FerroMenuEntry(
                value: 'restore',
                icon: Icons.restore_from_trash_rounded,
                label: 'Restore selected',
              ),
              FerroMenuEntry(
                value: 'clear',
                icon: Icons.close_rounded,
                label: 'Clear selection',
              ),
              FerroMenuEntry(
                value: 'delete_forever',
                icon: Icons.delete_forever_outlined,
                label: 'Delete forever',
                destructive: true,
                dividerBefore: true,
              ),
            ]
          : [
              if (hasFiles)
                const FerroMenuEntry(
                  value: 'download',
                  icon: Icons.download_rounded,
                  label: 'Download files',
                ),
              const FerroMenuEntry(
                value: 'move',
                icon: Icons.drive_file_move_outlined,
                label: 'Move selected',
              ),
              const FerroMenuEntry(
                value: 'clear',
                icon: Icons.close_rounded,
                label: 'Clear selection',
              ),
              const FerroMenuEntry(
                value: 'trash',
                icon: Icons.delete_outline_rounded,
                label: 'Move to Trash',
                destructive: true,
                dividerBefore: true,
              ),
            ],
    );

    if (!mounted || action == null) return;
    switch (action) {
      case 'download':
        await _handleDownloadMultiple(controller, selectedItems);
      case 'move':
        await _showMoveMultipleDialog(controller, selectedItems);
      case 'trash':
        await _confirmMoveMultipleToTrash(controller, selectedItems);
      case 'restore':
        await controller.restoreItems(selectedItems);
        if (mounted) _clearSelection();
      case 'delete_forever':
        await _confirmDeleteMultipleForever(controller, selectedItems);
      case 'clear':
        _clearSelection();
    }
  }

  void _handleItemAction(
    DriveController controller,
    DriveItem item,
    DriveItemAction action,
  ) {
    switch (action) {
      case DriveItemAction.open:
        if (item.isFolder) {
          _clearSelection();
          controller.openFolder(item);
        } else if (MediaViewerScreen.canPreview(item)) {
          _openMediaPreview(controller, item);
        }
      case DriveItemAction.select:
        _toggleSelection(item, visibleItems: controller.items);
      case DriveItemAction.download:
        _handleDownload(controller, item);
      case DriveItemAction.rename:
        _showRenameDialog(controller, item);
      case DriveItemAction.move:
        _showMoveDialog(controller, item);
      case DriveItemAction.details:
        _showDetailsDialog(item);
      case DriveItemAction.delete:
        _confirmMoveToTrash(controller, item);
      case DriveItemAction.restore:
        controller.restoreItem(item);
      case DriveItemAction.deleteForever:
        _confirmDeleteForever(controller, item);
    }
  }

  Widget _buildTile(DriveController controller, DriveItem item) {
    final thumb = controller.getCachedThumbnail(item);
    if (thumb == null &&
        MediaViewerScreen.canPreview(item) &&
        !MediaViewerScreen.isSpreadsheet(item)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) controller.ensureThumbnail(item);
      });
    }
    final isSelected = _selectedIds.contains(item.id);
    final selectedItems = _selectedItems(controller);
    final inSelectionMode = selectedItems.isNotEmpty;

    return DriveItemTile(
      item: item,
      gridMode: controller.gridView,
      inTrash: controller.viewingTrash,
      thumbnailFile: thumb,
      selected: isSelected,
      selectionMode: inSelectionMode,
      onToggleSelect: () => _toggleSelection(
        item,
        visibleItems: controller.items,
        range: HardwareKeyboard.instance.isShiftPressed,
      ),
      onLongPress: () {
        HapticFeedback.selectionClick();
        _toggleSelection(item, visibleItems: controller.items);
      },
      onSecondaryTap: (globalPosition) {
        if (isSelected && selectedItems.length > 1) {
          _showBulkContextMenu(controller, selectedItems, globalPosition);
        } else {
          showDriveItemContextMenu(
            context: context,
            globalPosition: globalPosition,
            item: item,
            inTrash: controller.viewingTrash,
            onAction: (action) => _handleItemAction(controller, item, action),
          );
        }
      },
      onTap: () {
        final ctrlPressed = HardwareKeyboard.instance.isControlPressed ||
            HardwareKeyboard.instance.isMetaPressed;
        final shiftPressed = HardwareKeyboard.instance.isShiftPressed;

        if (shiftPressed || ctrlPressed || inSelectionMode) {
          _toggleSelection(
            item,
            visibleItems: controller.items,
            range: shiftPressed,
          );
          return;
        }

        if (controller.viewingTrash) {
          _showDetailsDialog(item);
        } else if (item.isFolder) {
          _clearSelection();
          controller.openFolder(item);
        } else if (MediaViewerScreen.canPreview(item)) {
          _openMediaPreview(controller, item);
        } else {
          _showDetailsDialog(item);
        }
      },
      onAction: (action) => _handleItemAction(controller, item, action),
    );
  }
}
