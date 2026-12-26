import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/drive_item.dart';
import '../models/transfer_task.dart';
import '../services/format_utils.dart';
import '../services/office_file_utils.dart';
import '../services/pptx_codec.dart';
import '../state/drive_controller.dart';

class PptxEditorScreen extends StatefulWidget {
  const PptxEditorScreen({
    super.key,
    this.existingItem,
    this.initialTitle = 'Untitled presentation',
    this.readOnly = false,
  });

  final DriveItem? existingItem;
  final String initialTitle;
  final bool readOnly;

  @override
  State<PptxEditorScreen> createState() => _PptxEditorScreenState();
}

class _PptxEditorScreenState extends State<PptxEditorScreen> {
  static const Color _pptOrange = Color(0xFFD24726);
  static const int _maxUndoHistory = 60;

  static const List<({String name, int bg, int title, int body})> _slideThemes = [
    (name: 'Clean White', bg: 0xFFFFFFFF, title: 0xFF18202C, body: 0xFF334155),
    (name: 'Warm Cream', bg: 0xFFFAF6F0, title: 0xFF2C221E, body: 0xFF574A42),
    (name: 'Dark Slate', bg: 0xFF111827, title: 0xFFF8FAFC, body: 0xFFCBD5E1),
    (name: 'Midnight Blue', bg: 0xFF0F2942, title: 0xFFFFFFFF, body: 0xFFBFDBFE),
    (name: 'Forest', bg: 0xFF123524, title: 0xFFECFDF5, body: 0xFFA7F3D0),
    (name: 'Terracotta', bg: 0xFF7C2D12, title: 0xFFFFF7ED, body: 0xFFFED7AA),
  ];

  final TextEditingController _titleCtrl = TextEditingController();
  final TextEditingController _slideTitleCtrl = TextEditingController();
  final TextEditingController _slideBodyCtrl = TextEditingController();
  final TextEditingController _slideSecondaryCtrl = TextEditingController();
  final TextEditingController _notesCtrl = TextEditingController();
  final TransferControl _loadControl = TransferControl();

  late PptxPresentation _presentation;
  final List<PptxPresentation> _undoStack = [];
  final List<PptxPresentation> _redoStack = [];

  DriveItem? _savedItem;
  late bool _readOnlyMode;
  bool _showNotes = false;
  bool _loading = false;
  bool _saving = false;
  bool _dirty = false;
  bool _syncingFields = false;
  String? _loadError;
  bool _tooLarge = false;
  String _loadStage = 'Opening presentation…';
  int _receivedBytes = 0;
  int _totalBytes = 0;
  int _slideIndex = 0;

  bool get _canEdit => !_readOnlyMode && !widget.readOnly;

  PptxSlide get _slide {
    if (_presentation.slides.isEmpty) {
      _presentation.slides.add(PptxPresentation.empty().slides.first);
    }
    return _presentation.slides[
        _slideIndex.clamp(0, _presentation.slides.length - 1)];
  }

  @override
  void initState() {
    super.initState();
    _savedItem = widget.existingItem;
    _readOnlyMode = widget.readOnly;
    final initialName = widget.existingItem != null
        ? PptxCodec.stripPptxExtension(widget.existingItem!.name)
        : widget.initialTitle;
    _titleCtrl.text = initialName;
    _titleCtrl.addListener(_onDocTitleChanged);

    _slideTitleCtrl.addListener(_onSlideFieldsChanged);
    _slideBodyCtrl.addListener(_onSlideFieldsChanged);
    _slideSecondaryCtrl.addListener(_onSlideFieldsChanged);
    _notesCtrl.addListener(_onSlideFieldsChanged);

    _presentation = PptxPresentation.empty(title: initialName);
    if (widget.existingItem != null) {
      _loadExisting(widget.existingItem!);
    } else {
      _syncFieldsFromSlide();
    }
  }

  void _onDocTitleChanged() {
    if (!_canEdit) return;
    final baseName = _savedItem != null
        ? PptxCodec.stripPptxExtension(_savedItem!.name)
        : widget.initialTitle;
    if (_titleCtrl.text.trim() != baseName.trim() && !_dirty) {
      setState(() => _dirty = true);
    }
  }

  void _onSlideFieldsChanged() {
    if (_syncingFields || !_canEdit || _loading || _loadError != null) return;
    final s = _slide;
    final changed = s.title != _slideTitleCtrl.text ||
        s.body != _slideBodyCtrl.text ||
        s.secondaryBody != _slideSecondaryCtrl.text ||
        s.notes != _notesCtrl.text;
    if (!changed) return;
    setState(() {
      s.title = _slideTitleCtrl.text;
      s.body = _slideBodyCtrl.text;
      s.secondaryBody = _slideSecondaryCtrl.text;
      s.notes = _notesCtrl.text;
      _dirty = true;
    });
  }

  void _syncFieldsFromSlide() {
    _syncingFields = true;
    try {
      final s = _slide;
      _slideTitleCtrl.text = s.title;
      _slideBodyCtrl.text = s.body;
      _slideSecondaryCtrl.text = s.secondaryBody;
      _notesCtrl.text = s.notes;
    } finally {
      _syncingFields = false;
    }
  }

