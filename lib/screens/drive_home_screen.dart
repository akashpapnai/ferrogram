import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

import '../models/drive_item.dart';
import '../models/transfer_task.dart';
import '../services/docx_codec.dart';
import '../services/format_utils.dart';
import '../services/pptx_codec.dart';
import '../services/xlsx_codec.dart';
import '../services/zip_service.dart';
import '../state/drive_controller.dart';
import '../theme/app_theme.dart';
import '../widgets/context_menu.dart';
import '../widgets/drawer_edge_peek.dart';
import '../widgets/drive_item_tile.dart';
import '../widgets/empty_state.dart';
import '../widgets/ferrogram_logo.dart';
import '../widgets/mini_audio_player.dart';
import '../widgets/text_input_dialog.dart';
import '../widgets/vault_unlock_dialog.dart';
import 'docx_editor_screen.dart';
import 'markdown_editor_screen.dart';
import 'media_viewer_screen.dart';
import 'media_timeline_screen.dart';
import 'pptx_editor_screen.dart';
import 'settings_screen.dart';
import 'storage_screen.dart';
import 'transfers_sheet.dart';
import 'xlsx_editor_screen.dart';

class DriveHomeScreen extends StatefulWidget {
  const DriveHomeScreen({super.key});

  @override
  State<DriveHomeScreen> createState() => _DriveHomeScreenState();
}