  Future<void> _loadExisting(DriveItem item) async {
    final controller = context.read<DriveController>();
    setState(() {
      _loading = true;
      _loadError = null;
      _tooLarge = false;
      _loadStage = 'Checking presentation…';
      _receivedBytes = 0;
      _totalBytes = item.size;
    });

    try {
      PptxCodec.checkSizeLimit(item.name, item.size);
      final file = await controller.downloadItemToCache(
        item,
        control: _loadControl,
        onProgress: (received, total, stage) {
          if (!mounted) return;
          setState(() {
            _receivedBytes = received;
            _totalBytes = total > 0 ? total : item.size;
            _loadStage = stage;
          });
        },
      );
      if (!mounted) return;
      setState(() => _loadStage = 'Parsing slides…');
      final parsed = await PptxCodec.parseFile(file);
      if (!mounted) return;
      setState(() {
        _presentation = parsed;
        _slideIndex = 0;
        _dirty = false;
        _undoStack.clear();
        _redoStack.clear();
        _loading = false;
      });
      _syncFieldsFromSlide();
    } on TransferCancelledException {
      // Closed while loading.
    } on PptxTooLargeException catch (e) {
      if (!mounted) return;
      setState(() {
        _tooLarge = true;
        _loadError = e.message;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = OfficeFileUtils.friendlyError(
          e,
          formatLabel: 'PowerPoint (.pptx)',
        );
        _loading = false;
      });
    }
  }

  void _pushUndoSnapshot() {
    _undoStack.add(_presentation.deepCopy());
    if (_undoStack.length > _maxUndoHistory) _undoStack.removeAt(0);
    _redoStack.clear();
  }

  void _undo() {
    if (!_canEdit || _undoStack.isEmpty) return;
    _redoStack.add(_presentation.deepCopy());
    setState(() {
      _presentation = _undoStack.removeLast();
      _slideIndex = _slideIndex.clamp(0, _presentation.slides.length - 1);
      _dirty = true;
    });
    _syncFieldsFromSlide();
  }

  void _redo() {
    if (!_canEdit || _redoStack.isEmpty) return;
    _undoStack.add(_presentation.deepCopy());
    setState(() {
      _presentation = _redoStack.removeLast();
      _slideIndex = _slideIndex.clamp(0, _presentation.slides.length - 1);
      _dirty = true;
    });
    _syncFieldsFromSlide();
  }

  void _goToSlide(int index) {
    final target = index.clamp(0, _presentation.slides.length - 1);
    if (target == _slideIndex) return;
    setState(() => _slideIndex = target);
    _syncFieldsFromSlide();
  }

  void _addSlide() {
    if (!_canEdit) return;
    _pushUndoSnapshot();
    final template = _slide;
    final newSlide = PptxSlide(
      title: 'Slide ${_presentation.slides.length + 1}',
      body: 'Add your key points here…',
      layout: PptxSlideLayout.titleAndContent,
      backgroundArgb: template.backgroundArgb,
      titleColorArgb: template.titleColorArgb,
      bodyColorArgb: template.bodyColorArgb,
    );
    setState(() {
      _presentation.slides.insert(_slideIndex + 1, newSlide);
      _slideIndex++;
      _dirty = true;
    });
    _syncFieldsFromSlide();
  }

  void _duplicateSlide() {
    if (!_canEdit) return;
    _pushUndoSnapshot();
    setState(() {
      _presentation.slides.insert(_slideIndex + 1, _slide.deepCopy());
      _slideIndex++;
      _dirty = true;
    });
    _syncFieldsFromSlide();
  }

  void _deleteSlide() {
    if (!_canEdit) return;
    if (_presentation.slides.length <= 1) {
      _showNotice('A presentation must contain at least one slide.');
      return;
    }
    _pushUndoSnapshot();
    setState(() {
      _presentation.slides.removeAt(_slideIndex);
      _slideIndex = _slideIndex.clamp(0, _presentation.slides.length - 1);
      _dirty = true;
    });
    _syncFieldsFromSlide();
  }

  void _moveSlide(int delta) {
    if (!_canEdit) return;
    final target = _slideIndex + delta;
    if (target < 0 || target >= _presentation.slides.length) return;
    _pushUndoSnapshot();
    setState(() {
      final moved = _presentation.slides.removeAt(_slideIndex);
      _presentation.slides.insert(target, moved);
      _slideIndex = target;
      _dirty = true;
    });
  }

  void _setLayout(PptxSlideLayout layout) {
    if (!_canEdit) return;
    _pushUndoSnapshot();
    setState(() {
      _slide.layout = layout;
      if (layout == PptxSlideLayout.title) {
        _slide.titleAlign = PptxAlign.center;
      }
      _dirty = true;
    });
  }

  void _applyTheme(int bg, int title, int body) {
    if (!_canEdit) return;
    _pushUndoSnapshot();
    setState(() {
      _slide.backgroundArgb = bg;
      _slide.titleColorArgb = title;
      _slide.bodyColorArgb = body;
      _dirty = true;
    });
  }

  void _setTitleAlign(PptxAlign align) {
    if (!_canEdit) return;
    _pushUndoSnapshot();
    setState(() {
      _slide.titleAlign = align;
      _dirty = true;
    });
  }

  void _startSlideshow() {
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => _SlideshowScreen(
          slides: _presentation.slides,
          initialIndex: _slideIndex,
        ),
      ),
    );
  }

  void _showNotice(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? Colors.redAccent.shade700 : null,
      ),
    );
  }

  Future<bool> _savePresentation({
    String? overrideFileName,
    bool saveAsCopy = false,
  }) async {
    if (_saving || _loading) return false;
    final controller = context.read<DriveController>();
    final fileName = PptxCodec.ensurePptxExtension(
      overrideFileName ?? _titleCtrl.text,
    );

    setState(() => _saving = true);
    try {
      final pres = PptxPresentation(
        title: PptxCodec.stripPptxExtension(fileName),
        slides: _presentation.slides,
      );
      final bytes = await PptxCodec.encodeAsync(pres);
      final saved = await controller.saveDocumentBytes(
        fileName: fileName,
        bytes: bytes,
        mimeType: PptxCodec.pptxMimeType,
        existingItem: saveAsCopy ? null : _savedItem,
      );
      if (!mounted) return saved != null;
      if (saved != null) {
        setState(() {
          if (!saveAsCopy) {
            _savedItem = saved;
            _dirty = false;
            final display = PptxCodec.stripPptxExtension(saved.name);
            if (_titleCtrl.text.trim() != display) {
              _titleCtrl.text = display;
            }
          }
        });
        _showNotice(
          saveAsCopy
              ? 'Saved copy as "${saved.name}"'
              : 'Saved "${saved.name}"',
        );
        return true;
      }
      return false;
    } catch (e) {
      _showNotice(
        'Could not save presentation: ${OfficeFileUtils.friendlyError(e, formatLabel: 'PowerPoint (.pptx)')}',
        isError: true,
      );
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _showSaveAsCopyDialog() async {
    final current = PptxCodec.stripPptxExtension(
      PptxCodec.ensurePptxExtension(_titleCtrl.text),
    );
    final ctrl = TextEditingController(text: '$current (copy)');
    final chosen = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Save a copy in Drive'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Presentation name',
            suffixText: '.pptx',
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('Save copy'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (chosen != null && chosen.trim().isNotEmpty) {
      await _savePresentation(overrideFileName: chosen, saveAsCopy: true);
    }
  }

  Future<void> _showRenameDialog() async {
    final ctrl = TextEditingController(text: _titleCtrl.text);
    final chosen = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename presentation'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Presentation name',
            suffixText: '.pptx',
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('Apply'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (chosen != null && chosen.trim().isNotEmpty) {
      setState(() {
        _titleCtrl.text = PptxCodec.stripPptxExtension(chosen.trim());
        _dirty = true;
      });
    }
  }

  Future<void> _exportToDevice() async {
    try {
      final fileName = PptxCodec.ensurePptxExtension(_titleCtrl.text);
      String? targetDir;
      try {
        final dirUri = await FilePicker.pickDirectory(
          dialogTitle: 'Choose folder to export "$fileName"',
        );
        if (dirUri != null && dirUri.scheme == 'file') {
          targetDir = dirUri.toFilePath();
        }
      } catch (_) {}
      targetDir ??= await OfficeFileUtils.resolveExportDirectory();

      final pres = PptxPresentation(
        title: PptxCodec.stripPptxExtension(fileName),
        slides: _presentation.slides,
      );
      final bytes = await PptxCodec.encodeAsync(pres);
      final savedPath = await OfficeFileUtils.writeExportFile(
        targetDir,
        fileName,
        bytes,
      );
      _showNotice('Exported to $savedPath');
    } catch (e) {
      _showNotice(
        'Export failed: ${OfficeFileUtils.friendlyError(e, formatLabel: 'PowerPoint (.pptx)')}',
        isError: true,
      );
    }
  }

  Future<void> _downloadOriginalItem() async {
    final item = widget.existingItem;
    if (item == null) return;
    try {
      final controller = context.read<DriveController>();
      final dir = await OfficeFileUtils.resolveExportDirectory();
      await controller.downloadItem(item, '$dir/${item.name}');
    } catch (e) {
      _showNotice(
        'Download failed: ${OfficeFileUtils.friendlyError(e, formatLabel: 'PowerPoint (.pptx)')}',
        isError: true,
      );
    }
  }

  void _showInfoDialog() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Presentation info'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _infoRow('File name', PptxCodec.ensurePptxExtension(_titleCtrl.text)),
            _infoRow('Slides', '${_presentation.slides.length}'),
            _infoRow('Current slide', '${_slideIndex + 1}'),
            if (_savedItem != null) ...[
              _infoRow('Stored size', FormatUtils.formatBytes(_savedItem!.size)),
              _infoRow(
                'Encryption',
                _savedItem!.encrypted ? 'AES-256-GCM' : 'None',
              ),
              _infoRow('Updated', FormatUtils.formatDate(_savedItem!.updatedAt)),
            ],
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

  Widget _infoRow(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 112,
              child: Text(
                label,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            Expanded(child: SelectableText(value)),
          ],
        ),
      );

  Future<bool> _confirmLeaveIfDirty() async {
    if (!_dirty || !_canEdit) return true;
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Unsaved changes'),
        content: Text(
          'Save changes to "${PptxCodec.ensurePptxExtension(_titleCtrl.text)}" before closing?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'discard'),
            child: const Text(
              'Discard',
              style: TextStyle(color: Colors.redAccent),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'cancel'),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: _pptOrange),
            onPressed: () => Navigator.pop(ctx, 'save'),
            child: const Text('Save & close'),
          ),
        ],
      ),
    );
    if (choice == 'discard') return true;
    if (choice == 'save') return _savePresentation();
    return false;
  }

  String _layoutLabel(PptxSlideLayout layout) => switch (layout) {
        PptxSlideLayout.title => 'Title slide',
        PptxSlideLayout.titleAndContent => 'Title & content',
        PptxSlideLayout.twoColumn => 'Two column',
        PptxSlideLayout.blank => 'Blank',
      };

  @override
  void dispose() {
    _loadControl.cancel();
    _titleCtrl.dispose();
    _slideTitleCtrl.dispose();
    _slideBodyCtrl.dispose();
    _slideSecondaryCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isWide = MediaQuery.of(context).size.width >= 820;

    return PopScope(
      canPop: !_dirty || !_canEdit,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final leave = await _confirmLeaveIfDirty();
        if (leave && context.mounted) Navigator.of(context).pop();
      },
      child: CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          if (_canEdit && !_loading && _loadError == null) ...{
            const SingleActivator(LogicalKeyboardKey.keyS, control: true): () {
              _savePresentation();
            },
            const SingleActivator(LogicalKeyboardKey.keyS, meta: true): () {
              _savePresentation();
            },
            const SingleActivator(LogicalKeyboardKey.keyZ, control: true): _undo,
            const SingleActivator(LogicalKeyboardKey.keyZ, meta: true): _undo,
            const SingleActivator(LogicalKeyboardKey.keyY, control: true): _redo,
          },
        },
        child: Scaffold(
          appBar: AppBar(
            backgroundColor: theme.colorScheme.surface,
            surfaceTintColor: Colors.transparent,
            toolbarHeight: 66,
            leading: IconButton(
              tooltip: 'Back',
              icon: const Icon(Icons.arrow_back_rounded),
              onPressed: () async {
                final leave = await _confirmLeaveIfDirty();
                if (leave && context.mounted) Navigator.of(context).pop();
              },
            ),
            titleSpacing: 0,
            title: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: _pptOrange.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(
                    Icons.slideshow_rounded,
                    color: _pptOrange,
                    size: 21,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _titleCtrl,
                              enabled: _canEdit && !_saving,
                              maxLines: 1,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                                fontSize: isWide ? 17 : 15.5,
                              ),
                              decoration: const InputDecoration(
                                isDense: true,
                                filled: false,
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                contentPadding: EdgeInsets.zero,
                                hintText: 'Untitled presentation',
                              ),
                            ),
                          ),
                          if (isWide)
                            Container(
                              margin: const EdgeInsets.only(left: 6, right: 8),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: _pptOrange.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: const Text(
                                '.pptx',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: _pptOrange,
                                ),
                              ),
                            ),
                        ],
                      ),
                      Text(
                        _saving
                            ? 'Saving to Drive…'
                            : !_canEdit
                                ? 'Read-only · Slide ${_slideIndex + 1} / ${_presentation.slides.length}'
                                : _dirty
                                    ? 'Unsaved changes · Slide ${_slideIndex + 1} / ${_presentation.slides.length}'
                                    : (_savedItem != null
                                        ? 'Saved · Slide ${_slideIndex + 1} / ${_presentation.slides.length}'
                                        : 'New presentation · Slide ${_slideIndex + 1} / ${_presentation.slides.length}'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 12,
                          color: _dirty && _canEdit
                              ? const Color(0xFFD97706)
                              : theme.colorScheme.onSurface
                                  .withValues(alpha: 0.6),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            actions: [
              if (!_loading && _loadError == null)
                IconButton(
                  tooltip: 'Present slideshow',
                  onPressed: _startSlideshow,
                  icon: const Icon(Icons.play_arrow_rounded),
                ),
              if (!widget.readOnly && !_loading && _loadError == null)
                IconButton(
                  tooltip: _readOnlyMode ? 'Switch to edit mode' : 'Preview mode',
                  onPressed: () => setState(() => _readOnlyMode = !_readOnlyMode),
                  icon: Icon(
                    _readOnlyMode
                        ? Icons.edit_outlined
                        : Icons.menu_book_outlined,
                  ),
                ),
              if (_canEdit && !_loading && _loadError == null)
                if (isWide)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: FilledButton.icon(
                      onPressed: _saving ? null : _savePresentation,
                      style: FilledButton.styleFrom(
                        backgroundColor: _pptOrange,
                        minimumSize: const Size(0, 40),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                      ),
                      icon: _saving
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.save_rounded, size: 19),
                      label: Text(_saving ? 'Saving…' : 'Save'),
                    ),
                  )
                else
                  IconButton(
                    tooltip: 'Save',
                    onPressed: _saving ? null : _savePresentation,
                    icon: _saving
                        ? const SizedBox(
                            width: 19,
                            height: 19,
                            child: CircularProgressIndicator(strokeWidth: 2.2),
                          )
                        : Icon(
                            Icons.save_rounded,
                            color: _dirty ? _pptOrange : null,
                          ),
                  ),
              PopupMenuButton<String>(
                tooltip: 'Presentation options',
                onSelected: (v) {
                  switch (v) {
                    case 'save_copy':
                      _showSaveAsCopyDialog();
                    case 'export':
                      _exportToDevice();
                    case 'rename':
                      _showRenameDialog();
                    case 'info':
                      _showInfoDialog();
                  }
                },
                itemBuilder: (_) => [
                  if (_canEdit && _loadError == null)
                    const PopupMenuItem(
                      value: 'save_copy',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.file_copy_outlined),
                        title: Text('Save a copy in Drive'),
                      ),
                    ),
                  if (_loadError == null)
                    const PopupMenuItem(
                      value: 'export',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.download_rounded),
                        title: Text('Export .pptx to device'),
                      ),
                    ),
                  if (_canEdit && _loadError == null)
                    const PopupMenuItem(
                      value: 'rename',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.drive_file_rename_outline_rounded),
                        title: Text('Rename presentation'),
                      ),
                    ),
                  const PopupMenuItem(
                    value: 'info',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.info_outline_rounded),
                      title: Text('Presentation info'),
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 4),
            ],
            bottom: PreferredSize(
              preferredSize: Size.fromHeight(
                (!_loading && _loadError == null && _canEdit) ? 51 : 1,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Divider(height: 1, color: theme.colorScheme.outline),
                  if (!_loading && _loadError == null && _canEdit)
                    _buildToolbar(theme),
                ],
              ),
            ),
          ),
          body: _buildBody(theme, isWide: isWide),
        ),
      ),
    );
  }

  Widget _buildToolbar(ThemeData theme) {
    final s = _slide;
    return Container(
      height: 50,
      color: theme.colorScheme.surface,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            _tbIcon(
              tooltip: 'Undo (Ctrl+Z)',
              icon: Icons.undo_rounded,
              enabled: _undoStack.isNotEmpty,
              onTap: _undo,
            ),
            _tbIcon(
              tooltip: 'Redo (Ctrl+Y)',
              icon: Icons.redo_rounded,
              enabled: _redoStack.isNotEmpty,
              onTap: _redo,
            ),
            _tbDivider(theme),
            _tbChip(icon: Icons.add_rounded, label: 'Slide', onTap: _addSlide),
            _tbIcon(
              tooltip: 'Duplicate slide',
              icon: Icons.content_copy_rounded,
              onTap: _duplicateSlide,
            ),
            _tbIcon(
              tooltip: 'Delete slide',
              icon: Icons.delete_outline_rounded,
              enabled: _presentation.slides.length > 1,
              onTap: _deleteSlide,
            ),
            _tbIcon(
              tooltip: 'Move slide earlier',
              icon: Icons.arrow_upward_rounded,
              enabled: _slideIndex > 0,
              onTap: () => _moveSlide(-1),
            ),
            _tbIcon(
              tooltip: 'Move slide later',
              icon: Icons.arrow_downward_rounded,
              enabled: _slideIndex < _presentation.slides.length - 1,
              onTap: () => _moveSlide(1),
            ),
            _tbDivider(theme),
            PopupMenuButton<PptxSlideLayout>(
              tooltip: 'Slide layout',
              onSelected: _setLayout,
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: PptxSlideLayout.title,
                  child: Text('Title slide'),
                ),
                PopupMenuItem(
                  value: PptxSlideLayout.titleAndContent,
                  child: Text('Title & content'),
                ),
                PopupMenuItem(
                  value: PptxSlideLayout.twoColumn,
                  child: Text('Two column'),
                ),
                PopupMenuItem(
                  value: PptxSlideLayout.blank,
                  child: Text('Blank'),
                ),
              ],
              child: Container(
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: theme.colorScheme.outline.withValues(alpha: 0.7),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _layoutLabel(s.layout),
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 2),
                    const Icon(Icons.arrow_drop_down_rounded, size: 18),
                  ],
                ),
              ),
            ),
            _tbDivider(theme),
            PopupMenuButton<int>(
              tooltip: 'Slide theme',
              onSelected: (idx) {
                final t = _slideThemes[idx];
                _applyTheme(t.bg, t.title, t.body);
              },
              itemBuilder: (_) => [
                for (var i = 0; i < _slideThemes.length; i++)
                  PopupMenuItem(
                    value: i,
                    child: Row(
                      children: [
                        Container(
                          width: 20,
                          height: 14,
                          decoration: BoxDecoration(
                            color: Color(_slideThemes[i].bg),
                            borderRadius: BorderRadius.circular(3),
                            border: Border.all(color: Colors.black26),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Text(_slideThemes[i].name),
                      ],
                    ),
                  ),
              ],
              child: Container(
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: theme.colorScheme.outline.withValues(alpha: 0.7),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: Color(s.backgroundArgb),
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.black26),
                      ),
                    ),
                    const SizedBox(width: 6),
                    const Text(
                      'Theme',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            _tbDivider(theme),
            _tbIcon(
              tooltip: 'Align title left',
              icon: Icons.format_align_left_rounded,
              active: s.titleAlign == PptxAlign.left,
              onTap: () => _setTitleAlign(PptxAlign.left),
            ),
            _tbIcon(
              tooltip: 'Align title center',
              icon: Icons.format_align_center_rounded,
              active: s.titleAlign == PptxAlign.center,
              onTap: () => _setTitleAlign(PptxAlign.center),
            ),
            _tbIcon(
              tooltip: 'Align title right',
              icon: Icons.format_align_right_rounded,
              active: s.titleAlign == PptxAlign.right,
              onTap: () => _setTitleAlign(PptxAlign.right),
            ),
            _tbDivider(theme),
            _tbIcon(
              tooltip: 'Speaker notes',
              icon: Icons.sticky_note_2_outlined,
              active: _showNotes,
              onTap: () => setState(() => _showNotes = !_showNotes),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tbIcon({
    required String tooltip,
    required IconData icon,
    required VoidCallback onTap,
    bool active = false,
    bool enabled = true,
  }) {
    final theme = Theme.of(context);
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: enabled ? onTap : null,
        child: Container(
          width: 34,
          height: 32,
          margin: const EdgeInsets.symmetric(horizontal: 1),
          decoration: BoxDecoration(
            color: active
                ? _pptOrange.withValues(alpha: 0.16)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(
            icon,
            size: 19,
            color: !enabled
                ? theme.colorScheme.onSurface.withValues(alpha: 0.28)
                : (active
                    ? _pptOrange
                    : theme.colorScheme.onSurface.withValues(alpha: 0.85)),
          ),
        ),
      ),
    );
  }

  Widget _tbChip({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Container(
          height: 30,
          padding: const EdgeInsets.symmetric(horizontal: 9),
          decoration: BoxDecoration(
            color: _pptOrange.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: _pptOrange),
              const SizedBox(width: 3),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: theme.brightness == Brightness.dark
                      ? const Color(0xFFFF8F73)
                      : _pptOrange,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tbDivider(ThemeData theme) => Container(
        width: 1,
        height: 22,
        margin: const EdgeInsets.symmetric(horizontal: 6),
        color: theme.colorScheme.outline.withValues(alpha: 0.8),
      );

  Widget _buildBody(ThemeData theme, {required bool isWide}) {
    if (_loading) {
      final progress = _totalBytes > 0
          ? (_receivedBytes / _totalBytes).clamp(0.0, 1.0)
          : null;
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(color: _pptOrange),
                const SizedBox(height: 18),
                Text(_loadStage, style: theme.textTheme.titleSmall),
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 6,
                    color: _pptOrange,
                  ),
                ),
                if (_totalBytes > 0) ...[
                  const SizedBox(height: 8),
                  Text(
                    '${FormatUtils.formatBytes(_receivedBytes)} / ${FormatUtils.formatBytes(_totalBytes)}',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    if (_loadError != null) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  _tooLarge
                      ? Icons.slideshow_outlined
                      : Icons.error_outline_rounded,
                  size: 56,
                  color: _tooLarge ? Colors.amber : Colors.redAccent,
                ),
                const SizedBox(height: 14),
                Text(
                  _tooLarge
                      ? 'Presentation is too large to open'
                      : 'Could not open presentation',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                Text(
                  _loadError!,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.72),
                  ),
                ),
                const SizedBox(height: 22),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    if (widget.existingItem != null && !_tooLarge)
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: _pptOrange,
                        ),
                        onPressed: () => _loadExisting(widget.existingItem!),
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('Retry'),
                      ),
                    if (widget.existingItem != null)
                      OutlinedButton.icon(
                        onPressed: _downloadOriginalItem,
                        icon: const Icon(Icons.download_rounded),
                        label: const Text('Save to device'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }

    final isDark = theme.brightness == Brightness.dark;
    final workspaceBg =
        isDark ? const Color(0xFF0B0E14) : const Color(0xFFE7ECF3);

    final canvas = Expanded(
      child: Container(
        color: workspaceBg,
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: Padding(
                  padding: EdgeInsets.all(isWide ? 28 : 14),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 960),
                    child: AspectRatio(
                      aspectRatio: 16 / 9,
                      child: _buildSlideCanvas(_slide, interactive: _canEdit),
                    ),
                  ),
                ),
              ),
            ),
            if (_showNotes)
              Container(
                height: 110,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surface,
                  border: Border(
                    top: BorderSide(color: theme.colorScheme.outline),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'SPEAKER NOTES',
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontSize: 10.5,
                        letterSpacing: 0.9,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Expanded(
                      child: TextField(
                        controller: _notesCtrl,
                        readOnly: !_canEdit,
                        maxLines: null,
                        expands: true,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontSize: 13.5,
                        ),
                        decoration: const InputDecoration(
                          filled: false,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          contentPadding: EdgeInsets.zero,
                          hintText: 'Click to add speaker notes for this slide…',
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

    if (isWide) {
      return Row(
        children: [
          Container(
            width: 196,
            decoration: BoxDecoration(
              color: theme.colorScheme.surface,
              border: Border(
                right: BorderSide(color: theme.colorScheme.outline),
              ),
            ),
            child: ListView.builder(
              padding: const EdgeInsets.all(12),
              itemCount: _presentation.slides.length,
              itemBuilder: (_, i) => _buildThumbnailTile(i, theme),
            ),
          ),
          canvas,
        ],
      );
    }

    return Column(
      children: [
        canvas,
        Container(
          height: 92,
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            border: Border(top: BorderSide(color: theme.colorScheme.outline)),
          ),
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            itemCount: _presentation.slides.length,
            itemBuilder: (_, i) => SizedBox(
              width: 124,
              child: Padding(
                padding: const EdgeInsets.only(right: 8),
                child: _buildThumbnailTile(i, theme, compact: true),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildThumbnailTile(
    int index,
    ThemeData theme, {
    bool compact = false,
  }) {
    final s = _presentation.slides[index];
    final active = index == _slideIndex;
    return Padding(
      padding: EdgeInsets.only(bottom: compact ? 0 : 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => _goToSlide(index),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!compact)
              SizedBox(
                width: 20,
                child: Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '${index + 1}',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: active ? FontWeight.w800 : FontWeight.w500,
                      color: active
                          ? _pptOrange
                          : theme.colorScheme.onSurface.withValues(alpha: 0.55),
                    ),
                  ),
                ),
              ),
            Expanded(
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: Color(s.backgroundArgb),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: active ? _pptOrange : theme.colorScheme.outline,
                      width: active ? 2.2 : 1,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.08),
                        blurRadius: 6,
                      ),
                    ],
                  ),
                  child: s.layout == PptxSlideLayout.blank
                      ? null
                      : Column(
                          crossAxisAlignment:
                              s.titleAlign == PptxAlign.center
                                  ? CrossAxisAlignment.center
                                  : (s.titleAlign == PptxAlign.right
                                      ? CrossAxisAlignment.end
                                      : CrossAxisAlignment.start),
                          mainAxisAlignment: s.layout == PptxSlideLayout.title
                              ? MainAxisAlignment.center
                              : MainAxisAlignment.start,
                          children: [
                            Text(
                              s.title.isEmpty ? 'Untitled' : s.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: compact ? 7 : 8.5,
                                fontWeight: FontWeight.w800,
                                color: Color(s.titleColorArgb),
                              ),
                            ),
                            if (s.body.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Flexible(
                                child: Text(
                                  s.body,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: compact ? 5.5 : 6.5,
                                    color: Color(s.bodyColorArgb),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSlideCanvas(PptxSlide s, {required bool interactive}) {
    final textAlign = switch (s.titleAlign) {
      PptxAlign.center => TextAlign.center,
      PptxAlign.right => TextAlign.right,
      PptxAlign.left => TextAlign.left,
    };

    InputDecoration cleanDeco(String hint, Color color) => InputDecoration(
          filled: false,
          isDense: true,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          contentPadding: EdgeInsets.zero,
          hintText: interactive ? hint : null,
          hintStyle: TextStyle(color: color.withValues(alpha: 0.42)),
        );

    return Container(
      decoration: BoxDecoration(
        color: Color(s.backgroundArgb),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.black12),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.16),
            blurRadius: 28,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      padding: const EdgeInsets.symmetric(horizontal: 42, vertical: 34),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scale = (constraints.maxWidth / 800).clamp(0.45, 1.3);
          final titleSize =
              (s.layout == PptxSlideLayout.title ? 40.0 : 30.0) * scale;
          final bodySize =
              (s.layout == PptxSlideLayout.title ? 20.0 : 18.0) * scale;

          if (s.layout == PptxSlideLayout.blank) {
            return Center(
              child: Text(
                'Blank slide',
                style: TextStyle(
                  fontSize: 16 * scale,
                  color: Color(s.bodyColorArgb).withValues(alpha: 0.45),
                ),
              ),
            );
          }

          if (s.layout == PptxSlideLayout.title) {
            return Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _slideTitleCtrl,
                  readOnly: !interactive,
                  maxLines: null,
                  textAlign: textAlign,
                  style: TextStyle(
                    fontSize: titleSize,
                    fontWeight: s.titleBold ? FontWeight.w800 : FontWeight.w500,
                    color: Color(s.titleColorArgb),
                    height: 1.15,
                  ),
                  decoration: cleanDeco('Click to add title', Color(s.titleColorArgb)),
                ),
                SizedBox(height: 16 * scale),
                TextField(
                  controller: _slideBodyCtrl,
                  readOnly: !interactive,
                  maxLines: null,
                  textAlign: textAlign,
                  style: TextStyle(
                    fontSize: bodySize,
                    color: Color(s.bodyColorArgb),
                    height: 1.35,
                  ),
                  decoration: cleanDeco('Click to add subtitle', Color(s.bodyColorArgb)),
                ),
              ],
            );
          }

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _slideTitleCtrl,
                readOnly: !interactive,
                maxLines: 2,
                textAlign: textAlign,
                style: TextStyle(
                  fontSize: titleSize,
                  fontWeight: s.titleBold ? FontWeight.w800 : FontWeight.w500,
                  color: Color(s.titleColorArgb),
                ),
                decoration: cleanDeco('Click to add slide title', Color(s.titleColorArgb)),
              ),
              SizedBox(height: 12 * scale),
              Container(
                height: 2,
                color: _pptOrange.withValues(alpha: 0.45),
              ),
              SizedBox(height: 16 * scale),
              Expanded(
                child: s.layout == PptxSlideLayout.twoColumn
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _slideBodyCtrl,
                              readOnly: !interactive,
                              maxLines: null,
                              expands: true,
                              textAlignVertical: TextAlignVertical.top,
                              style: TextStyle(
                                fontSize: bodySize,
                                color: Color(s.bodyColorArgb),
                                height: 1.45,
                              ),
                              decoration: cleanDeco('Left column text…', Color(s.bodyColorArgb)),
                            ),
                          ),
                          SizedBox(width: 24 * scale),
                          Expanded(
                            child: TextField(
                              controller: _slideSecondaryCtrl,
                              readOnly: !interactive,
                              maxLines: null,
                              expands: true,
                              textAlignVertical: TextAlignVertical.top,
                              style: TextStyle(
                                fontSize: bodySize,
                                color: Color(s.bodyColorArgb),
                                height: 1.45,
                              ),
                              decoration: cleanDeco('Right column text…', Color(s.bodyColorArgb)),
                            ),
                          ),
                        ],
                      )
                    : TextField(
                        controller: _slideBodyCtrl,
                        readOnly: !interactive,
                        maxLines: null,
                        expands: true,
                        textAlignVertical: TextAlignVertical.top,
                        style: TextStyle(
                          fontSize: bodySize,
                          color: Color(s.bodyColorArgb),
                          height: 1.48,
                        ),
                        decoration: cleanDeco('Click to add content…', Color(s.bodyColorArgb)),
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SlideshowScreen extends StatefulWidget {
  const _SlideshowScreen({
    required this.slides,
    required this.initialIndex,
  });

  final List<PptxSlide> slides;
  final int initialIndex;

  @override
  State<_SlideshowScreen> createState() => _SlideshowScreenState();
}

class _SlideshowScreenState extends State<_SlideshowScreen> {
  late int _index;
  final FocusNode _focusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex.clamp(0, widget.slides.length - 1);
  }

  void _prev() {
    if (_index > 0) setState(() => _index--);
  }

  void _next() {
    if (_index < widget.slides.length - 1) setState(() => _index++);
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.slides[_index];
    final align = switch (s.titleAlign) {
      PptxAlign.center => TextAlign.center,
      PptxAlign.right => TextAlign.right,
      PptxAlign.left => TextAlign.left,
    };

    return KeyboardListener(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: (event) {
        if (event is! KeyDownEvent) return;
        if (event.logicalKey == LogicalKeyboardKey.arrowRight ||
            event.logicalKey == LogicalKeyboardKey.space) {
          _next();
        } else if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
          _prev();
        } else if (event.logicalKey == LogicalKeyboardKey.escape) {
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) {
            final w = MediaQuery.of(context).size.width;
            if (details.localPosition.dx < w * 0.3) {
              _prev();
            } else {
              _next();
            }
          },
          child: Stack(
            children: [
              Center(
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: Container(
                    color: Color(s.backgroundArgb),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 56,
                      vertical: 44,
                    ),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final scale = (constraints.maxWidth / 900).clamp(0.45, 1.8);
                        if (s.layout == PptxSlideLayout.blank) {
                          return const SizedBox.shrink();
                        }
                        if (s.layout == PptxSlideLayout.title) {
                          return Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                s.title,
                                textAlign: align,
                                style: TextStyle(
                                  fontSize: 48 * scale,
                                  fontWeight: s.titleBold
                                      ? FontWeight.w800
                                      : FontWeight.w500,
                                  color: Color(s.titleColorArgb),
                                ),
                              ),
                              if (s.body.isNotEmpty) ...[
                                SizedBox(height: 18 * scale),
                                Text(
                                  s.body,
                                  textAlign: align,
                                  style: TextStyle(
                                    fontSize: 24 * scale,
                                    color: Color(s.bodyColorArgb),
                                  ),
                                ),
                              ],
                            ],
                          );
                        }
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              s.title,
                              textAlign: align,
                              style: TextStyle(
                                fontSize: 36 * scale,
                                fontWeight: s.titleBold
                                    ? FontWeight.w800
                                    : FontWeight.w500,
                                color: Color(s.titleColorArgb),
                              ),
                            ),
                            SizedBox(height: 14 * scale),
                            Container(
                              height: 2.5,
                              color: const Color(0xFFD24726).withValues(alpha: 0.6),
                            ),
                            SizedBox(height: 20 * scale),
                            Expanded(
                              child: s.layout == PptxSlideLayout.twoColumn
                                  ? Row(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Expanded(
                                          child: Text(
                                            s.body,
                                            style: TextStyle(
                                              fontSize: 22 * scale,
                                              color: Color(s.bodyColorArgb),
                                              height: 1.45,
                                            ),
                                          ),
                                        ),
                                        SizedBox(width: 28 * scale),
                                        Expanded(
                                          child: Text(
                                            s.secondaryBody,
                                            style: TextStyle(
                                              fontSize: 22 * scale,
                                              color: Color(s.bodyColorArgb),
                                              height: 1.45,
                                            ),
                                          ),
                                        ),
                                      ],
                                    )
                                  : Text(
                                      s.body,
                                      style: TextStyle(
                                        fontSize: 24 * scale,
                                        color: Color(s.bodyColorArgb),
                                        height: 1.5,
                                      ),
                                    ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ),
              Positioned(
                top: 16,
                right: 16,
                child: IconButton(
                  tooltip: 'Exit slideshow (Esc)',
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black54,
                    foregroundColor: Colors.white,
                  ),
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => Navigator.pop(context),
                ),
              ),
              Positioned(
                bottom: 20,
                left: 0,
                right: 0,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.65),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: Colors.white24),
                    ),
                    child: Text(
                      '${_index + 1} / ${widget.slides.length}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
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