class _DriveHomeScreenState extends State<DriveHomeScreen>
    with WidgetsBindingObserver {
  static const MethodChannel _androidDropChannel = MethodChannel(
    'com.ferrogram.ferrogram/android_drop',
  );
  static const MethodChannel _appRetainChannel = MethodChannel(
    'com.ferrogram.ferrogram/app_retain',
  );
  static const MethodChannel _shortcutChannel = MethodChannel(
    'com.ferrogram.ferrogram/launcher_shortcuts',
  );

  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _searchCtrl = TextEditingController();
  final _searchFocusNode = FocusNode();
  final _keyboardFocusNode = FocusNode();
  final _itemsScrollCtrl = ScrollController();
  final _itemsAreaKey = GlobalKey();
  final Map<String, GlobalKey> _itemKeys = <String, GlobalKey>{};
  final Set<String> _selectedIds = <String>{};
  String? _selectionAnchorId;
  bool _isDragging = false;
  bool _handlingShare = false;
  final List<List<SharedMediaFile>> _pendingShares = [];
  bool _internalDragActive = false;
  Offset? _internalDragGlobalPos;
  Timer? _internalDragAutoScrollTimer;
  DriveController? _shortcutController;
  int? _publishedShortcutStarCount;
  StreamSubscription<List<SharedMediaFile>>? _shareSub;

  // Rubber-band (marquee) mouse selection state (Windows Explorer / Google Drive style).
  int? _marqueePointerId;
  Offset? _marqueeDownLocal;
  Offset? _marqueeStartContent;
  Offset? _marqueeCurrentLocal;
  final ValueNotifier<Rect?> _marqueeRectNotifier = ValueNotifier<Rect?>(null);
  bool _marqueeActive = false;
  bool _marqueeSuppressTap = false;
  bool _marqueeAdditive = false;
  Set<String> _marqueeBaseSelection = <String>{};
  final Map<String, Rect> _marqueeItemRects = <String, Rect>{};
  Timer? _marqueeAutoScrollTimer;
  static const double _marqueeDragThreshold = 6.0;
  static const double _autoScrollEdgePx = 48.0;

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
      final allSelected = items.every((item) => _selectedIds.contains(item.id));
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
        final anchorIndex = visibleItems.indexWhere(
          (e) => e.id == _selectionAnchorId,
        );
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
    final isCtrlOrMeta =
        HardwareKeyboard.instance.isControlPressed ||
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

    // Mini audio player keyboard shortcuts (only when no text field is focused
    // and no modifier key like Ctrl/Meta/Alt is held).
    final isAltPressed = HardwareKeyboard.instance.isAltPressed;
    final isShiftPressed = HardwareKeyboard.instance.isShiftPressed;
    if (controller.audioPlayback.hasActiveTrack &&
        !_isTextFieldFocused &&
        !isCtrlOrMeta &&
        !isAltPressed) {
      final audio = controller.audioPlayback;
      if (key == LogicalKeyboardKey.space ||
          key == LogicalKeyboardKey.keyK ||
          key == LogicalKeyboardKey.mediaPlayPause) {
        unawaited(audio.togglePlayPause());
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.mediaTrackNext ||
          key == LogicalKeyboardKey.keyN ||
          (isShiftPressed && key == LogicalKeyboardKey.arrowRight)) {
        unawaited(audio.next());
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.mediaTrackPrevious ||
          key == LogicalKeyboardKey.keyP ||
          (isShiftPressed && key == LogicalKeyboardKey.arrowLeft)) {
        unawaited(audio.previous());
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowLeft ||
          key == LogicalKeyboardKey.keyJ) {
        unawaited(audio.seekBy(const Duration(seconds: -10)));
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowRight ||
          key == LogicalKeyboardKey.keyL) {
        unawaited(audio.seekBy(const Duration(seconds: 10)));
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowUp) {
        unawaited(audio.adjustVolume(0.1));
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        unawaited(audio.adjustVolume(-0.1));
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyM) {
        unawaited(audio.toggleMute());
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyS) {
        audio.toggleShuffle();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyR) {
        audio.cycleRepeatMode();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.bracketLeft) {
        unawaited(audio.stepSpeed(-1));
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.bracketRight) {
        unawaited(audio.stepSpeed(1));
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
      _shortcutChannel.setMethodCallHandler(_handleAndroidShortcutCall);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_drainPendingAndroidDrops());
        unawaited(_initializeAndroidShortcuts());
      });
    }
  }

  Future<void> _initializeAndroidShortcuts() async {
    if (!mounted) return;
    final controller = context.read<DriveController>();
    _shortcutController = controller;
    controller.addListener(_onShortcutControllerChanged);
    await _publishAndroidShortcuts();

    final pending = await _shortcutChannel.invokeMapMethod<String, dynamic>(
      'getPendingShortcut',
    );
    if (pending != null) {
      await _handleAndroidShortcut(Map<String, dynamic>.from(pending));
    }
  }

  void _onShortcutControllerChanged() {
    final controller = _shortcutController;
    if (controller == null ||
        controller.starredCount == _publishedShortcutStarCount) {
      return;
    }
    unawaited(_publishAndroidShortcuts());
  }

  Future<void> _publishAndroidShortcuts() async {
    final controller = _shortcutController;
    if (!mounted || controller == null) return;

    final starredCount = controller.starredCount;
    if (starredCount == _publishedShortcutStarCount) return;
    _publishedShortcutStarCount = starredCount;

    final folders = await controller.listStarredFolders();
    if (!mounted) return;
    await _shortcutChannel.invokeMethod<void>('updateShortcuts', {
      'folders': [
        for (final folder in folders.take(3))
          {'id': folder.id, 'title': folder.name},
      ],
    });
  }

  Future<void> _handleAndroidShortcutCall(MethodCall call) async {
    if (!mounted || call.method != 'openShortcut' || call.arguments is! Map) {
      return;
    }
    await _handleAndroidShortcut(
      Map<String, dynamic>.from(call.arguments as Map),
    );
  }

  Future<void> _handleAndroidShortcut(Map<String, dynamic> shortcut) async {
    final controller = _shortcutController ?? context.read<DriveController>();
    while (mounted && controller.initializing) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (!mounted) return;

    switch (shortcut['action']) {
      case 'upload':
        await _handleUpload(controller);
      case 'open_folder':
        final folderId = shortcut['folderId'];
        if (folderId is! String || folderId.isEmpty) return;
        final folders = await controller.listAllFolders();
        final matchingFolders = folders.where((item) => item.id == folderId);
        final folder = matchingFolders.isEmpty ? null : matchingFolders.first;
        if (!mounted) return;
        if (folder == null) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('That folder is no longer available.'),
            ),
          );
        } else {
          await controller.openFolder(folder);
        }
      case 'open_transfers':
        _openTransfers();
    }
  }

  Future<void> _drainPendingAndroidDrops() async {
    if (!mounted) return;
    try {
      final raw = await _androidDropChannel.invokeListMethod<dynamic>(
        'drainPendingDrops',
      );
      if (!mounted || raw == null || raw.isEmpty) return;
      final paths = raw.whereType<String>().where((s) => s.isNotEmpty).toList();
      if (paths.isNotEmpty) {
        await _processAndroidDroppedFiles(paths);
      }
    } catch (_) {}
  }

  Future<void> _handleAndroidDropCall(MethodCall call) async {
    if (!mounted) return;
    final controller = context.read<DriveController>();

    switch (call.method) {
      case 'onDragEntered':
        if (!controller.viewingTrash && !_isDragging) {
          setState(() => _isDragging = true);
        }
      case 'onDragExited':
        if (_isDragging) setState(() => _isDragging = false);
      case 'onDropCopying':
        if (_isDragging) setState(() => _isDragging = false);
        final args = call.arguments;
        final count = args is Map ? (args['count'] as int? ?? 1) : 1;
        if (!controller.viewingTrash) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Preparing $count dropped ${count == 1 ? 'file' : 'files'}…',
              ),
              duration: const Duration(seconds: 2),
            ),
          );
        }
      case 'onDropError':
        if (_isDragging) setState(() => _isDragging = false);
        final message = call.arguments is String
            ? call.arguments as String
            : 'Could not read dropped file.';
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
      case 'onFilesDropped':
        if (_isDragging) setState(() => _isDragging = false);
        final rawPaths = call.arguments;
        if (rawPaths is List) {
          final paths = rawPaths
              .whereType<String>()
              .where((s) => s.isNotEmpty)
              .toList();
          if (paths.isNotEmpty) {
            await _processAndroidDroppedFiles(paths);
          }
        }
    }
  }

  Future<void> _processAndroidDroppedFiles(List<String> paths) async {
    if (!mounted || paths.isEmpty) return;
    final controller = context.read<DriveController>();
    if (controller.viewingTrash) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Open a folder (not Trash) to upload dropped files.'),
        ),
      );
      await _cleanupAndroidDropTempFiles(paths);
      return;
    }

    final activeRoute = ModalRoute.of(context)?.isCurrent ?? true;
    try {
      await controller.uploadLocalFiles(
        paths,
        useCurrentFolder: true,
        onConflict: activeRoute ? _promptDuplicateConflict : null,
      );
    } finally {
      await _cleanupAndroidDropTempFiles(paths);
    }
  }

  Future<void> _cleanupAndroidDropTempFiles(List<String> paths) async {
    for (final filePath in paths) {
      try {
        if (!filePath.contains(
          '${Platform.pathSeparator}ferrogram_drops${Platform.pathSeparator}',
        )) {
          continue;
        }
        final file = File(filePath);
        if (await file.exists()) {
          await file.delete();
        }
      } catch (_) {}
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
    if (!mounted || shared.isEmpty) return;
    if (_handlingShare) {
      // Queue incoming shares instead of dropping them while the picker is open.
      _pendingShares.add(List<SharedMediaFile>.from(shared));
      return;
    }

    _handlingShare = true;
    final queue = <List<SharedMediaFile>>[shared];
    try {
      while (mounted && queue.isNotEmpty) {
        final batch = queue.removeAt(0);
        await _processSingleShareBatch(batch);
        if (_pendingShares.isNotEmpty) {
          queue.addAll(_pendingShares);
          _pendingShares.clear();
        }
      }
    } finally {
      _handlingShare = false;
    }
  }

  Future<void> _processSingleShareBatch(List<SharedMediaFile> shared) async {
    final filePaths = shared
        .where(
          (s) =>
              s.type == SharedMediaType.file ||
              s.type == SharedMediaType.image ||
              s.type == SharedMediaType.video,
        )
        .map((s) => s.path)
        .where((path) => path.isNotEmpty)
        .toList();

    if (filePaths.isEmpty) {
      await ReceiveSharingIntent.instance.reset().catchError((Object _) {});
      return;
    }

    try {
      final controller = context.read<DriveController>();
      final destination = await _promptShareDestinationFolder(
        controller,
        filePaths,
      );
      await ReceiveSharingIntent.instance.reset().catchError((Object _) {});
      if (!mounted || destination == null || !destination.confirmed) return;

      final looseFiles = <String>[];
      for (final filePath in filePaths) {
        final type = await FileSystemEntity.type(filePath, followLinks: false);
        if (type == FileSystemEntityType.directory) {
          await controller.uploadLocalFolder(
            filePath,
            parentId: destination.folderId,
            useCurrentFolder: false,
            onConflict: _promptDuplicateConflict,
          );
        } else if (type == FileSystemEntityType.file) {
          looseFiles.add(filePath);
        }
      }
      if (looseFiles.isNotEmpty) {
        await controller.uploadLocalFiles(
          looseFiles,
          parentId: destination.folderId,
          useCurrentFolder: false,
          onConflict: _promptDuplicateConflict,
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not upload shared file: $e')),
        );
      }
    } finally {
      // Always clean up copied share temp files (both completed and cancelled).
      await _cleanupSharedTempFiles(filePaths);
    }
  }

  Future<void> _cleanupSharedTempFiles(List<String> paths) async {
    final marker =
        '${Platform.pathSeparator}ferrogram_shares${Platform.pathSeparator}';
    for (final filePath in paths) {
      try {
        if (!filePath.contains(marker)) continue;
        final file = File(filePath);
        final parent = file.parent;
        if (await file.exists()) {
          await file.delete();
        }
        if (await parent.exists() && parent.path.contains(marker)) {
          await parent.delete();
        }
      } catch (_) {}
    }
  }

  Future<({bool confirmed, String? folderId})?> _promptShareDestinationFolder(
    DriveController controller,
    List<String> filePaths,
  ) async {
    var folders = await controller.listAllFolders();
    if (!mounted) return null;

    final titleText = filePaths.length == 1
        ? 'Upload "${p.basename(filePaths.first)}"'
        : 'Upload ${filePaths.length} shared files';

    final byId = <String, DriveItem>{for (final f in folders) f.id: f};
    final childrenByParent = <String?, List<DriveItem>>{};
    void rebuildIndex(List<DriveItem> source) {
      byId
        ..clear()
        ..addEntries(source.map((f) => MapEntry(f.id, f)));
      childrenByParent.clear();
      for (final f in source) {
        final parentKey = byId.containsKey(f.parentId) ? f.parentId : null;
        childrenByParent.putIfAbsent(parentKey, () => []).add(f);
      }
      for (final list in childrenByParent.values) {
        list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      }
    }

    rebuildIndex(folders);

    List<DriveItem> buildPath(String? folderId) {
      final trail = <DriveItem>[];
      final seen = <String>{};
      var cur = folderId;
      while (cur != null && seen.add(cur)) {
        final node = byId[cur];
        if (node == null) break;
        trail.add(node);
        cur = node.parentId;
      }
      return trail.reversed.toList();
    }

    String? browsedFolderId = controller.viewingTrash
        ? null
        : controller.currentFolderId;
    if (browsedFolderId != null && !byId.containsKey(browsedFolderId)) {
      browsedFolderId = null;
    }

    return showDialog<({bool confirmed, String? folderId})>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final theme = Theme.of(ctx);
          final trail = buildPath(browsedFolderId);
          final visibleFolders =
              childrenByParent[browsedFolderId] ?? const <DriveItem>[];
          final currentLabel = trail.isEmpty
              ? 'My Drive (Root)'
              : trail.last.name;

          return AlertDialog(
            title: Row(
              children: [
                Icon(
                  Icons.cloud_upload_outlined,
                  color: theme.colorScheme.primary,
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
              width: 380,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 380),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        if (browsedFolderId != null)
                          IconButton(
                            tooltip: 'Up one folder',
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.arrow_back_rounded, size: 20),
                            onPressed: () {
                              final parent = byId[browsedFolderId]?.parentId;
                              setDialogState(() {
                                browsedFolderId =
                                    byId.containsKey(parent) ? parent : null;
                              });
                            },
                          ),
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                InkWell(
                                  borderRadius: BorderRadius.circular(8),
                                  onTap: browsedFolderId == null
                                      ? null
                                      : () => setDialogState(
                                            () => browsedFolderId = null,
                                          ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 4,
                                    ),
                                    child: Text(
                                      'My Drive',
                                      style: theme.textTheme.labelMedium
                                          ?.copyWith(
                                            color: browsedFolderId == null
                                                ? theme.colorScheme.primary
                                                : theme.colorScheme.onSurface
                                                      .withValues(alpha: 0.7),
                                            fontWeight: browsedFolderId == null
                                                ? FontWeight.w700
                                                : FontWeight.w500,
                                          ),
                                    ),
                                  ),
                                ),
                                for (var i = 0; i < trail.length; i++) ...[
                                  Icon(
                                    Icons.chevron_right_rounded,
                                    size: 16,
                                    color: theme.colorScheme.onSurface
                                        .withValues(alpha: 0.45),
                                  ),
                                  InkWell(
                                    borderRadius: BorderRadius.circular(8),
                                    onTap: i == trail.length - 1
                                        ? null
                                        : () => setDialogState(
                                              () =>
                                                  browsedFolderId = trail[i].id,
                                            ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 4,
                                      ),
                                      child: Text(
                                        trail[i].name,
                                        style: theme.textTheme.labelMedium
                                            ?.copyWith(
                                              color: i == trail.length - 1
                                                  ? theme.colorScheme.primary
                                                  : theme.colorScheme.onSurface
                                                        .withValues(alpha: 0.7),
                                              fontWeight: i == trail.length - 1
                                                  ? FontWeight.w700
                                                  : FontWeight.w500,
                                            ),
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const Divider(height: 12),
                    Flexible(
                      child: visibleFolders.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: 20,
                                horizontal: 8,
                              ),
                              child: Text(
                                'No subfolders in "$currentLabel". Tap "Upload here" to save here.',
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodySmall,
                              ),
                            )
                          : ListView.builder(
                              shrinkWrap: true,
                              itemCount: visibleFolders.length,
                              itemBuilder: (_, index) {
                                final folder = visibleFolders[index];
                                final subCount =
                                    childrenByParent[folder.id]?.length ?? 0;
                                return ListTile(
                                  leading: Icon(
                                    Icons.folder_rounded,
                                    color: theme.colorScheme.primary,
                                  ),
                                  title: Text(
                                    folder.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: subCount > 0
                                      ? Text(
                                          '$subCount ${subCount == 1 ? 'subfolder' : 'subfolders'}',
                                          style: theme.textTheme.bodySmall,
                                        )
                                      : null,
                                  trailing: const Icon(
                                    Icons.chevron_right_rounded,
                                    size: 20,
                                  ),
                                  onTap: () => setDialogState(
                                    () => browsedFolderId = folder.id,
                                  ),
                                );
                              },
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
                  final newName = await showFerroTextInputDialog(
                    context: ctx,
                    title: 'New folder in $currentLabel',
                    labelText: 'Folder name',
                    hintText: 'e.g. Shared',
                    confirmLabel: 'Create',
                  );
                  if (newName != null && newName.trim().isNotEmpty) {
                    final created = await controller.createFolder(
                      newName,
                      parentId: browsedFolderId,
                      useCurrentFolder: false,
                    );
                    if (created != null && ctx.mounted) {
                      folders = [...folders, created];
                      rebuildIndex(folders);
                      setDialogState(() {
                        browsedFolderId = created.id;
                      });
                    }
                  }
                },
                icon: const Icon(Icons.create_new_folder_outlined),
                label: const Text('New folder'),
              ),
              FilledButton.icon(
                onPressed: () => Navigator.pop(ctx, (
                  confirmed: true,
                  folderId: browsedFolderId,
                )),
                icon: const Icon(Icons.upload_rounded, size: 18),
                label: const Text('Upload here'),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (Platform.isAndroid) {
      _shortcutController?.removeListener(_onShortcutControllerChanged);
      _shortcutChannel.setMethodCallHandler(null);
      unawaited(
        _androidDropChannel
            .invokeMethod<void>('detach')
            .catchError((Object _) {}),
      );
      _androidDropChannel.setMethodCallHandler(null);
    }
    _shareSub?.cancel();
    _marqueeAutoScrollTimer?.cancel();
    _internalDragAutoScrollTimer?.cancel();
    _marqueeSuppressTapTimer?.cancel();
    _marqueeRectNotifier.dispose();
    _itemsScrollCtrl.dispose();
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
    if (!mounted) return DuplicateResolution.skip;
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
    final paths = files
        .map((f) => f.path)
        .whereType<String>()
        .where((path) => path.isNotEmpty)
        .toList();
    if (paths.isEmpty) return;
    await controller.uploadLocalFiles(
      paths,
      onConflict: _promptDuplicateConflict,
    );
  }

  Future<void> _handleUploadFolder(DriveController controller) async {
    Uri? dirUri;
    try {
      dirUri = await FilePicker.pickDirectory(
        dialogTitle: 'Choose folder to upload',
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not pick folder: $e')));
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
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.85,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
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
                const SizedBox(height: 14),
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
                    const SizedBox(width: 10),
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
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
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
                    const SizedBox(width: 10),
                    Expanded(
                      child: _buildSheetActionTile(
                        theme: theme,
                        icon: Icons.article_rounded,
                        label: 'Word doc',
                        color: const Color(0xFF2B7CD3),
                        onTap: () {
                          Navigator.pop(ctx);
                          _openNewWordDocument();
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: _buildSheetActionTile(
                        theme: theme,
                        icon: Icons.table_chart_rounded,
                        label: 'Excel sheet',
                        color: const Color(0xFF1D6F42),
                        onTap: () {
                          Navigator.pop(ctx);
                          _openNewSpreadsheet();
                        },
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _buildSheetActionTile(
                        theme: theme,
                        icon: Icons.slideshow_rounded,
                        label: 'PowerPoint',
                        color: const Color(0xFFD24726),
                        onTap: () {
                          Navigator.pop(ctx);
                          _openNewPresentation();
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: _buildSheetActionTile(
                        theme: theme,
                        icon: Icons.description_outlined,
                        label: 'Markdown',
                        color: const Color(0xFF7C3AED),
                        onTap: () {
                          Navigator.pop(ctx);
                          _openNewMarkdownDocument();
                        },
                      ),
                    ),
                    const SizedBox(width: 10),
                    const Expanded(child: SizedBox.shrink()),
                  ],
                ),
              ],
            ),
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
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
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

    final looseFiles = <String>[];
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
        looseFiles.add(path);
      }
    }
    if (looseFiles.isNotEmpty) {
      await controller.uploadLocalFiles(
        looseFiles,
        onConflict: _promptDuplicateConflict,
      );
    }
  }

  Future<void> _handleOpenWith(
    DriveController controller,
    DriveItem item,
  ) async {
    final control = TransferControl();
    var dialogOpen = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(
          Platform.isAndroid ? 'Preparing to share…' : 'Opening file…',
        ),
        content: Row(
          children: [
            const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                item.encrypted
                    ? 'Downloading & decrypting "${item.name}"…'
                    : 'Downloading "${item.name}"…',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              control.cancel();
              Navigator.of(ctx).pop();
            },
            child: const Text('Cancel'),
          ),
        ],
      ),
    ).then((_) => dialogOpen = false);

    try {
      final file = await controller.downloadItemToCache(item, control: control);
      if (dialogOpen && mounted) {
        Navigator.of(context, rootNavigator: false).pop();
      }
      if (!mounted) return;
      if (Platform.isAndroid) {
        await _appRetainChannel.invokeMethod<void>('shareFile', {
          'path': file.path,
          'mimeType': item.mimeType ?? '*/*',
          'title': 'Share "${item.name}"',
        });
      } else if (Platform.isLinux) {
        await Process.run('xdg-open', [file.path]);
      } else if (Platform.isMacOS) {
        await Process.run('open', [file.path]);
      } else if (Platform.isWindows) {
        await Process.run('cmd', ['/c', 'start', '', file.path]);
      }
    } on TransferCancelledException {
      // User cancelled cleanly.
    } catch (e) {
      if (dialogOpen && mounted) {
        Navigator.of(context, rootNavigator: false).pop();
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open "${item.name}": $e')),
      );
    }
  }

  Future<void> _showEditTagsDialog(
    DriveController controller,
    DriveItem item,
  ) async {
    final current = [...item.tags];
    final existingAll = controller.availableTags;
    final inputCtrl = TextEditingController();

    final saved = await showDialog<List<String>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          void addTag(String raw) {
            final clean = raw.trim().replaceAll('#', '');
            if (clean.isEmpty) return;
            if (!current.any((t) => t.toLowerCase() == clean.toLowerCase())) {
              setDialogState(() {
                current.add(clean);
                inputCtrl.clear();
              });
            } else {
              inputCtrl.clear();
            }
          }

          final suggestions = existingAll
              .where(
                (t) => !current.any((c) => c.toLowerCase() == t.toLowerCase()),
              )
              .toList();

          return AlertDialog(
            title: Text('Tags · ${item.name}'),
            content: SizedBox(
              width: 380,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: inputCtrl,
                          autofocus: true,
                          decoration: const InputDecoration(
                            hintText: 'Add a tag (e.g. work, tax-2026)',
                            prefixText: '#',
                          ),
                          onSubmitted: addTag,
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filledTonal(
                        onPressed: () => addTag(inputCtrl.text),
                        icon: const Icon(Icons.add_rounded),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  if (current.isEmpty)
                    Text(
                      'No tags yet.',
                      style: Theme.of(ctx).textTheme.bodySmall,
                    )
                  else
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final t in current)
                          InputChip(
                            label: Text('#$t'),
                            onDeleted: () =>
                                setDialogState(() => current.remove(t)),
                          ),
                      ],
                    ),
                  if (suggestions.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Text(
                      'Existing tags',
                      style: Theme.of(ctx).textTheme.labelSmall,
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final s in suggestions.take(12))
                          ActionChip(
                            label: Text('#$s'),
                            onPressed: () => addTag(s),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, current),
                child: const Text('Save'),
              ),
            ],
          );
        },
      ),
    );
    Future<void>.delayed(const Duration(milliseconds: 350), inputCtrl.dispose);
    if (saved == null || !mounted) return;
    await controller.setItemTags(item, saved);
  }

  Future<void> _showFolderColorDialog(
    DriveController controller,
    DriveItem folder,
  ) async {
    const palette = <({String label, String hex})>[
      (label: 'Amber', hex: '#F5B301'),
      (label: 'Blue', hex: '#58A6FF'),
      (label: 'Green', hex: '#3FB950'),
      (label: 'Teal', hex: '#2AB7A9'),
      (label: 'Purple', hex: '#A371F7'),
      (label: 'Pink', hex: '#EC6CB9'),
      (label: 'Coral', hex: '#E07A3F'),
      (label: 'Red', hex: '#F85149'),
    ];

    final picked = await showDialog<String?>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Folder color · ${folder.name}'),
        content: Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final entry in palette)
              InkWell(
                borderRadius: BorderRadius.circular(24),
                onTap: () => Navigator.pop(ctx, entry.hex),
                child: Tooltip(
                  message: entry.label,
                  child: Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: parseFolderColorHex(entry.hex),
                      shape: BoxShape.circle,
                      border: folder.colorHex?.toUpperCase() == entry.hex
                          ? Border.all(color: Colors.white, width: 3)
                          : null,
                    ),
                    child: folder.colorHex?.toUpperCase() == entry.hex
                        ? const Icon(Icons.check_rounded, color: Colors.white)
                        : null,
                  ),
                ),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, ''),
            child: const Text('Reset default'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    await controller.setFolderColor(folder, picked.isEmpty ? null : picked);
  }

  Future<void> _handleDownload(
    DriveController controller,
    DriveItem item,
  ) async {
    await _handleDownloadMultiple(controller, [item]);
  }

  Future<void> _handleDownloadFolderAsZip(
    DriveController controller,
    DriveItem folder,
  ) async {
    final entries = await controller.collectFolderFilesForZip(folder);
    if (!mounted) return;
    if (entries.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Folder "${folder.name}" has no files to zip.')),
      );
      return;
    }

    final totalBytes = entries.fold<int>(0, (s, e) => s + e.item.size);
    final isLarge = totalBytes >= ZipService.warnFolderZipBytes;
    final hasEncrypted = entries.any((e) => e.item.encrypted);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Download "${folder.name}.zip"?'),
        content: Text(
          '${entries.length} ${entries.length == 1 ? 'file' : 'files'} · '
          '${FormatUtils.formatBytes(totalBytes)}'
          '${isLarge ? '\n\nLarge folder warning: this will download and compress a lot of data. Make sure you have enough free disk space.' : ''}'
          '${hasEncrypted ? '\n\nEncrypted files inside this folder will be decrypted locally before adding to the ZIP.' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.folder_zip_outlined),
            label: const Text('Create ZIP'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final safeZipName =
        '${folder.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')}.zip';
    String? targetDir;
    try {
      final dirUri = await FilePicker.pickDirectory(
        dialogTitle: 'Choose folder to save "$safeZipName"',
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

    final savePath = p.join(targetDir, safeZipName);
    if (!mounted) return;
    await controller.downloadFolderAsZip(folder, savePath);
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
      final dirUri = await FilePicker.pickDirectory(dialogTitle: dialogTitle);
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

    if (!mounted) return;
    if (_selectionMode) _clearSelection();

    final entries = [
      for (final file in files)
        (item: file, savePath: p.join(targetDir, file.name)),
    ];
    await controller.downloadItems(entries);
  }

  Future<void> _showNewFolderDialog(DriveController controller) async {
    final name = await showFerroTextInputDialog(
      context: context,
      title: 'New folder',
      labelText: 'Folder name',
      hintText: 'e.g. Photos',
      confirmLabel: 'Create',
    );
    if (name != null && name.trim().isNotEmpty) {
      await controller.createFolder(name);
    }
  }

  Future<void> _showRenameDialog(
    DriveController controller,
    DriveItem item,
  ) async {
    final name = await showFerroTextInputDialog(
      context: context,
      title: 'Rename ${item.isFolder ? 'folder' : 'file'}',
      labelText: 'New name',
      initialValue: item.name,
      confirmLabel: 'Rename',
    );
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
    final blockedIds = await controller.collectSubtreeIds(
      items.where((i) => i.isFolder),
    );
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
                    onTap: () => Navigator.pop(ctx, (
                      selected: true,
                      parentId: folder.id,
                    )),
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
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _detailRow(
                'Type',
                item.isFolder ? 'Folder' : (item.mimeType ?? 'File'),
              ),
              if (item.isFile) ...[
                _detailRow('Size', FormatUtils.formatBytes(item.size)),
                _detailRow('Chunks', '${item.chunks.length}'),
                _detailRow(
                  'Encryption',
                  item.encrypted ? 'AES-256-GCM' : 'None',
                ),
                _detailRow(
                  'Telegram Msg IDs',
                  item.chunks.length > 20
                      ? '${item.chunks.take(20).map((c) => '#${c.messageId}').join(', ')} (+${item.chunks.length - 20} more)'
                      : item.chunks.map((c) => '#${c.messageId}').join(', '),
                ),
              ],
              _detailRow('Created', FormatUtils.formatDate(item.createdAt)),
              _detailRow('Updated', FormatUtils.formatDate(item.updatedAt)),
            ],
          ),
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

    if (confirmed == true && mounted) {
      _clearSelection();
      await controller.emptyTrash();
    }
  }

  void _openTransfers() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 680),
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
    final screenSize = MediaQuery.of(context).size;
    final isWide = screenSize.width >= 820;
    final isCompactHeight = screenSize.height < 540;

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
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(controller.statusMessage!)));
        controller.clearStatus();
      }
    });

    final isDark = theme.brightness == Brightness.dark;
    final sidebarBg = isDark ? const Color(0xFF10151E) : Colors.white;
    final sidebar = _buildSidebar(
      controller,
      theme,
      isWide: isWide,
      compact: isCompactHeight,
    );
    final selectedItems = _selectedItems(controller);
    final selectionActive = selectedItems.isNotEmpty;
    final hasSearch = controller.searchQuery.isNotEmpty;
    final inSubfolder =
        !controller.viewingTrash && controller.breadcrumbs.length > 1;
    final hasInternalBack =
        selectionActive || hasSearch || controller.viewingTrash || inSubfolder;
    final allSelected =
        controller.items.isNotEmpty &&
        selectedItems.length == controller.items.length;

    return PopScope(
      canPop: !hasInternalBack && !Platform.isAndroid,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (selectionActive) {
          _clearSelection();
        } else if (hasSearch) {
          _searchCtrl.clear();
          _searchFocusNode.unfocus();
          controller.setSearchQuery('');
        } else if (controller.viewingTrash) {
          controller.openMyDrive();
        } else if (inSubfolder) {
          controller.navigateToBreadcrumb(controller.breadcrumbs.length - 2);
        } else if (Platform.isAndroid) {
          // Move task to background instead of finishing MainActivity so Android
          // doesn't destroy the Flutter engine while TDLib's native threads and
          // database lock stay alive in the process (which crashed on reopen).
          unawaited(
            _appRetainChannel
                .invokeMethod<void>('moveToBackground')
                .catchError((Object _) {}),
          );
        }
      },
      child: Focus(
        focusNode: _keyboardFocusNode,
        autofocus: true,
        onKeyEvent: (node, event) => _handleKeyEvent(controller, node, event),
        child: Scaffold(
          key: _scaffoldKey,
          drawerEdgeDragWidth: 32,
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
                        prefixIcon: const Icon(Icons.search_rounded, size: 21),
                        suffixIcon: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _buildContentSearchButton(controller, theme),
                            if (controller.searchQuery.isNotEmpty)
                              IconButton(
                                icon: const Icon(Icons.close_rounded, size: 19),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  controller.setSearchQuery('');
                                },
                              ),
                          ],
                        ),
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
                      tooltip: controller.gridView ? 'List view' : 'Grid view',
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
          body: DrawerEdgePeek(
            enabled: !isWide && !selectionActive && !_internalDragActive,
            onOpenDrawer: () => _scaffoldKey.currentState?.openDrawer(),
            child: DropTarget(
            enable:
                !controller.viewingTrash &&
                (Platform.isLinux || Platform.isMacOS || Platform.isWindows) &&
                (ModalRoute.of(context)?.isCurrent ?? true),
            onDragEntered: (_) {
              if (!mounted || _isDragging) return;
              if (WidgetsBinding.instance.schedulerPhase ==
                  SchedulerPhase.persistentCallbacks) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted && !_isDragging) {
                    setState(() => _isDragging = true);
                  }
                });
              } else {
                setState(() => _isDragging = true);
              }
            },
            onDragExited: (_) {
              if (!mounted || !_isDragging) return;
              // DropTarget.didUpdateWidget can invoke onDragExited synchronously
              // during build when `enable` flips to false (e.g., dialog opens).
              if (WidgetsBinding.instance.schedulerPhase ==
                  SchedulerPhase.persistentCallbacks) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted && _isDragging) {
                    setState(() => _isDragging = false);
                  }
                });
              } else {
                setState(() => _isDragging = false);
              }
            },
            onDragDone: (details) {
              if (mounted && _isDragging) setState(() => _isDragging = false);
              unawaited(
                _handleDroppedItems(
                  controller,
                  details.files,
                ).catchError((Object _) {}),
              );
            },
            child: Stack(
              children: [
                Row(
                  children: [
                    if (isWide) ...[
                      Container(
                        width: isCompactHeight ? 240 : 276,
                        color: sidebarBg,
                        child: SafeArea(
                          top: false,
                          right: false,
                          child: sidebar,
                        ),
                      ),
                      const VerticalDivider(width: 1),
                    ],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (controller.busy)
                            const LinearProgressIndicator(minHeight: 2),
                          _buildBreadcrumbBar(
                            controller,
                            theme,
                            isWide: isWide,
                          ),
                          if (!controller.viewingTrash)
                            _buildFilterChipBar(
                              controller,
                              theme,
                              isWide: isWide,
                            ),
                          if (controller.viewingTrash &&
                              controller.items.isNotEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 18,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.surface,
                                border: Border(
                                  top: BorderSide(
                                    color: theme.colorScheme.outline,
                                  ),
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
                                    icon: const Icon(
                                      Icons.delete_forever_outlined,
                                    ),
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
                              child:
                                  controller.items.isEmpty &&
                                      !_shouldShowContinueWatching(controller)
                                  ? _buildEmptyView(controller)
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
                          color: theme.scaffoldBackgroundColor.withValues(
                            alpha: 0.90,
                          ),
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
                _buildFloatingTransferOverlay(
                  controller,
                  theme,
                  isWide: isWide,
                  selectionActive: selectionActive,
                ),
              ],
            ),
          ),
          ),
          bottomNavigationBar: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              MiniAudioPlayer(service: controller.audioPlayback),
              if (!isWide && !selectionActive)
                _buildMobileBottomNav(controller, theme),
            ],
          ),
          floatingActionButton:
              (isWide || controller.viewingTrash || selectionActive)
              ? null
              : _buildCompactNewFab(controller, theme),
        ),
      ),
    );
  }

  Widget _buildCompactNewFab(DriveController controller, ThemeData theme) {
    final accent = FerroAccentExtension.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final fg = theme.colorScheme.onPrimary;
    final topColor = Color.lerp(primary, accent.logoTop, isDark ? 0.35 : 0.25)!;
    final bottomColor = Color.lerp(
      primary,
      accent.logoBottom,
      isDark ? 0.28 : 0.18,
    )!;

    return Tooltip(
      message: 'New',
      child: Semantics(
        button: true,
        label: 'New',
        child: Container(
          width: 58,
          height: 58,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [topColor, primary, bottomColor],
            ),
            border: Border.all(
              color: Colors.white.withValues(alpha: isDark ? 0.22 : 0.32),
              width: 1,
            ),
            boxShadow: [
              BoxShadow(
                color: primary.withValues(alpha: isDark ? 0.38 : 0.3),
                blurRadius: 18,
                offset: const Offset(0, 7),
              ),
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.12),
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(18),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => _showUploadMenu(controller),
              splashColor: fg.withValues(alpha: 0.18),
              highlightColor: fg.withValues(alpha: 0.08),
              child: Center(
                child: Icon(Icons.add_rounded, size: 30, color: fg),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFloatingTransferOverlay(
    DriveController controller,
    ThemeData theme, {
    required bool isWide,
    required bool selectionActive,
  }) {
    return ValueListenableBuilder<int>(
      valueListenable: controller.transfersTick,
      builder: (context, _, _) {
        final active = controller.transfers.where((t) => t.isActive).toList();
        final isDark = theme.brightness == Brightness.dark;

        if (active.isEmpty) return const SizedBox.shrink();

        final current = active.firstWhere(
          (t) => t.status == TransferStatus.running,
          orElse: () => active.first,
        );
        final isUpload = current.direction == TransferDirection.upload;
        final isPaused = current.status == TransferStatus.paused;
        final isConnecting =
            current.status == TransferStatus.queued ||
            (current.status == TransferStatus.running &&
                current.transferredBytes == 0 &&
                current.totalBytes > 0);
        final accent = isPaused
            ? Colors.amber
            : (isUpload
                  ? theme.colorScheme.primary
                  : theme.colorScheme.secondary);
        final pct = (current.progress * 100).toStringAsFixed(0);

        final speedText = current.status == TransferStatus.running
            ? FormatUtils.formatSpeed(current.bytesPerSecond)
            : '';
        final etaText = current.status == TransferStatus.running
            ? FormatUtils.formatEta(
                current.totalBytes - current.transferredBytes,
                current.bytesPerSecond,
              )
            : '';
        final sizeText = current.totalBytes > 0
            ? '${FormatUtils.formatBytes(current.transferredBytes)} / ${FormatUtils.formatBytes(current.totalBytes)}'
            : (current.transferredBytes > 0
                  ? FormatUtils.formatBytes(current.transferredBytes)
                  : '');
        final subtitleParts = <String>[
          if (current.detail != null && current.detail!.isNotEmpty)
            current.detail!
          else if (isPaused)
            'Paused'
          else if (isUpload)
            'Uploading…'
          else
            'Downloading…',
          if (sizeText.isNotEmpty) sizeText,
          if (speedText.isNotEmpty) speedText,
          if (etaText.isNotEmpty) etaText,
        ];

        final heading = active.length == 1
            ? '${isUpload ? 'Uploading' : 'Downloading'} ${current.fileName}'
            : '${isUpload ? 'Uploading' : 'Downloading'} ${active.length} files';

        final cardBg = isDark
            ? Color.alphaBlend(
                accent.withValues(alpha: 0.08),
                const Color(0xFF151C28),
              )
            : Colors.white;

        return Positioned(
          right: isWide ? 20 : 12,
          left: isWide ? null : 12,
          bottom: isWide
              ? 20
              : ((controller.viewingTrash || selectionActive) ? 16 : 84),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: isWide ? 372 : double.infinity,
            ),
            child: Material(
              color: cardBg,
              elevation: 12,
              shadowColor: Colors.black.withValues(alpha: isDark ? 0.55 : 0.16),
              borderRadius: BorderRadius.circular(18),
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: accent.withValues(alpha: isDark ? 0.42 : 0.34),
                    width: 1.2,
                  ),
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(18),
                  onTap: _openTransfers,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 11, 8, 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 36,
                              height: 36,
                              decoration: BoxDecoration(
                                color: accent.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(11),
                              ),
                              child: Icon(
                                isPaused
                                    ? Icons.pause_rounded
                                    : (isUpload
                                          ? Icons.cloud_upload_rounded
                                          : Icons.cloud_download_rounded),
                                color: accent,
                                size: 20,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    heading,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 13.5,
                                    ),
                                  ),
                                  const SizedBox(height: 1),
                                  Text(
                                    subtitleParts.join(' · '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      fontSize: 12,
                                      color: theme.colorScheme.onSurface
                                          .withValues(alpha: 0.64),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: accent.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                '$pct%',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                  color: accent,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: isPaused ? 'Resume' : 'Pause',
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                minWidth: 32,
                                minHeight: 32,
                              ),
                              icon: Icon(
                                isPaused
                                    ? Icons.play_arrow_rounded
                                    : Icons.pause_rounded,
                                size: 19,
                              ),
                              onPressed: () {
                                if (isPaused) {
                                  controller.resumeTransfer(current.id);
                                } else {
                                  controller.pauseTransfer(current.id);
                                }
                              },
                            ),
                            IconButton(
                              tooltip: 'Cancel',
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                minWidth: 32,
                                minHeight: 32,
                              ),
                              icon: const Icon(
                                Icons.close_rounded,
                                size: 18,
                                color: Color(0xFFF85149),
                              ),
                              onPressed: () =>
                                  controller.cancelTransfer(current.id),
                            ),
                          ],
                        ),
                        const SizedBox(height: 9),
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: LinearProgressIndicator(
                              value: isConnecting ? null : current.progress,
                              minHeight: 5,
                              color: accent,
                              backgroundColor: accent.withValues(alpha: 0.16),
                            ),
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
      },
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
                      color: theme.colorScheme.outline.withValues(
                        alpha: isDark ? 0.65 : 0.9,
                      ),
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
                            hintText: controller.contentSearchEnabled
                                ? 'Search names and cached contents'
                                : 'Search in FerroGram',
                            hintStyle: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurface.withValues(
                                alpha: 0.5,
                              ),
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
                      _buildContentSearchButton(controller, theme),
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
                    color: theme.colorScheme.outline.withValues(
                      alpha: isDark ? 0.65 : 0.9,
                    ),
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

  Widget _buildContentSearchButton(
    DriveController controller,
    ThemeData theme,
  ) {
    return IconButton(
      tooltip: controller.contentSearchEnabled
          ? 'Searching cached text only · tap to turn off'
          : 'Search cached file contents',
      onPressed: controller.contentIndexRefreshing
          ? null
          : () => controller.setContentSearchEnabled(
              !controller.contentSearchEnabled,
            ),
      icon: controller.contentIndexRefreshing
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(
              Icons.manage_search_rounded,
              size: 21,
              color: controller.contentSearchEnabled
                  ? theme.colorScheme.primary
                  : null,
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
            color: theme.colorScheme.outline.withValues(
              alpha: isDark ? 0.7 : 0.9,
            ),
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
              child: const Icon(Icons.delete_rounded, color: Color(0xFFCF3535)),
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
    final filesCount = selectedItems.where((i) => i.isFile).length;
    final foldersCount = selectedItems.length - filesCount;
    final hasFiles = filesCount > 0;
    final count = selectedItems.length;
    final totalBytes = selectedItems
        .where((i) => i.isFile)
        .fold<int>(0, (sum, i) => sum + i.size);

    final summaryParts = <String>[];
    if (filesCount > 0) {
      summaryParts.add('$filesCount ${filesCount == 1 ? 'file' : 'files'}');
    }
    if (foldersCount > 0) {
      summaryParts.add(
        '$foldersCount ${foldersCount == 1 ? 'folder' : 'folders'}',
      );
    }
    if (totalBytes > 0) {
      summaryParts.add(FormatUtils.formatBytes(totalBytes));
    }
    final summaryText = summaryParts.join(' · ');

    final pillBg = isDark
        ? Color.alphaBlend(
            theme.colorScheme.primary.withValues(alpha: 0.12),
            const Color(0xFF151C28),
          )
        : Colors.white;
    final borderColor = theme.colorScheme.primary.withValues(
      alpha: isDark ? 0.36 : 0.28,
    );
    const dangerColor = Color(0xFFF85149);
    const tealAccent = Color(0xFF2AB7A9);

    return PreferredSize(
      preferredSize: Size.fromHeight(isWide ? 68 : 72),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            isWide ? 18 : 12,
            isWide ? 8 : 10,
            isWide ? 18 : 12,
            6,
          ),
          child: Container(
            height: 54,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: pillBg,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: borderColor, width: 1.2),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.42 : 0.08),
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Row(
              children: [
                Tooltip(
                  message: 'Clear selection (Esc)',
                  child: Material(
                    color: theme.colorScheme.onSurface.withValues(
                      alpha: isDark ? 0.08 : 0.06,
                    ),
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: _clearSelection,
                      child: const SizedBox(
                        width: 36,
                        height: 36,
                        child: Icon(Icons.close_rounded, size: 19),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                if (isWide)
                  Expanded(
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primary.withValues(
                              alpha: isDark ? 0.22 : 0.12,
                            ),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            '$count selected',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                              color: theme.colorScheme.primary,
                              fontSize: 13.5,
                            ),
                          ),
                        ),
                        if (summaryText.isNotEmpty) ...[
                          const SizedBox(width: 10),
                          Flexible(
                            child: Text(
                              summaryText,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontSize: 13,
                                color: theme.colorScheme.onSurface.withValues(
                                  alpha: 0.62,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  )
                else
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primary.withValues(
                            alpha: isDark ? 0.22 : 0.12,
                          ),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          '$count selected',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                            color: theme.colorScheme.primary,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ),
                  ),
                const SizedBox(width: 6),
                _buildSelectionPillAction(
                  theme: theme,
                  icon: allSelected
                      ? Icons.deselect_rounded
                      : Icons.select_all_rounded,
                  label: allSelected ? 'Deselect' : 'Select all',
                  tooltip: allSelected ? 'Deselect all' : 'Select all (Ctrl+A)',
                  showLabel: isWide,
                  onPressed: () => _selectAll(controller),
                ),
                if (isWide)
                  Container(
                    width: 1,
                    height: 22,
                    margin: const EdgeInsets.symmetric(horizontal: 6),
                    color: theme.colorScheme.outline.withValues(alpha: 0.8),
                  )
                else
                  const SizedBox(width: 4),
                if (controller.viewingTrash) ...[
                  _buildSelectionPillAction(
                    theme: theme,
                    icon: Icons.restore_from_trash_rounded,
                    label: 'Restore',
                    tooltip: 'Restore selected',
                    accentColor: tealAccent,
                    tinted: true,
                    showLabel: isWide,
                    onPressed: controller.busy
                        ? null
                        : () async {
                            await controller.restoreItems(selectedItems);
                            if (mounted) _clearSelection();
                          },
                  ),
                  SizedBox(width: isWide ? 6 : 4),
                  _buildSelectionPillAction(
                    theme: theme,
                    icon: Icons.delete_forever_rounded,
                    label: 'Delete forever',
                    tooltip: 'Delete forever',
                    accentColor: dangerColor,
                    tinted: true,
                    showLabel: isWide,
                    onPressed: controller.busy
                        ? null
                        : () => _confirmDeleteMultipleForever(
                            controller,
                            selectedItems,
                          ),
                  ),
                ] else ...[
                  if (hasFiles) ...[
                    _buildSelectionPillAction(
                      theme: theme,
                      icon: Icons.download_rounded,
                      label: 'Download',
                      tooltip: 'Download selected files',
                      accentColor: tealAccent,
                      tinted: true,
                      showLabel: isWide,
                      onPressed: () =>
                          _handleDownloadMultiple(controller, selectedItems),
                    ),
                    SizedBox(width: isWide ? 6 : 4),
                  ],
                  _buildSelectionPillAction(
                    theme: theme,
                    icon: Icons.drive_file_move_outlined,
                    label: 'Move',
                    tooltip: 'Move selected',
                    showLabel: isWide,
                    onPressed: controller.busy
                        ? null
                        : () => _showMoveMultipleDialog(
                            controller,
                            selectedItems,
                          ),
                  ),
                  SizedBox(width: isWide ? 6 : 4),
                  _buildSelectionPillAction(
                    theme: theme,
                    icon: Icons.delete_outline_rounded,
                    label: 'Trash',
                    tooltip: 'Move to Trash (Delete)',
                    accentColor: dangerColor,
                    tinted: true,
                    showLabel: isWide,
                    onPressed: controller.busy
                        ? null
                        : () => _confirmMoveMultipleToTrash(
                            controller,
                            selectedItems,
                          ),
                  ),
                ],
                const SizedBox(width: 2),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSelectionPillAction({
    required ThemeData theme,
    required IconData icon,
    required String label,
    required String tooltip,
    required VoidCallback? onPressed,
    Color? accentColor,
    bool tinted = false,
    bool showLabel = true,
  }) {
    final isDark = theme.brightness == Brightness.dark;
    final enabled = onPressed != null;
    final fg = accentColor ?? theme.colorScheme.onSurface;
    final bg = tinted
        ? fg.withValues(alpha: isDark ? 0.16 : 0.11)
        : theme.colorScheme.onSurface.withValues(alpha: isDark ? 0.06 : 0.05);

    return Tooltip(
      message: tooltip,
      child: Opacity(
        opacity: enabled ? 1.0 : 0.42,
        child: Material(
          color: bg,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onPressed,
            child: Container(
              height: 36,
              padding: EdgeInsets.symmetric(horizontal: showLabel ? 12 : 9),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 18, color: fg),
                  if (showLabel) ...[
                    const SizedBox(width: 6),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: fg,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSidebar(
    DriveController controller,
    ThemeData theme, {
    required bool isWide,
    bool compact = false,
  }) {
    final session = controller.session;
    final breakdown = controller.storageBreakdown;
    final sectionGap = compact ? 12.0 : 22.0;
    final verticalPad = compact ? 12.0 : 16.0;
    final sidePad = compact ? 12.0 : 16.0;
    final logoSize = compact ? 36.0 : 44.0;

    return CustomScrollView(
      slivers: [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              sidePad,
              verticalPad,
              sidePad,
              verticalPad,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    FerroGramLogo(
                      size: logoSize,
                      borderRadius: compact ? 10 : 12,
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
                              color: theme.colorScheme.onSurface.withValues(
                                alpha: 0.55,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                SizedBox(height: sectionGap),
                FilledButton.icon(
                  onPressed: () {
                    if (!isWide) Navigator.pop(context);
                    _handleUpload(controller);
                  },
                  icon: const Icon(Icons.upload_rounded),
                  label: const Text('Upload file'),
                ),
                SizedBox(height: compact ? 8 : 10),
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
                        icon: const Icon(
                          Icons.drive_folder_upload_rounded,
                          size: 19,
                        ),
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
                        icon: const Icon(
                          Icons.create_new_folder_outlined,
                          size: 19,
                        ),
                        label: const Text('New', maxLines: 1),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: sectionGap),
                Padding(
                  padding: const EdgeInsets.only(left: 10, bottom: 8),
                  child: Text(
                    'WORKSPACE',
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontSize: 11.5,
                      letterSpacing: 1.1,
                      fontWeight: FontWeight.w700,
                      color: theme.colorScheme.onSurface.withValues(
                        alpha: 0.45,
                      ),
                    ),
                  ),
                ),
                _buildNavItem(
                  theme: theme,
                  icon: Icons.folder_copy_rounded,
                  label: 'My Drive',
                  selected:
                      controller.activeView == DriveView.myDrive &&
                      controller.currentFolderId == null,
                  onTap: () {
                    if (!isWide) Navigator.pop(context);
                    _clearSelection();
                    controller.openMyDrive();
                  },
                ),
                _buildNavItem(
                  theme: theme,
                  icon: Icons.history_rounded,
                  label: 'Recent',
                  selected: controller.activeView == DriveView.recent,
                  onTap: () {
                    if (!isWide) Navigator.pop(context);
                    _clearSelection();
                    controller.openRecent();
                  },
                ),
                _buildNavItem(
                  theme: theme,
                  icon: Icons.photo_library_rounded,
                  label: 'Photos & videos',
                  onTap: () {
                    if (!isWide) Navigator.pop(context);
                    _openMediaTimeline(controller);
                  },
                ),
                _buildNavItem(
                  theme: theme,
                  icon: Icons.star_rounded,
                  label: 'Starred',
                  badgeCount: controller.starredCount,
                  selected: controller.activeView == DriveView.starred,
                  onTap: () {
                    if (!isWide) Navigator.pop(context);
                    _clearSelection();
                    controller.openStarred();
                  },
                ),
                _buildNavItem(
                  theme: theme,
                  icon: Icons.offline_pin_rounded,
                  label: 'Offline',
                  badgeCount: controller.offlineCount,
                  selected: controller.activeView == DriveView.offline,
                  onTap: () {
                    if (!isWide) Navigator.pop(context);
                    _clearSelection();
                    controller.openOffline();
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
                  badgeCount: controller.syncConflicts.length,
                  onTap: () {
                    if (!isWide) Navigator.pop(context);
                    _openSettings();
                  },
                ),
                const Spacer(),
                SizedBox(height: compact ? 12 : 16),
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () {
                      if (!isWide) Navigator.pop(context);
                      _openStorageBreakdown();
                    },
                    child: Padding(
                      padding: EdgeInsets.all(compact ? 12 : 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                controller.encryptByDefault &&
                                        controller.hasPassphrase
                                    ? Icons.shield_rounded
                                    : Icons.cloud_outlined,
                                size: 17,
                                color:
                                    controller.encryptByDefault &&
                                        controller.hasPassphrase
                                    ? theme.colorScheme.secondary
                                    : theme.colorScheme.primary,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  FormatUtils.formatBytes(
                                    controller.totalBytes,
                                  ),
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              Icon(
                                Icons.chevron_right_rounded,
                                size: 18,
                                color: theme.colorScheme.onSurface.withValues(
                                  alpha: 0.45,
                                ),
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
                                        for (final entry
                                            in breakdown.categories)
                                          if (entry.bytes > 0)
                                            Expanded(
                                              flex:
                                                  (entry.fractionOf(
                                                            breakdown
                                                                .totalBytes,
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
                            controller.encryptByDefault &&
                                    controller.hasPassphrase
                                ? 'AES-256-GCM encryption on'
                                : '${breakdown.totalFiles} ${breakdown.totalFiles == 1 ? 'file' : 'files'} indexed',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color:
                                  controller.encryptByDefault &&
                                      controller.hasPassphrase
                                  ? theme.colorScheme.secondary
                                  : theme.colorScheme.onSurface.withValues(
                                      alpha: 0.55,
                                    ),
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
          ),
        ),
      ],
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

  Widget _buildSortMenuButton(DriveController controller, ThemeData theme) {
    final activeField = controller.sortField;
    final asc = controller.sortAscending;
    final isDark = theme.brightness == Brightness.dark;
    final accent = theme.colorScheme.primary;
    final label = activeField == DriveSortField.updatedAt
        ? 'Date'
        : activeField.label;

    IconData iconFor(DriveSortField field) => switch (field) {
      DriveSortField.name => Icons.sort_by_alpha_rounded,
      DriveSortField.updatedAt => Icons.schedule_rounded,
      DriveSortField.size => Icons.data_usage_rounded,
      DriveSortField.type => Icons.category_outlined,
    };

    return Builder(
      builder: (btnContext) => Tooltip(
        message:
            'Sort: ${activeField.label} (${asc ? 'Ascending' : 'Descending'})',
        child: Material(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () async {
              final obj = btnContext.findRenderObject();
              if (obj is! RenderBox || !obj.hasSize || !obj.attached) return;
              final pos = obj.localToGlobal(
                Offset(obj.size.width, obj.size.height + 6),
              );
              final selected = await showFerroContextMenu<Object>(
                context: context,
                globalPosition: pos,
                header: 'Sort by',
                headerIcon: Icons.sort_rounded,
                entries: [
                  for (final field in DriveSortField.values)
                    FerroMenuEntry<Object>(
                      value: field,
                      icon: field == activeField
                          ? Icons.check_rounded
                          : iconFor(field),
                      iconColor: field == activeField ? accent : null,
                      label: field.label,
                    ),
                  FerroMenuEntry<Object>(
                    value: 'asc',
                    icon: asc
                        ? Icons.check_rounded
                        : Icons.arrow_upward_rounded,
                    iconColor: asc ? accent : null,
                    label: 'Ascending',
                    dividerBefore: true,
                  ),
                  FerroMenuEntry<Object>(
                    value: 'desc',
                    icon: !asc
                        ? Icons.check_rounded
                        : Icons.arrow_downward_rounded,
                    iconColor: !asc ? accent : null,
                    label: 'Descending',
                  ),
                ],
              );
              if (!mounted || selected == null) return;
              if (selected is DriveSortField) {
                await controller.setSort(selected);
              } else if (selected == 'asc') {
                await controller.setSort(activeField, ascending: true);
              } else if (selected == 'desc') {
                await controller.setSort(activeField, ascending: false);
              }
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: theme.colorScheme.outline.withValues(
                    alpha: isDark ? 0.9 : 1.0,
                  ),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    asc
                        ? Icons.arrow_upward_rounded
                        : Icons.arrow_downward_rounded,
                    size: 15,
                    color: accent,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    label,
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.9),
                    ),
                  ),
                  const SizedBox(width: 3),
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 17,
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.58),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFilterChipBar(
    DriveController controller,
    ThemeData theme, {
    required bool isWide,
  }) {
    final activeFilter = controller.activeFilter;
    final activeTag = controller.activeTag;
    final tags = controller.availableTags;
    final availableFilters = controller.activeView == DriveView.offline
        ? DriveFilter.values.where((f) => f != DriveFilter.offline).toList()
        : DriveFilter.values;
    final totalItems =
        availableFilters.length + (tags.isEmpty ? 0 : tags.length + 1);

    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.fromLTRB(isWide ? 16 : 12, 2, isWide ? 16 : 12, 8),
        itemCount: totalItems,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          if (index == availableFilters.length) {
            return Center(
              child: Container(
                width: 1,
                height: 20,
                color: theme.colorScheme.outline.withValues(alpha: 0.6),
              ),
            );
          }
          if (index > availableFilters.length) {
            final tag = tags[index - availableFilters.length - 1];
            final selected =
                activeTag != null &&
                activeTag.toLowerCase() == tag.toLowerCase();
            return FilterChip(
              selected: selected,
              showCheckmark: false,
              avatar: Icon(
                Icons.label_outline_rounded,
                size: 15,
                color: selected
                    ? theme.colorScheme.primary
                    : theme.colorScheme.onSurface.withValues(alpha: 0.65),
              ),
              label: Text('#$tag'),
              labelStyle: theme.textTheme.labelSmall?.copyWith(
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected
                    ? theme.colorScheme.primary
                    : theme.colorScheme.onSurface.withValues(alpha: 0.8),
              ),
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              selectedColor: theme.colorScheme.primary.withValues(alpha: 0.14),
              side: BorderSide(
                color: selected
                    ? theme.colorScheme.primary.withValues(alpha: 0.55)
                    : theme.colorScheme.outline.withValues(alpha: 0.7),
              ),
              onSelected: (_) {
                _clearSelection();
                controller.setTagFilter(selected ? null : tag);
              },
            );
          }
          final filter = availableFilters[index];
          final selected = filter == activeFilter;
          final icon = switch (filter) {
            DriveFilter.all => Icons.apps_rounded,
            DriveFilter.images => Icons.image_outlined,
            DriveFilter.videos => Icons.movie_outlined,
            DriveFilter.audio => Icons.audio_file_outlined,
            DriveFilter.documents => Icons.description_outlined,
            DriveFilter.archives => Icons.folder_zip_outlined,
            DriveFilter.encrypted => Icons.lock_outline_rounded,
            DriveFilter.offline => Icons.offline_pin_outlined,
          };
          return FilterChip(
            selected: selected,
            showCheckmark: false,
            avatar: Icon(
              icon,
              size: 16,
              color: selected
                  ? theme.colorScheme.primary
                  : theme.colorScheme.onSurface.withValues(alpha: 0.65),
            ),
            label: Text(filter.label),
            labelStyle: theme.textTheme.labelSmall?.copyWith(
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected
                  ? theme.colorScheme.primary
                  : theme.colorScheme.onSurface.withValues(alpha: 0.8),
            ),
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            selectedColor: theme.colorScheme.primary.withValues(alpha: 0.14),
            side: BorderSide(
              color: selected
                  ? theme.colorScheme.primary.withValues(alpha: 0.55)
                  : theme.colorScheme.outline.withValues(alpha: 0.7),
            ),
            onSelected: (_) {
              _clearSelection();
              controller.setFilter(
                selected && filter != DriveFilter.all
                    ? DriveFilter.all
                    : filter,
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildEmptyView(DriveController controller) {
    final hasFilter = controller.activeFilter != DriveFilter.all;
    final hasSearch = controller.searchQuery.isNotEmpty;

    if (controller.viewingTrash) {
      return const EmptyState(
        icon: Icons.delete_outline_rounded,
        title: 'Trash is empty',
        subtitle: 'Items you move to Trash appear here so you can restore or delete them permanently.',
      );
    }

    if (hasSearch) {
      return const EmptyState(
        icon: Icons.search_off_rounded,
        title: 'No matching items',
        subtitle: 'Try a different search term.',
      );
    }

    if (hasFilter) {
      return EmptyState(
        icon: Icons.filter_list_off_rounded,
        title: 'No ${controller.activeFilter.label.toLowerCase()} found',
        subtitle: 'Try clearing the active filter to see everything.',
        action: OutlinedButton.icon(
          onPressed: () => controller.setFilter(DriveFilter.all),
          icon: const Icon(Icons.close_rounded),
          label: const Text('Clear filter'),
        ),
      );
    }

    switch (controller.activeView) {
      case DriveView.recent:
        return const EmptyState(
          icon: Icons.history_rounded,
          title: 'No recent files',
          subtitle: 'Files you upload or edit will appear here automatically.',
        );
      case DriveView.starred:
        return const EmptyState(
          icon: Icons.star_outline_rounded,
          title: 'No starred items',
          subtitle: 'Right-click or tap the menu on any file or folder to add it to Starred.',
        );
      case DriveView.offline:
        return const EmptyState(
          icon: Icons.offline_pin_outlined,
          title: 'No offline files',
          subtitle: 'Choose "Make available offline" on any file to keep a persistent local copy.',
        );
      case DriveView.myDrive:
      case DriveView.trash:
        return EmptyState(
          icon: Icons.cloud_upload_outlined,
          title: 'This folder is empty',
          subtitle:
              'Drag & drop files or folders here, or use the buttons below.',
          action: Wrap(
            spacing: 12,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: () => _handleUpload(controller),
                icon: const Icon(Icons.upload_rounded),
                label: const Text('Upload file'),
              ),
              OutlinedButton.icon(
                onPressed: () => _handleUploadFolder(controller),
                icon: const Icon(Icons.drive_folder_upload_rounded),
                label: const Text('Upload folder'),
              ),
              OutlinedButton.icon(
                onPressed: _openNewWordDocument,
                icon: const Icon(
                  Icons.article_rounded,
                  color: Color(0xFF2B7CD3),
                ),
                label: const Text('Word'),
              ),
              OutlinedButton.icon(
                onPressed: _openNewSpreadsheet,
                icon: const Icon(
                  Icons.table_chart_rounded,
                  color: Color(0xFF1D6F42),
                ),
                label: const Text('Excel'),
              ),
              OutlinedButton.icon(
                onPressed: _openNewPresentation,
                icon: const Icon(
                  Icons.slideshow_rounded,
                  color: Color(0xFFD24726),
                ),
                label: const Text('PowerPoint'),
              ),
              OutlinedButton.icon(
                onPressed: () => _showNewFolderDialog(controller),
                icon: const Icon(Icons.create_new_folder_outlined),
                label: const Text('New folder'),
              ),
            ],
          ),
        );
    }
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
                final targetFolderId = crumb.id;
                final chip = Center(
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
                        style:
                            (isWide
                                    ? theme.textTheme.bodyLarge
                                    : theme.textTheme.bodyMedium)
                                ?.copyWith(
                                  fontWeight: isLast
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: isLast
                                      ? theme.colorScheme.onSurface
                                      : theme.colorScheme.onSurface.withValues(
                                          alpha: 0.58,
                                        ),
                                ),
                      ),
                    ),
                  ),
                );
                if (isLast || controller.viewingTrash) return chip;
                return DragTarget<List<DriveItem>>(
                  onWillAcceptWithDetails: (details) {
                    final data = details.data;
                    if (data.isEmpty) return false;
                    if (targetFolderId != null &&
                        data.any((d) => d.id == targetFolderId)) {
                      return false;
                    }
                    if (data.every((d) => d.parentId == targetFolderId)) {
                      return false;
                    }
                    return true;
                  },
                  onAcceptWithDetails: (details) {
                    unawaited(
                      controller.moveItems(details.data, targetFolderId),
                    );
                    if (_selectionMode) _clearSelection();
                  },
                  builder: (context, candidateData, _) {
                    final hovering = candidateData.isNotEmpty;
                    if (!hovering) return chip;
                    return Container(
                      margin: const EdgeInsets.symmetric(vertical: 6),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary.withValues(
                          alpha: 0.16,
                        ),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: theme.colorScheme.primary,
                          width: 1.5,
                        ),
                      ),
                      child: chip,
                    );
                  },
                );
              },
            ),
          ),
          if (itemCount > 0)
            Padding(
              padding: EdgeInsets.only(right: isWide ? 8 : 4),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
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
          if (!controller.viewingTrash)
            Padding(
              padding: EdgeInsets.only(right: isWide ? 12 : 2),
              child: _buildSortMenuButton(controller, theme),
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
        const FerroMenuEntry(
          value: 'templates',
          icon: Icons.description_outlined,
          label: 'Templates',
          children: [
            FerroMenuEntry(
              value: 'new_md',
              icon: Icons.notes_rounded,
              label: 'Markdown file',
            ),
            FerroMenuEntry(
              value: 'new_docx',
              icon: Icons.article_rounded,
              iconColor: Color(0xFF2B7CD3),
              label: 'Word Document',
            ),
            FerroMenuEntry(
              value: 'new_xlsx',
              icon: Icons.table_chart_rounded,
              iconColor: Color(0xFF1D6F42),
              label: 'Excel Spreadsheet',
            ),
            FerroMenuEntry(
              value: 'new_pptx',
              icon: Icons.slideshow_rounded,
              iconColor: Color(0xFFD24726),
              label: 'PowerPoint Presentation',
            ),
          ],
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
      ],
    );

    if (!mounted || action == null) return;
    switch (action) {
      case 'upload_file':
        await _handleUpload(controller);
      case 'upload_folder':
        await _handleUploadFolder(controller);
      case 'new_docx':
        _openNewWordDocument();
      case 'new_xlsx':
        _openNewSpreadsheet();
      case 'new_pptx':
        _openNewPresentation();
      case 'new_folder':
        await _showNewFolderDialog(controller);
      case 'new_md':
        _openNewMarkdownDocument();
      case 'select_all':
        _selectAll(controller);
      case 'toggle_view':
        controller.toggleViewMode();
    }
  }

  void _stopInternalDragAutoScroll() {
    _internalDragAutoScrollTimer?.cancel();
    _internalDragAutoScrollTimer = null;
  }

  void _syncInternalDragAutoScroll() {
    final globalPos = _internalDragGlobalPos;
    final containerBox =
        _itemsAreaKey.currentContext?.findRenderObject() as RenderBox?;
    if (!_internalDragActive ||
        globalPos == null ||
        containerBox == null ||
        !containerBox.hasSize ||
        !_itemsScrollCtrl.hasClients) {
      _stopInternalDragAutoScroll();
      return;
    }
    final local = containerBox.globalToLocal(globalPos);
    const edgePx = 56.0;
    final h = containerBox.size.height;
    final nearEdge = local.dy < edgePx || local.dy > h - edgePx;
    if (!nearEdge) {
      _stopInternalDragAutoScroll();
      return;
    }
    _internalDragAutoScrollTimer ??= Timer.periodic(
      const Duration(milliseconds: 16),
      (_) {
        if (!mounted || !_internalDragActive || !_itemsScrollCtrl.hasClients) {
          _stopInternalDragAutoScroll();
          return;
        }
        final box =
            _itemsAreaKey.currentContext?.findRenderObject() as RenderBox?;
        final g = _internalDragGlobalPos;
        if (box == null || !box.hasSize || g == null) return;
        final cur = box.globalToLocal(g);
        final height = box.size.height;
        double delta = 0;
        if (cur.dy < edgePx) {
          delta = -12.0 * ((edgePx - cur.dy) / edgePx).clamp(0.15, 1.4);
        } else if (cur.dy > height - edgePx) {
          delta =
              12.0 * ((cur.dy - (height - edgePx)) / edgePx).clamp(0.15, 1.4);
        }
        if (delta == 0) {
          _stopInternalDragAutoScroll();
          return;
        }
        final pos = _itemsScrollCtrl.position;
        final target = (pos.pixels + delta).clamp(
          pos.minScrollExtent,
          pos.maxScrollExtent,
        );
        if (target != pos.pixels) {
          _itemsScrollCtrl.jumpTo(target);
        }
      },
    );
  }

  void _stopMarqueeAutoScroll() {
    _marqueeAutoScrollTimer?.cancel();
    _marqueeAutoScrollTimer = null;
  }

  double get _currentItemsScrollOffset =>
      _itemsScrollCtrl.hasClients ? _itemsScrollCtrl.offset : 0.0;

  GlobalKey _keyForItem(String id) =>
      _itemKeys.putIfAbsent(id, () => GlobalKey());

  void _syncItemKeys(List<DriveItem> items) {
    final visibleIds = items.map((i) => i.id).toSet();
    _itemKeys.removeWhere((id, _) => !visibleIds.contains(id));
  }

  void _captureVisibleItemRects(List<DriveItem> items) {
    final containerBox =
        _itemsAreaKey.currentContext?.findRenderObject() as RenderBox?;
    if (containerBox == null || !containerBox.hasSize) return;
    final scrollOffset = _currentItemsScrollOffset;

    for (final item in items) {
      final key = _itemKeys[item.id];
      final box = key?.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize || !box.attached) continue;
      final topLeftGlobal = box.localToGlobal(Offset.zero);
      final topLeftLocal = containerBox.globalToLocal(topLeftGlobal);
      _marqueeItemRects[item.id] = Rect.fromLTWH(
        topLeftLocal.dx,
        topLeftLocal.dy + scrollOffset,
        box.size.width,
        box.size.height,
      );
    }
  }

  bool _pointHitsAnyVisibleItem(Offset localPos, List<DriveItem> items) {
    final containerBox =
        _itemsAreaKey.currentContext?.findRenderObject() as RenderBox?;
    if (containerBox == null || !containerBox.hasSize) return false;
    final globalPos = containerBox.localToGlobal(localPos);

    for (final item in items) {
      final box =
          _itemKeys[item.id]?.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize || !box.attached) continue;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      if (rect.contains(globalPos)) return true;
    }
    return false;
  }

  void _updateMarqueeSelection(DriveController controller) {
    final startContent = _marqueeStartContent;
    final currentLocal = _marqueeCurrentLocal;
    final containerBox =
        _itemsAreaKey.currentContext?.findRenderObject() as RenderBox?;
    if (startContent == null ||
        currentLocal == null ||
        containerBox == null ||
        !containerBox.hasSize) {
      return;
    }

    final size = containerBox.size;
    final scrollOffset = _currentItemsScrollOffset;

    final clampedCurrentLocal = Offset(
      currentLocal.dx.clamp(0.0, size.width),
      currentLocal.dy.clamp(0.0, size.height),
    );
    final currentContent = Offset(
      clampedCurrentLocal.dx,
      clampedCurrentLocal.dy + scrollOffset,
    );

    final startLocal = Offset(
      startContent.dx.clamp(0.0, size.width),
      (startContent.dy - scrollOffset).clamp(0.0, size.height),
    );

    final visualRect = Rect.fromPoints(startLocal, clampedCurrentLocal);
    final contentRect = Rect.fromPoints(startContent, currentContent);

    _captureVisibleItemRects(controller.items);

    final nextSelected = _marqueeAdditive
        ? Set<String>.from(_marqueeBaseSelection)
        : <String>{};
    final visibleIds = controller.items.map((e) => e.id).toSet();
    for (final entry in _marqueeItemRects.entries) {
      if (!visibleIds.contains(entry.key)) continue;
      if (entry.value.overlaps(contentRect)) {
        nextSelected.add(entry.key);
      }
    }

    final selectionChanged =
        nextSelected.length != _selectedIds.length ||
        !nextSelected.every(_selectedIds.contains);

    _marqueeRectNotifier.value = visualRect;
    if (selectionChanged) {
      setState(() {
        _selectedIds
          ..clear()
          ..addAll(nextSelected);
        if (nextSelected.isNotEmpty) {
          _selectionAnchorId ??= nextSelected.first;
        } else {
          _selectionAnchorId = null;
        }
      });
    }
  }

  void _syncMarqueeAutoScroll(DriveController controller) {
    final currentLocal = _marqueeCurrentLocal;
    final containerBox =
        _itemsAreaKey.currentContext?.findRenderObject() as RenderBox?;
    if (!_marqueeActive ||
        currentLocal == null ||
        controller.items.isEmpty ||
        containerBox == null ||
        !containerBox.hasSize ||
        !_itemsScrollCtrl.hasClients) {
      _stopMarqueeAutoScroll();
      if (_marqueeActive && controller.items.isEmpty) {
        _marqueePointerId = null;
        _marqueeDownLocal = null;
        _marqueeStartContent = null;
        _marqueeCurrentLocal = null;
        _marqueeAdditive = false;
        _marqueeBaseSelection = <String>{};
        _marqueeItemRects.clear();
        _marqueeRectNotifier.value = null;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _marqueeActive) {
            setState(() {
              _marqueeActive = false;
            });
          }
        });
      }
      return;
    }

    final height = containerBox.size.height;
    final nearTop = currentLocal.dy < _autoScrollEdgePx;
    final nearBottom = currentLocal.dy > height - _autoScrollEdgePx;
    if (!nearTop && !nearBottom) {
      _stopMarqueeAutoScroll();
      return;
    }

    _marqueeAutoScrollTimer ??= Timer.periodic(
      const Duration(milliseconds: 16),
      (_) {
        if (!mounted || !_marqueeActive || !_itemsScrollCtrl.hasClients) {
          _stopMarqueeAutoScroll();
          return;
        }
        final box =
            _itemsAreaKey.currentContext?.findRenderObject() as RenderBox?;
        final cur = _marqueeCurrentLocal;
        if (box == null || !box.hasSize || cur == null) return;

        final h = box.size.height;
        double delta = 0;
        if (cur.dy < _autoScrollEdgePx) {
          final intensity = ((_autoScrollEdgePx - cur.dy) / _autoScrollEdgePx)
              .clamp(0.1, 1.5);
          delta = -14.0 * intensity;
        } else if (cur.dy > h - _autoScrollEdgePx) {
          final intensity =
              ((cur.dy - (h - _autoScrollEdgePx)) / _autoScrollEdgePx).clamp(
                0.1,
                1.5,
              );
          delta = 14.0 * intensity;
        }
        if (delta == 0) {
          _stopMarqueeAutoScroll();
          return;
        }

        final pos = _itemsScrollCtrl.position;
        final target = (pos.pixels + delta).clamp(
          pos.minScrollExtent,
          pos.maxScrollExtent,
        );
        if (target != pos.pixels) {
          _itemsScrollCtrl.jumpTo(target);
          _updateMarqueeSelection(controller);
        }
      },
    );
  }

  void _handleMarqueePointerDown(
    DriveController controller,
    PointerDownEvent event,
  ) {
    if (event.kind != PointerDeviceKind.mouse ||
        (event.buttons & kPrimaryMouseButton) == 0) {
      return;
    }
    final hw = HardwareKeyboard.instance;
    _marqueePointerId = event.pointer;
    _marqueeDownLocal = event.localPosition;
    _marqueeCurrentLocal = event.localPosition;
    _marqueeStartContent = Offset(
      event.localPosition.dx,
      event.localPosition.dy + _currentItemsScrollOffset,
    );
    _marqueeAdditive =
        hw.isControlPressed || hw.isMetaPressed || hw.isShiftPressed;
    _marqueeBaseSelection = _marqueeAdditive
        ? Set<String>.from(_selectedIds)
        : <String>{};
    _marqueeItemRects.clear();
    _marqueeActive = false;
    _marqueeRectNotifier.value = null;
    _marqueeSuppressTap = false;
  }

  void _handleMarqueePointerMove(
    DriveController controller,
    PointerMoveEvent event,
  ) {
    if (event.pointer != _marqueePointerId || _marqueeDownLocal == null) {
      return;
    }
    if ((event.buttons & kPrimaryMouseButton) == 0) {
      _handleMarqueePointerEnd(controller, event.pointer, event.localPosition);
      return;
    }

    final containerBox =
        _itemsAreaKey.currentContext?.findRenderObject() as RenderBox?;
    final localPos = (containerBox != null && containerBox.hasSize)
        ? containerBox.globalToLocal(event.position)
        : event.localPosition;
    _marqueeCurrentLocal = localPos;
    if (!_marqueeActive) {
      final distance = (localPos - _marqueeDownLocal!).distance;
      if (distance < _marqueeDragThreshold) return;
      setState(() => _marqueeActive = true);
      _marqueeSuppressTap = true;
      if (!_keyboardFocusNode.hasFocus) {
        _keyboardFocusNode.requestFocus();
      }
    }

    _updateMarqueeSelection(controller);
    _syncMarqueeAutoScroll(controller);
  }

  void _handleMarqueePointerEnd(
    DriveController controller,
    int pointerId,
    Offset localPosition,
  ) {
    if (pointerId != _marqueePointerId) return;
    _stopMarqueeAutoScroll();

    final wasActive = _marqueeActive;
    final hitItem =
        !wasActive && _pointHitsAnyVisibleItem(localPosition, controller.items);
    final additive = _marqueeAdditive;

    _marqueePointerId = null;
    _marqueeDownLocal = null;
    _marqueeStartContent = null;
    _marqueeCurrentLocal = null;
    _marqueeAdditive = false;
    _marqueeBaseSelection = <String>{};
    _marqueeItemRects.clear();
    _marqueeRectNotifier.value = null;

    if (wasActive) {
      setState(() {
        _marqueeActive = false;
      });
      // Prevent trailing onTap from opening a folder or toggling an item right after dragging.
      _marqueeSuppressTapTimer?.cancel();
      _marqueeSuppressTapTimer = Timer(const Duration(milliseconds: 60), () {
        _marqueeSuppressTap = false;
      });
    } else if (!hitItem && !additive && _selectionMode) {
      // Clicking empty space without dragging clears selection (Windows Explorer / Google Drive behavior).
      _clearSelection();
    }
  }

  Timer? _marqueeSuppressTapTimer;

  Widget _buildItemsView(DriveController controller) {
    final items = controller.items;
    _syncItemKeys(items);
    final selectedItems = _selectedItems(controller);
    final isWide = MediaQuery.of(context).size.width >= 820;
    final continueWatching = _shouldShowContinueWatching(controller);
    final slivers = <Widget>[
      if (continueWatching)
        SliverToBoxAdapter(
          child: _buildContinueWatchingSection(controller, isWide: isWide),
        ),
      if (items.isEmpty)
        SliverFillRemaining(
          hasScrollBody: false,
          child: _buildEmptyView(controller),
        )
      else if (controller.gridView)
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            isWide ? 16 : 14,
            isWide ? 16 : 8,
            isWide ? 16 : 14,
            isWide ? 24 : 104,
          ),
          sliver: SliverGrid(
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: isWide ? 230 : 200,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              childAspectRatio: isWide ? 1.08 : 0.94,
            ),
            delegate: SliverChildBuilderDelegate(
              (context, index) =>
                  _buildTile(controller, items[index], selectedItems),
              childCount: items.length,
              addAutomaticKeepAlives: false,
            ),
          ),
        )
      else
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            isWide ? 16 : 14,
            isWide ? 10 : 6,
            isWide ? 16 : 14,
            isWide ? 88 : 104,
          ),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, index) =>
                  _buildTile(controller, items[index], selectedItems),
              childCount: items.length,
              addAutomaticKeepAlives: false,
            ),
          ),
        ),
    ];
    final view = CustomScrollView(
      controller: _itemsScrollCtrl,
      physics: _marqueeActive
          ? const NeverScrollableScrollPhysics()
          : const AlwaysScrollableScrollPhysics(),
      slivers: slivers,
    );

    final primary = Theme.of(context).colorScheme.primary;
    return Listener(
      key: _itemsAreaKey,
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) => _handleMarqueePointerDown(controller, e),
      onPointerMove: (e) {
        if (_internalDragActive) {
          _internalDragGlobalPos = e.position;
          _syncInternalDragAutoScroll();
        }
        _handleMarqueePointerMove(controller, e);
      },
      onPointerUp: (e) {
        if (_internalDragActive) {
          _internalDragActive = false;
          _internalDragGlobalPos = null;
          _stopInternalDragAutoScroll();
        }
        _handleMarqueePointerEnd(controller, e.pointer, e.localPosition);
      },
      onPointerCancel: (e) {
        if (_internalDragActive) {
          _internalDragActive = false;
          _internalDragGlobalPos = null;
          _stopInternalDragAutoScroll();
        }
        _handleMarqueePointerEnd(controller, e.pointer, e.localPosition);
      },
      child: Stack(
        children: [
          view,
          ValueListenableBuilder<Rect?>(
            valueListenable: _marqueeRectNotifier,
            builder: (context, rect, _) {
              if (!_marqueeActive || rect == null) {
                return const SizedBox.shrink();
              }
              return Positioned.fromRect(
                rect: rect,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: primary.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: primary.withValues(alpha: 0.85),
                        width: 1.5,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  bool _shouldShowContinueWatching(DriveController controller) =>
      controller.activeView == DriveView.myDrive &&
      controller.currentFolderId == null &&
      controller.searchQuery.isEmpty &&
      controller.activeFilter == DriveFilter.all &&
      controller.activeTag == null &&
      controller.continueWatchingItems.isNotEmpty;

  Widget _buildContinueWatchingSection(
    DriveController controller, {
    required bool isWide,
  }) {
    final theme = Theme.of(context);
    final items = controller.continueWatchingItems.take(10).toList();
    return Padding(
      padding: EdgeInsets.fromLTRB(isWide ? 16 : 14, 14, 0, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 14, bottom: 12),
            child: Row(
              children: [
                Icon(
                  Icons.play_circle_outline_rounded,
                  color: theme.colorScheme.primary,
                  size: 22,
                ),
                const SizedBox(width: 8),
                Text(
                  'Continue Watching',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            height: 190,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.only(right: isWide ? 16 : 14),
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (context, index) {
                final item = items[index];
                final thumbnail = controller.getCachedThumbnail(item);
                if (thumbnail == null && !controller.isThumbnailChecked(item)) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) {
                      controller.ensureThumbnail(
                        item,
                        allowOffscreenFolder: true,
                      );
                    }
                  });
                }
                final progress = item.playbackDurationMs > 0
                    ? (item.playbackPositionMs / item.playbackDurationMs).clamp(
                        0.0,
                        1.0,
                      )
                    : 0.0;
                return SizedBox(
                  width: isWide ? 190 : 164,
                  child: Material(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(14),
                    clipBehavior: Clip.antiAlias,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        InkWell(
                          onTap: () => _openContinueWatchingVideo(item),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    if (thumbnail != null)
                                      Image.file(thumbnail, fit: BoxFit.cover)
                                    else
                                      ColoredBox(
                                        color: theme.colorScheme.surface,
                                        child: Icon(
                                          Icons.movie_outlined,
                                          color: theme.colorScheme.primary,
                                          size: 34,
                                        ),
                                      ),
                                    Center(
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          color: Colors.black.withValues(
                                            alpha: 0.55,
                                          ),
                                          shape: BoxShape.circle,
                                        ),
                                        child: const Padding(
                                          padding: EdgeInsets.all(7),
                                          child: Icon(
                                            Icons.play_arrow_rounded,
                                            color: Colors.white,
                                            size: 24,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  10,
                                  8,
                                  10,
                                  4,
                                ),
                                child: Text(
                                  item.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  10,
                                  0,
                                  10,
                                  8,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(4),
                                      child: LinearProgressIndicator(
                                        value: progress,
                                        minHeight: 4,
                                        backgroundColor: theme
                                            .colorScheme
                                            .onSurface
                                            .withValues(alpha: 0.12),
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      '${(progress * 100).round()}% watched',
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            color: theme.colorScheme.onSurface
                                                .withValues(alpha: 0.65),
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        Positioned(
                          top: 4,
                          right: 4,
                          child: IconButton(
                            tooltip: 'Remove from Continue Watching',
                            onPressed: () async {
                              final confirmed = await showDialog<bool>(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: Text(
                                    'Remove "${item.name}" from Continue Watching?',
                                  ),
                                  content: const Text(
                                    'The video file will not be deleted.',
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.pop(ctx, false),
                                      child: const Text('Cancel'),
                                    ),
                                    FilledButton(
                                      onPressed: () => Navigator.pop(ctx, true),
                                      child: const Text('Remove'),
                                    ),
                                  ],
                                ),
                              );
                              if (confirmed != true || !context.mounted) return;
                              unawaited(
                                controller.removeFromContinueWatching(item.id),
                              );
                            },
                            style: IconButton.styleFrom(
                              backgroundColor: Colors.black.withValues(
                                alpha: 0.62,
                              ),
                              foregroundColor: Colors.white,
                              minimumSize: const Size(36, 36),
                              maximumSize: const Size(36, 36),
                              padding: EdgeInsets.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            icon: const Icon(Icons.close_rounded, size: 18),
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
      ),
    );
  }

  void _openContinueWatchingVideo(DriveItem item) {
    final controller = context.read<DriveController>();
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => MediaViewerScreen(
          items: [item],
          initialIndex: 0,
          onDownload: (current) => _handleDownload(controller, current),
          onShowDetails: _showDetailsDialog,
        ),
      ),
    );
  }

  void _openMediaTimeline(DriveController controller) {
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => MediaTimelineScreen(
          onOpenMedia: (items, index) {
            Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => MediaViewerScreen(
                  items: items,
                  initialIndex: index,
                  onDownload: (item) => _handleDownload(controller, item),
                  onShowDetails: _showDetailsDialog,
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  void _openNewWordDocument() {
    Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => const DocxEditorScreen()),
    );
  }

  void _openNewMarkdownDocument() {
    Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => const MarkdownEditorScreen()),
    );
  }

  void _openWordDocument(DriveItem item, {bool readOnly = false}) {
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            DocxEditorScreen(existingItem: item, readOnly: readOnly),
      ),
    );
  }

  void _openMarkdownDocument(DriveItem item, {bool readOnly = false}) {
    final controller = context.read<DriveController>();
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => MarkdownEditorScreen(
          existingItem: item,
          readOnly: readOnly,
          onDownload: (current) => _handleDownload(controller, current),
        ),
      ),
    );
  }

  void _openNewSpreadsheet() {
    Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => const XlsxEditorScreen()),
    );
  }

  void _openSpreadsheet(DriveItem item, {bool readOnly = false}) {
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            XlsxEditorScreen(existingItem: item, readOnly: readOnly),
      ),
    );
  }

  void _openNewPresentation() {
    Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => const PptxEditorScreen()),
    );
  }

  void _openPresentation(DriveItem item, {bool readOnly = false}) {
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            PptxEditorScreen(existingItem: item, readOnly: readOnly),
      ),
    );
  }

  void _openMediaPreview(DriveController controller, DriveItem item) {
    if (MediaViewerScreen.isAudio(item)) {
      final audioItems = controller.items
          .where(MediaViewerScreen.isAudio)
          .toList();
      final startIndex = audioItems.indexWhere((track) => track.id == item.id);
      if (startIndex < 0) {
        audioItems.insert(0, item);
      }

      unawaited(
        controller.audioPlayback.playQueue(
          playlist: audioItems,
          startIndex: startIndex < 0 ? 0 : startIndex,
          onAbortStream: controller.abortMediaStreamsFor,
          resolver: (track) async {
            if (track.chunks.isNotEmpty &&
                (!track.encrypted || controller.hasPassphrase)) {
              final uri = await controller.getVideoStreamUri(track);
              return (streamUri: uri, file: null);
            }
            final file = await controller.downloadItemToCache(track);
            return (streamUri: null, file: file);
          },
        ),
      );
      MiniAudioPlayer.showExpandedPlayer(
        context,
        service: controller.audioPlayback,
      );
      return;
    }

    if (MediaViewerScreen.isPdf(item) ||
        MediaViewerScreen.isSpreadsheet(item) ||
        MediaViewerScreen.isTextCode(item) ||
        MediaViewerScreen.isZip(item)) {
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
        .where(
          (e) =>
              MediaViewerScreen.canPreview(e) &&
              !MediaViewerScreen.isPdf(e) &&
              !MediaViewerScreen.isSpreadsheet(e) &&
              !MediaViewerScreen.isTextCode(e) &&
              !MediaViewerScreen.isZip(e),
        )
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
              FerroMenuEntry(
                value: selectedItems.every((i) => i.starred)
                    ? 'unstar'
                    : 'star',
                icon: selectedItems.every((i) => i.starred)
                    ? Icons.star_outline_rounded
                    : Icons.star_rounded,
                iconColor: const Color(0xFFF5B301),
                label: selectedItems.every((i) => i.starred)
                    ? 'Remove from Starred'
                    : 'Add to Starred',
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
      case 'star':
        await controller.setStarredMultiple(selectedItems, true);
        if (mounted) _clearSelection();
      case 'unstar':
        await controller.setStarredMultiple(selectedItems, false);
        if (mounted) _clearSelection();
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

  Future<void> _showVersionHistorySheet(
    DriveController controller,
    DriveItem item,
  ) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) {
        return Consumer<DriveController>(
          builder: (ctx, ctrl, _) {
            final current =
                ctrl.items.where((i) => i.id == item.id).firstOrNull ?? item;
            final revisions = current.revisions;
            final theme = Theme.of(ctx);
            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(ctx).size.height * 0.72,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                      child: Row(
                        children: [
                          const Icon(Icons.history_rounded),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Version history',
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Text(
                                  current.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    if (revisions.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(28),
                        child: Text(
                          'No saved previous versions for this file.',
                          textAlign: TextAlign.center,
                        ),
                      )
                    else
                      Flexible(
                        child: ListView.separated(
                          shrinkWrap: true,
                          itemCount: revisions.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (_, index) {
                            final rev = revisions[index];
                            return ListTile(
                              leading: const Icon(Icons.restore_page_outlined),
                              title: Text(
                                FormatUtils.formatDate(rev.savedAt),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: Text(
                                '${FormatUtils.formatBytes(rev.size)}'
                                '${rev.encrypted ? ' · Encrypted' : ''}',
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  TextButton(
                                    onPressed: () async {
                                      await ctrl.restoreRevision(current, rev);
                                      if (ctx.mounted) Navigator.pop(ctx);
                                    },
                                    child: const Text('Restore'),
                                  ),
                                  IconButton(
                                    tooltip: 'Delete revision',
                                    icon: const Icon(
                                      Icons.delete_outline_rounded,
                                      color: Colors.redAccent,
                                      size: 20,
                                    ),
                                    onPressed: () =>
                                        ctrl.deleteRevision(current, rev),
                                  ),
                                ],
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
        );
      },
    );
  }

  Future<void> _openFolderWithVaultCheck(
    DriveController controller,
    DriveItem folder,
  ) async {
    if (controller.isVaultFolder(folder.id) &&
        !controller.isVaultUnlocked(folder.id)) {
      final canBio =
          controller.biometricUnlockEnabled &&
          await controller.isBiometricAvailable();
      if (!mounted) return;
      final res = await showDialog<String>(
        context: context,
        builder: (_) => VaultPassphraseDialog(
          folderName: folder.name,
          isSetup: false,
          onVerify: (pass) => controller.unlockFolderVault(folder.id, pass),
          onBiometricUnlock: canBio
              ? () => controller.authenticateWithBiometrics(
                  reason: 'Unlock vault "${folder.name}"',
                )
              : null,
        ),
      );
      if (res == null || !mounted) return;
    }
    await controller.openFolder(folder);
  }

  Future<void> _showVaultSettingsDialog(
    DriveController controller,
    DriveItem folder,
  ) async {
    if (controller.isVaultFolder(folder.id)) {
      final action = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Vault: ${folder.name}'),
          content: const Text(
            'This folder is locked as a Vault. Files uploaded inside it are encrypted when your encryption passphrase is set.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('lock'),
              child: const Text('Lock now'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('remove'),
              child: const Text('Remove lock'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Done'),
            ),
          ],
        ),
      );
      if (action == 'lock') {
        controller.lockFolderVault(folder.id);
      } else if (action == 'remove') {
        await controller.removeFolderVault(folder.id);
      }
      return;
    }

    final pass = await showDialog<String>(
      context: context,
      builder: (_) =>
          VaultPassphraseDialog(folderName: folder.name, isSetup: true),
    );
    if (pass == null || !mounted) return;
    await controller.enableFolderVault(folder.id, pass);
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
          unawaited(_openFolderWithVaultCheck(controller, item));
        } else if (DocxCodec.isDocxMimeOrName(
          mimeType: item.mimeType,
          fileName: item.name,
        )) {
          _openWordDocument(item, readOnly: controller.viewingTrash);
        } else if (XlsxCodec.isSpreadsheetMimeOrName(
          mimeType: item.mimeType,
          fileName: item.name,
        )) {
          _openSpreadsheet(item, readOnly: controller.viewingTrash);
        } else if (PptxCodec.isPptxMimeOrName(
          mimeType: item.mimeType,
          fileName: item.name,
        )) {
          _openPresentation(item, readOnly: controller.viewingTrash);
        } else if (MarkdownEditorScreen.isMarkdownMimeOrName(
          mimeType: item.mimeType,
          fileName: item.name,
        )) {
          _openMarkdownDocument(item, readOnly: controller.viewingTrash);
        } else if (MediaViewerScreen.canPreview(item)) {
          _openMediaPreview(controller, item);
        }
      case DriveItemAction.openWith:
        _handleOpenWith(controller, item);
      case DriveItemAction.editTags:
        _showEditTagsDialog(controller, item);
      case DriveItemAction.setFolderColor:
        _showFolderColorDialog(controller, item);
      case DriveItemAction.toggleVault:
        unawaited(_showVaultSettingsDialog(controller, item));
      case DriveItemAction.select:
        _toggleSelection(item, visibleItems: controller.items);
      case DriveItemAction.download:
        _handleDownload(controller, item);
      case DriveItemAction.downloadAsZip:
        _handleDownloadFolderAsZip(controller, item);
      case DriveItemAction.toggleStar:
        controller.toggleStar(item);
      case DriveItemAction.toggleOffline:
        controller.toggleOfflinePin(item);
      case DriveItemAction.versionHistory:
        _showVersionHistorySheet(controller, item);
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

  Widget _buildTile(
    DriveController controller,
    DriveItem item,
    List<DriveItem> selectedItems,
  ) {
    final thumb = controller.getCachedThumbnail(item);
    if (thumb == null &&
        !controller.isThumbnailChecked(item) &&
        MediaViewerScreen.canPreview(item) &&
        !MediaViewerScreen.isSpreadsheet(item) &&
        !MediaViewerScreen.isPdf(item) &&
        !MediaViewerScreen.isAudio(item) &&
        !MediaViewerScreen.isTextCode(item) &&
        !MediaViewerScreen.isZip(item)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) controller.ensureThumbnail(item);
      });
    }
    final isSelected = _selectedIds.contains(item.id);
    final inSelectionMode = selectedItems.isNotEmpty;

    return KeyedSubtree(
      key: _keyForItem(item.id),
      child: DriveItemTile(
        item: item,
        gridMode: controller.gridView,
        inTrash: controller.viewingTrash,
        thumbnailFile: thumb,
        selected: isSelected,
        selectionMode: inSelectionMode,
        searchSnippet: controller.searchSnippetFor(item.id),
        enableInternalDrag: !controller.viewingTrash,
        onInternalDragChanged: (active) {
          _internalDragActive = active;
          if (!active) {
            _internalDragGlobalPos = null;
            _stopInternalDragAutoScroll();
          }
        },
        dragItemsBuilder: () =>
            isSelected && selectedItems.length > 1 ? selectedItems : [item],
        onDropItems: item.isFolder && !controller.viewingTrash
            ? (dragged) {
                unawaited(controller.moveItems(dragged, item.id));
                if (_selectionMode) _clearSelection();
              }
            : null,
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
          if (_marqueeSuppressTap) return;
          final ctrlPressed =
              HardwareKeyboard.instance.isControlPressed ||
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
            if (item.isFile &&
                DocxCodec.isDocxMimeOrName(
                  mimeType: item.mimeType,
                  fileName: item.name,
                )) {
              _openWordDocument(item, readOnly: true);
            } else if (item.isFile &&
                XlsxCodec.isSpreadsheetMimeOrName(
                  mimeType: item.mimeType,
                  fileName: item.name,
                )) {
              _openSpreadsheet(item, readOnly: true);
            } else if (item.isFile &&
                PptxCodec.isPptxMimeOrName(
                  mimeType: item.mimeType,
                  fileName: item.name,
                )) {
              _openPresentation(item, readOnly: true);
            } else if (item.isFile &&
                MarkdownEditorScreen.isMarkdownMimeOrName(
                  mimeType: item.mimeType,
                  fileName: item.name,
                )) {
              _openMarkdownDocument(item, readOnly: true);
            } else {
              _showDetailsDialog(item);
            }
          } else if (item.isFolder) {
            _clearSelection();
            unawaited(_openFolderWithVaultCheck(controller, item));
          } else if (DocxCodec.isDocxMimeOrName(
            mimeType: item.mimeType,
            fileName: item.name,
          )) {
            _openWordDocument(item);
          } else if (XlsxCodec.isSpreadsheetMimeOrName(
            mimeType: item.mimeType,
            fileName: item.name,
          )) {
            _openSpreadsheet(item);
          } else if (PptxCodec.isPptxMimeOrName(
            mimeType: item.mimeType,
            fileName: item.name,
          )) {
            _openPresentation(item);
          } else if (MarkdownEditorScreen.isMarkdownMimeOrName(
            mimeType: item.mimeType,
            fileName: item.name,
          )) {
            _openMarkdownDocument(item);
          } else if (MediaViewerScreen.canPreview(item)) {
            _openMediaPreview(controller, item);
          } else {
            _showDetailsDialog(item);
          }
        },
        onAction: (action) => _handleItemAction(controller, item, action),
      ),
    );
  }
}
