import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../models/drive_item.dart';
import '../models/transfer_task.dart';
import '../services/docx_codec.dart';
import '../services/format_utils.dart';
import '../services/office_file_utils.dart';
import '../state/drive_controller.dart';
import '../widgets/find_replace_bar.dart';
import '../widgets/styled_paragraph_controller.dart';
import '../widgets/text_input_dialog.dart';

class _EditorBlock {
  _EditorBlock({
    required this.id,
    required this.type,
    required this.align,
    required List<DocxRun> runs,
    required Color defaultTextColor,
  })  : controller = StyledParagraphController(
          runs: runs,
          defaultTextColor: defaultTextColor,
        ),
        focusNode = FocusNode();

  final int id;
  DocxBlockType type;
  DocxAlign align;
  final StyledParagraphController controller;
  final FocusNode focusNode;

  DocxParagraph toParagraph() => DocxParagraph(
        type: type,
        align: align,
        runs: DocxRun.normalize(controller.runs),
      );

  void dispose() {
    controller.dispose();
    focusNode.dispose();
  }
}

class _EditorSnapshot {
  const _EditorSnapshot({
    required this.paragraphs,
    required this.activeIndex,
    required this.cursorOffset,
  });

  final List<DocxParagraph> paragraphs;
  final int activeIndex;
  final int cursorOffset;
}

class DocxEditorScreen extends StatefulWidget {
  const DocxEditorScreen({
    super.key,
    this.existingItem,
    this.initialTitle = 'Untitled document',
    this.readOnly = false,
  });

  final DriveItem? existingItem;
  final String initialTitle;
  final bool readOnly;

  @override
  State<DocxEditorScreen> createState() => _DocxEditorScreenState();
}

class _DocxEditorScreenState extends State<DocxEditorScreen> {
  static const Color _wordBlue = Color(0xFF2B7CD3);
  static const int _maxUndoHistory = 80;

  static const List<({String label, int? argb, Color swatch})> _textColors = [
    (label: 'Default', argb: null, swatch: Color(0xFF18202C)),
    (label: 'Slate', argb: 0xFF64748B, swatch: Color(0xFF64748B)),
    (label: 'Blue', argb: 0xFF2563EB, swatch: Color(0xFF2563EB)),
    (label: 'Teal', argb: 0xFF0D9488, swatch: Color(0xFF0D9488)),
    (label: 'Green', argb: 0xFF16A34A, swatch: Color(0xFF16A34A)),
    (label: 'Amber', argb: 0xFFD97706, swatch: Color(0xFFD97706)),
    (label: 'Red', argb: 0xFFDC2626, swatch: Color(0xFFDC2626)),
    (label: 'Purple', argb: 0xFF7C3AED, swatch: Color(0xFF7C3AED)),
  ];

  final TextEditingController _titleCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  final FocusNode _shortcutFocusNode = FocusNode();
  final TransferControl _loadControl = TransferControl();

  final List<_EditorBlock> _blocks = [];
  final List<_EditorSnapshot> _undoStack = [];
  final List<_EditorSnapshot> _redoStack = [];
  int _nextBlockId = 1;
  int _activeBlockIndex = 0;

  DriveItem? _savedItem;
  late bool _readOnlyMode;
  bool _darkPaper = false;
  bool _initializedPaperTheme = false;
  bool _loading = false;
  bool _saving = false;
  bool _dirty = false;
  bool _handlingStructuralEdit = false;
  String? _loadError;
  bool _tooLarge = false;
  String _loadStage = 'Opening document…';
  int _receivedBytes = 0;
  int _totalBytes = 0;
  Timer? _undoDebounce;
  final TextEditingController _findCtrl = TextEditingController();
  final TextEditingController _replaceCtrl = TextEditingController();
  bool _showFindBar = false;
  bool _findCaseSensitive = false;
  List<({int blockIndex, int start})> _findMatches = const [];
  int _findMatchIndex = 0;

  Color get _paperBg =>
      _darkPaper ? const Color(0xFF151B24) : const Color(0xFFFFFFFF);
  Color get _paperInk =>
      _darkPaper ? const Color(0xFFEEF2F7) : const Color(0xFF18202C);
  Color get _paperMuted =>
      _darkPaper ? const Color(0xFF9AA7B8) : const Color(0xFF64748B);
  Color get _deskBg =>
      _darkPaper ? const Color(0xFF0B0E14) : const Color(0xFFE7ECF3);

  _EditorBlock? get _activeBlock =>
      (_activeBlockIndex >= 0 && _activeBlockIndex < _blocks.length)
          ? _blocks[_activeBlockIndex]
          : null;

  @override
  void initState() {
    super.initState();
    _savedItem = widget.existingItem;
    _readOnlyMode = widget.readOnly;
    final initialName = widget.existingItem != null
        ? DocxCodec.stripDocxExtension(widget.existingItem!.name)
        : widget.initialTitle;
    _titleCtrl.text = initialName;
    _titleCtrl.addListener(_onTitleChanged);

    if (widget.existingItem != null) {
      _loadExistingDocument(widget.existingItem!);
    } else {
      _applyDocument(DocxDocument.empty(title: initialName), markDirty: false);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _blocks.isNotEmpty) {
          _blocks.first.focusNode.requestFocus();
        }
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initializedPaperTheme) {
      _initializedPaperTheme = true;
      final brightness = Theme.of(context).brightness;
      _darkPaper = brightness == Brightness.dark;
      for (final b in _blocks) {
        b.controller.defaultTextColor = _paperInk;
      }
    }
  }

  void _onTitleChanged() {
    if (_savedItem == null && _titleCtrl.text.trim().isEmpty) return;
    final baseName = _savedItem != null
        ? DocxCodec.stripDocxExtension(_savedItem!.name)
        : widget.initialTitle;
    if (_titleCtrl.text.trim() != baseName.trim() && !_dirty) {
      setState(() => _dirty = true);
    }
  }

  Future<void> _loadExistingDocument(DriveItem item) async {
    final controller = context.read<DriveController>();
    setState(() {
      _loading = true;
      _loadError = null;
      _tooLarge = false;
      _loadStage = 'Checking document…';
      _receivedBytes = 0;
      _totalBytes = item.size;
    });

    try {
      DocxCodec.checkSizeLimit(item.name, item.size);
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
      setState(() => _loadStage = 'Reading Word document…');
      final doc = await DocxCodec.parseFile(file);
      if (!mounted) return;
      _applyDocument(doc, markDirty: false);
      setState(() => _loading = false);
    } on TransferCancelledException {
      // Closed while loading.
    } on DocxTooLargeException catch (e) {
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
          formatLabel: 'Word (.docx)',
        );
        _loading = false;
      });
    }
  }

  void _disposeBlocksDeferred(List<_EditorBlock> blocks) {
    if (blocks.isEmpty) return;
    final copy = List<_EditorBlock>.from(blocks);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final b in copy) {
        b.dispose();
      }
    });
  }

  void _clearBlocks() {
    _disposeBlocksDeferred(_blocks);
    _blocks.clear();
  }

  void _applyDocument(
    DocxDocument doc, {
    required bool markDirty,
    int focusIndex = 0,
    int? cursorOffset,
  }) {
    _clearBlocks();
    final source =
        doc.paragraphs.isEmpty ? const [DocxParagraph()] : doc.paragraphs;
    for (final para in source) {
      _blocks.add(_createBlock(para));
    }
    _activeBlockIndex = focusIndex.clamp(0, _blocks.length - 1);
    _dirty = markDirty;
    if (!markDirty) {
      _undoStack.clear();
      _redoStack.clear();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _blocks.isEmpty) return;
      final idx = focusIndex.clamp(0, _blocks.length - 1);
      final target = _blocks[idx];
      if (cursorOffset != null) {
        final safeOffset = cursorOffset.clamp(0, target.controller.text.length);
        target.controller.selection = TextSelection.collapsed(offset: safeOffset);
      }
    });
  }

  _EditorBlock _createBlock(DocxParagraph para) {
    final block = _EditorBlock(
      id: _nextBlockId++,
      type: para.type,
      align: para.align,
      runs: para.runs,
      defaultTextColor: _paperInk,
    );

    block.focusNode.addListener(() {
      if (block.focusNode.hasFocus) {
        final idx = _blocks.indexOf(block);
        if (idx != -1 && idx != _activeBlockIndex && mounted) {
          setState(() => _activeBlockIndex = idx);
        }
      }
    });

    block.controller.addListener(() {
      if (_handlingStructuralEdit) return;
      if (mounted) setState(() {});
    });

    return block;
  }

  DocxDocument _buildCurrentDocument() {
    final title = _titleCtrl.text.trim().isEmpty
        ? 'Untitled document'
        : _titleCtrl.text.trim();
    return DocxDocument(
      title: title,
      paragraphs: _blocks.map((b) => b.toParagraph()).toList(),
    );
  }

  _EditorSnapshot _captureSnapshot() {
    final active = _activeBlock;
    final offset = active != null && active.controller.selection.isValid
        ? active.controller.selection.baseOffset
        : 0;
    return _EditorSnapshot(
      paragraphs: _blocks.map((b) => b.toParagraph()).toList(),
      activeIndex: _activeBlockIndex,
      cursorOffset: offset,
    );
  }

  void _pushUndoSnapshot({bool clearRedo = true}) {
    final snap = _captureSnapshot();
    _undoStack.add(snap);
    if (_undoStack.length > _maxUndoHistory) {
      _undoStack.removeAt(0);
    }
    if (clearRedo) _redoStack.clear();
  }

  void _scheduleUndoSnapshot() {
    if (_undoDebounce?.isActive ?? false) return;
    _pushUndoSnapshot();
    _undoDebounce = Timer(const Duration(milliseconds: 650), () {});
  }

  void _undo() {
    if (_undoStack.isEmpty || _readOnlyMode) return;
    _undoDebounce?.cancel();
    _redoStack.add(_captureSnapshot());
    final snap = _undoStack.removeLast();
    _restoreSnapshot(snap);
  }

  void _redo() {
    if (_redoStack.isEmpty || _readOnlyMode) return;
    _undoDebounce?.cancel();
    _undoStack.add(_captureSnapshot());
    final snap = _redoStack.removeLast();
    _restoreSnapshot(snap);
  }

  void _restoreSnapshot(_EditorSnapshot snap) {
    _handlingStructuralEdit = true;
    try {
      setState(() {
        _applyDocument(
          DocxDocument(paragraphs: snap.paragraphs),
          markDirty: true,
          focusIndex: snap.activeIndex,
          cursorOffset: snap.cursorOffset,
        );
      });
    } finally {
      _handlingStructuralEdit = false;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _blocks.isEmpty) return;
      final idx = snap.activeIndex.clamp(0, _blocks.length - 1);
      final target = _blocks[idx];
      target.focusNode.requestFocus();
      final offset = snap.cursorOffset.clamp(0, target.controller.text.length);
      target.controller.selection = TextSelection.collapsed(offset: offset);
    });
  }

  void _markDirty() {
    if (!_dirty) {
      setState(() => _dirty = true);
    }
  }

  void _handleBlockTextChanged(int index, String value) {
    if (_handlingStructuralEdit || _readOnlyMode) return;
    final block = _blocks[index];

    if (!value.contains('\n')) {
      _scheduleUndoSnapshot();
      _markDirty();
      return;
    }

    // Intercept newline(s) to split into proper OOXML paragraphs (works on
    // both mobile soft keyboards and desktop hardware keyboards).
    _handlingStructuralEdit = true;
    try {
      _undoDebounce?.cancel();
      _pushUndoSnapshot();

      final caretOffset = block.controller.selection.isValid
          ? block.controller.selection.baseOffset.clamp(0, value.length)
          : value.length;
      final newlineIdx = value.indexOf('\n');

      // Empty list item + Enter converts it back to a normal paragraph.
      final trimmedWithoutNewline = value.replaceAll('\n', '');
      if (trimmedWithoutNewline.isEmpty &&
          (block.type == DocxBlockType.bulletList ||
              block.type == DocxBlockType.numberedList ||
              block.type == DocxBlockType.quote)) {
        block.type = DocxBlockType.paragraph;
        block.controller.replaceContent(
          const [],
          selection: const TextSelection.collapsed(offset: 0),
        );
        setState(() => _dirty = true);
        return;
      }

      // If multiple lines were pasted, split into multiple new blocks.
      if ('\n'.allMatches(value).length > 1) {
        final parts = value.split('\n');
        final segments = <List<DocxRun>>[];
        var remainingRuns = block.controller.runs;
        for (var i = 0; i < parts.length; i++) {
          final (seg, rest) = StyledParagraphController.splitRunsAt(
            remainingRuns,
            parts[i].length,
          );
          segments.add(seg);
          final (_, afterNl) = StyledParagraphController.splitRunsAt(
            rest,
            i < parts.length - 1 ? 1 : 0,
          );
          remainingRuns = afterNl;
        }
        block.controller.replaceContent(
          segments.first,
          selection: TextSelection.collapsed(
            offset: segments.first.map((r) => r.text).join().length,
          ),
        );
        final nextType = (block.type == DocxBlockType.bulletList ||
                block.type == DocxBlockType.numberedList)
            ? block.type
            : DocxBlockType.paragraph;
        for (var i = 1; i < segments.length; i++) {
          final newBlock = _createBlock(
            DocxParagraph(
              type: nextType,
              align: block.align,
              runs: segments[i],
            ),
          );
          _blocks.insert(index + i, newBlock);
        }
        final focusIdx = index + segments.length - 1;
        setState(() {
          _activeBlockIndex = focusIdx;
          _dirty = true;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || focusIdx >= _blocks.length) return;
          final target = _blocks[focusIdx];
          target.focusNode.requestFocus();
          target.controller.selection = TextSelection.collapsed(
            offset: target.controller.text.length,
          );
        });
        return;
      }

      // Single Enter split: preserve inline styles on both halves.
      final (beforeRuns, afterWithNl) = block.controller.splitAt(newlineIdx);
      final (_, afterRuns) = StyledParagraphController.splitRunsAt(
        afterWithNl,
        afterWithNl.isNotEmpty && afterWithNl.first.text.startsWith('\n') ? 1 : 0,
      );

      block.controller.replaceContent(
        beforeRuns,
        selection: TextSelection.collapsed(
          offset: caretOffset.clamp(0, beforeRuns.map((r) => r.text).join().length),
        ),
      );

      final nextType = (block.type == DocxBlockType.bulletList ||
              block.type == DocxBlockType.numberedList)
          ? block.type
          : DocxBlockType.paragraph;
      final newBlock = _createBlock(
        DocxParagraph(
          type: nextType,
          align: block.align,
          runs: afterRuns,
        ),
      );
      _blocks.insert(index + 1, newBlock);

      setState(() {
        _activeBlockIndex = index + 1;
        _dirty = true;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || index + 1 >= _blocks.length) return;
        final next = _blocks[index + 1];
        next.focusNode.requestFocus();
        next.controller.selection = const TextSelection.collapsed(offset: 0);
      });
    } finally {
      _handlingStructuralEdit = false;
    }
  }

  KeyEventResult _handleBlockKeyEvent(int index, KeyEvent event) {
    if (event is! KeyDownEvent || _readOnlyMode) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final block = _blocks[index];
    final sel = block.controller.selection;
    final isCtrlOrMeta = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;

    if (isCtrlOrMeta) {
      if (key == LogicalKeyboardKey.keyS) {
        _saveDocument();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyB) {
        _toggleInline(bold: true);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyI) {
        _toggleInline(italic: true);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyU) {
        _toggleInline(underline: true);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyZ) {
        if (HardwareKeyboard.instance.isShiftPressed) {
          _redo();
        } else {
          _undo();
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyY) {
        _redo();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (key == LogicalKeyboardKey.backspace &&
        sel.isValid &&
        sel.isCollapsed &&
        sel.baseOffset == 0) {
      if (block.type == DocxBlockType.bulletList ||
          block.type == DocxBlockType.numberedList ||
          block.type == DocxBlockType.quote) {
        _undoDebounce?.cancel();
        _pushUndoSnapshot();
        setState(() {
          block.type = DocxBlockType.paragraph;
          _dirty = true;
        });
        return KeyEventResult.handled;
      }
      if (index > 0) {
        _mergeWithPrevious(index);
        return KeyEventResult.handled;
      }
    }

    if (key == LogicalKeyboardKey.arrowUp &&
        index > 0 &&
        sel.isValid &&
        sel.isCollapsed &&
        sel.baseOffset == 0) {
      final prev = _blocks[index - 1];
      prev.focusNode.requestFocus();
      prev.controller.selection = TextSelection.collapsed(
        offset: prev.controller.text.length,
      );
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.arrowDown &&
        index < _blocks.length - 1 &&
        sel.isValid &&
        sel.isCollapsed &&
        sel.baseOffset == block.controller.text.length) {
      final next = _blocks[index + 1];
      next.focusNode.requestFocus();
      next.controller.selection = const TextSelection.collapsed(offset: 0);
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  void _mergeWithPrevious(int index) {
    _handlingStructuralEdit = true;
    try {
      _undoDebounce?.cancel();
      _pushUndoSnapshot();

      final prev = _blocks[index - 1];
      final current = _blocks[index];
      final mergeOffset = prev.controller.text.length;
      final combined = [...prev.controller.runs, ...current.controller.runs];
      prev.controller.replaceContent(
        combined,
        selection: TextSelection.collapsed(offset: mergeOffset),
      );
      _blocks.removeAt(index);
      _disposeBlocksDeferred([current]);

      setState(() {
        _activeBlockIndex = index - 1;
        _dirty = true;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || index - 1 >= _blocks.length) return;
        final target = _blocks[index - 1];
        target.focusNode.requestFocus();
        target.controller.selection = TextSelection.collapsed(offset: mergeOffset);
      });
    } finally {
      _handlingStructuralEdit = false;
    }
  }

  void _toggleInline({
    bool bold = false,
    bool italic = false,
    bool underline = false,
    bool strikethrough = false,
  }) {
    final active = _activeBlock;
    if (active == null || _readOnlyMode) return;
    _undoDebounce?.cancel();
    _pushUndoSnapshot();
    active.controller.toggleAttribute(
      bold: bold,
      italic: italic,
      underline: underline,
      strikethrough: strikethrough,
    );
    active.focusNode.requestFocus();
    _markDirty();
    setState(() {});
  }

  void _setTextColor(int? colorArgb) {
    final active = _activeBlock;
    if (active == null || _readOnlyMode) return;
    _undoDebounce?.cancel();
    _pushUndoSnapshot();
    active.controller.setColor(colorArgb);
    active.focusNode.requestFocus();
    _markDirty();
    setState(() {});
  }

  void _setBlockType(DocxBlockType type) {
    final active = _activeBlock;
    if (active == null || _readOnlyMode) return;
    _undoDebounce?.cancel();
    _pushUndoSnapshot();
    setState(() {
      active.type = active.type == type &&
              (type == DocxBlockType.bulletList ||
                  type == DocxBlockType.numberedList ||
                  type == DocxBlockType.quote)
          ? DocxBlockType.paragraph
          : type;
      _dirty = true;
    });
    active.focusNode.requestFocus();
  }

  void _setAlign(DocxAlign align) {
    final active = _activeBlock;
    if (active == null || _readOnlyMode) return;
    _undoDebounce?.cancel();
    _pushUndoSnapshot();
    setState(() {
      active.align = align;
      _dirty = true;
    });
    active.focusNode.requestFocus();
  }

  void _togglePaperTheme() {
    setState(() {
      _darkPaper = !_darkPaper;
      for (final b in _blocks) {
        b.controller.defaultTextColor = _paperInk;
      }
    });
  }

  Future<bool> _saveDocument({String? overrideFileName, bool saveAsCopy = false}) async {
    if (_saving || _loading) return false;
    final controller = context.read<DriveController>();
    final rawTitle = overrideFileName ?? _titleCtrl.text;
    final fileName = DocxCodec.ensureDocxExtension(rawTitle);

    setState(() => _saving = true);
    try {
      final doc = _buildCurrentDocument();
      final bytes = await DocxCodec.encodeAsync(doc);
      final saved = await controller.saveDocumentBytes(
        fileName: fileName,
        bytes: bytes,
        mimeType: DocxCodec.docxMimeType,
        existingItem: saveAsCopy ? null : _savedItem,
      );
      if (!mounted) return saved != null;
      if (saved != null) {
        setState(() {
          if (!saveAsCopy) {
            _savedItem = saved;
            _dirty = false;
            final displayTitle = DocxCodec.stripDocxExtension(saved.name);
            if (_titleCtrl.text.trim() != displayTitle) {
              _titleCtrl.text = displayTitle;
            }
          }
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              saveAsCopy
                  ? 'Saved copy as "${saved.name}"'
                  : 'Saved "${saved.name}"',
            ),
            duration: const Duration(seconds: 2),
          ),
        );
        return true;
      }
      return false;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Could not save document: ${OfficeFileUtils.friendlyError(e, formatLabel: 'Word (.docx)')}',
            ),
            backgroundColor: Colors.redAccent.shade700,
          ),
        );
      }
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _showSaveAsCopyDialog() async {
    final suggested = '${DocxCodec.stripDocxExtension(DocxCodec.ensureDocxExtension(_titleCtrl.text))} (copy)';
    final chosen = await showFerroTextInputDialog(
      context: context,
      title: 'Save a copy in Drive',
      labelText: 'Document name',
      initialValue: suggested,
      suffixText: '.docx',
      confirmLabel: 'Save copy',
    );
    if (chosen != null && chosen.trim().isNotEmpty) {
      await _saveDocument(overrideFileName: chosen, saveAsCopy: true);
    }
  }

  Future<void> _showRenameDialog() async {
    final chosen = await showFerroTextInputDialog(
      context: context,
      title: 'Rename document',
      labelText: 'Document name',
      initialValue: _titleCtrl.text,
      suffixText: '.docx',
      confirmLabel: 'Apply',
    );
    if (chosen != null && chosen.trim().isNotEmpty) {
      setState(() {
        _titleCtrl.text = DocxCodec.stripDocxExtension(chosen.trim());
        _dirty = true;
      });
    }
  }

  Future<void> _exportToDevice() async {
    try {
      final fileName = DocxCodec.ensureDocxExtension(_titleCtrl.text);
      String? targetDir;
      try {
        final dirUri = await FilePicker.pickDirectory(
          dialogTitle: 'Choose folder to export "$fileName"',
        );
        if (dirUri != null && dirUri.scheme == 'file') {
          targetDir = dirUri.toFilePath();
        }
      } catch (_) {
        targetDir = null;
      }

      targetDir ??= await OfficeFileUtils.resolveExportDirectory();

      final bytes = await DocxCodec.encodeAsync(_buildCurrentDocument());
      final savePath = await OfficeFileUtils.writeExportFile(
        targetDir,
        fileName,
        bytes,
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Exported to $savePath')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Export failed: $e'),
            backgroundColor: Colors.redAccent.shade700,
          ),
        );
      }
    }
  }

  void _showDocumentInfo() {
    final doc = _buildCurrentDocument();
    final words = doc.wordCount;
    final chars = doc.charCount;
    final readingMinutes = words == 0 ? 0 : (words / 200).ceil();

    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Document info'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _infoRow('File name', DocxCodec.ensureDocxExtension(_titleCtrl.text)),
            _infoRow('Words', '$words'),
            _infoRow('Characters', '$chars'),
            _infoRow('Paragraphs', '${doc.paragraphs.length}'),
            _infoRow('Est. reading', readingMinutes == 0 ? '< 1 min' : '$readingMinutes min'),
            if (_savedItem != null) ...[
              _infoRow('Stored size', FormatUtils.formatBytes(_savedItem!.size)),
              _infoRow('Encryption', _savedItem!.encrypted ? 'AES-256-GCM' : 'None'),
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

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 112,
            child: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
          Expanded(child: SelectableText(value)),
        ],
      ),
    );
  }

  Future<bool> _confirmLeaveIfDirty() async {
    if (!_dirty || _readOnlyMode || widget.readOnly) return true;
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Unsaved changes'),
        content: Text(
          'Save changes to "${DocxCodec.ensureDocxExtension(_titleCtrl.text)}" before closing?',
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
            onPressed: () => Navigator.pop(ctx, 'save'),
            child: const Text('Save & close'),
          ),
        ],
      ),
    );

    if (!mounted) return false;
    if (choice == 'discard') return true;
    if (choice == 'save') {
      return _saveDocument();
    }
    return false;
  }

  Future<void> _downloadOversizedItem() async {
    final item = widget.existingItem;
    if (item == null) return;
    final controller = context.read<DriveController>();
    final fallback = Platform.isAndroid || Platform.isIOS
        ? await getApplicationDocumentsDirectory()
        : (await getDownloadsDirectory() ??
            await getApplicationDocumentsDirectory());
    final savePath = p.join(fallback.path, item.name);
    await controller.downloadItem(item, savePath);
  }

  int _listNumberFor(int index) {
    var num = 1;
    for (var i = index - 1; i >= 0; i--) {
      if (_blocks[i].type == DocxBlockType.numberedList) {
        num++;
      } else {
        break;
      }
    }
    return num;
  }

  TextStyle _blockTextStyle(_EditorBlock block) {
    return switch (block.type) {
      DocxBlockType.heading1 => TextStyle(
          fontSize: 28,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.5,
          height: 1.25,
          color: _paperInk,
        ),
      DocxBlockType.heading2 => TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.3,
          height: 1.3,
          color: _paperInk,
        ),
      DocxBlockType.heading3 => TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w700,
          height: 1.35,
          color: _darkPaper ? const Color(0xFFD5DFEC) : const Color(0xFF334155),
        ),
      DocxBlockType.quote => TextStyle(
          fontSize: 15.5,
          fontStyle: FontStyle.italic,
          height: 1.55,
          color: _paperMuted,
        ),
      DocxBlockType.bulletList ||
      DocxBlockType.numberedList ||
      DocxBlockType.paragraph =>
        TextStyle(
          fontSize: 15.5,
          fontWeight: FontWeight.w400,
          height: 1.55,
          color: _paperInk,
        ),
    };
  }

  TextAlign _toTextAlign(DocxAlign align) => switch (align) {
        DocxAlign.left => TextAlign.left,
        DocxAlign.center => TextAlign.center,
        DocxAlign.right => TextAlign.right,
        DocxAlign.justify => TextAlign.justify,
      };

  String _blockLabel(DocxBlockType type) => switch (type) {
        DocxBlockType.heading1 => 'Heading 1',
        DocxBlockType.heading2 => 'Heading 2',
        DocxBlockType.heading3 => 'Heading 3',
        DocxBlockType.quote => 'Quote',
        DocxBlockType.bulletList => 'Bullet list',
        DocxBlockType.numberedList => 'Numbered list',
        DocxBlockType.paragraph => 'Normal',
      };

  @override
  void dispose() {
    _undoDebounce?.cancel();
    _loadControl.cancel();
    _titleCtrl.dispose();
    _scrollCtrl.dispose();
    _shortcutFocusNode.dispose();
    _findCtrl.dispose();
    _replaceCtrl.dispose();
    _clearBlocks();
    super.dispose();
  }

  void _recomputeFindMatches() {
    final query = _findCtrl.text;
    if (query.isEmpty) {
      setState(() {
        _findMatches = const [];
        _findMatchIndex = 0;
      });
      return;
    }
    final needle = _findCaseSensitive ? query : query.toLowerCase();
    final matches = <({int blockIndex, int start})>[];
    for (var bi = 0; bi < _blocks.length; bi++) {
      final text = _blocks[bi].controller.text;
      final hay = _findCaseSensitive ? text : text.toLowerCase();
      var from = 0;
      while (true) {
        final idx = hay.indexOf(needle, from);
        if (idx == -1) break;
        matches.add((blockIndex: bi, start: idx));
        from = idx + needle.length;
      }
    }
    setState(() {
      _findMatches = matches;
      _findMatchIndex =
          matches.isEmpty ? 0 : _findMatchIndex.clamp(0, matches.length - 1);
    });
    _selectCurrentFindMatch();
  }

  void _selectCurrentFindMatch() {
    if (_findMatches.isEmpty || _findCtrl.text.isEmpty) return;
    final match = _findMatches[_findMatchIndex];
    if (match.blockIndex < 0 || match.blockIndex >= _blocks.length) return;
    final block = _blocks[match.blockIndex];
    final end =
        (match.start + _findCtrl.text.length).clamp(0, block.controller.text.length);
    _activeBlockIndex = match.blockIndex;
    block.focusNode.requestFocus();
    block.controller.selection =
        TextSelection(baseOffset: match.start, extentOffset: end);
  }

  void _findStep(int delta) {
    if (_findMatches.isEmpty) return;
    setState(() {
      _findMatchIndex =
          (_findMatchIndex + delta + _findMatches.length) % _findMatches.length;
    });
    _selectCurrentFindMatch();
  }

  void _replaceCurrentMatch() {
    if (_findMatches.isEmpty || _findCtrl.text.isEmpty || _readOnlyMode) return;
    final match = _findMatches[_findMatchIndex];
    final block = _blocks[match.blockIndex];
    final end = match.start + _findCtrl.text.length;
    final repl = _replaceCtrl.text;
    final text = block.controller.text;
    block.controller.value = TextEditingValue(
      text: text.replaceRange(match.start, end, repl),
      selection: TextSelection.collapsed(offset: match.start + repl.length),
    );
    setState(() => _dirty = true);
    _recomputeFindMatches();
  }

  void _replaceAllMatches() {
    final query = _findCtrl.text;
    if (query.isEmpty || _readOnlyMode || _findMatches.isEmpty) return;
    final repl = _replaceCtrl.text;
    final re = RegExp(RegExp.escape(query), caseSensitive: _findCaseSensitive);
    for (final block in _blocks) {
      final text = block.controller.text;
      final next = text.replaceAll(re, repl);
      if (next != text) {
        block.controller.text = next;
      }
    }
    setState(() => _dirty = true);
    _recomputeFindMatches();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isWide = MediaQuery.of(context).size.width >= 760;
    final docStats = _blocks.isEmpty ? null : _buildCurrentDocument();
    final words = docStats?.wordCount ?? 0;
    final chars = docStats?.charCount ?? 0;

    return PopScope(
      canPop: !_dirty || _readOnlyMode || widget.readOnly,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final canLeave = await _confirmLeaveIfDirty();
        if (canLeave && context.mounted) {
          Navigator.of(context).pop();
        }
      },
      child: CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          if (!widget.readOnly && !_loading && _loadError == null)
            const SingleActivator(LogicalKeyboardKey.keyS, control: true): () {
              _saveDocument();
            },
          if (!widget.readOnly && !_loading && _loadError == null)
            const SingleActivator(LogicalKeyboardKey.keyS, meta: true): () {
              _saveDocument();
            },
          if (!_loading && _loadError == null)
            const SingleActivator(LogicalKeyboardKey.keyF, control: true): () {
              setState(() => _showFindBar = true);
              _recomputeFindMatches();
            },
          if (!_loading && _loadError == null)
            const SingleActivator(LogicalKeyboardKey.keyF, meta: true): () {
              setState(() => _showFindBar = true);
              _recomputeFindMatches();
            },
        },
        child: Scaffold(
        backgroundColor: _deskBg,
        appBar: AppBar(
          backgroundColor: theme.colorScheme.surface,
          surfaceTintColor: Colors.transparent,
          toolbarHeight: 66,
          leading: IconButton(
            tooltip: 'Back',
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: () async {
              final canLeave = await _confirmLeaveIfDirty();
              if (canLeave && context.mounted) {
                Navigator.of(context).pop();
              }
            },
          ),
          titleSpacing: 0,
          title: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: _wordBlue.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.article_rounded,
                  color: _wordBlue,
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
                            enabled: !widget.readOnly && !_saving,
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
                              hintText: 'Untitled document',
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
                              color: _wordBlue.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: const Text(
                              '.docx',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: _wordBlue,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 1),
                    Text(
                      _saving
                          ? 'Saving to Drive…'
                          : _readOnlyMode
                              ? 'Read-only · $words words'
                              : _dirty
                                  ? 'Unsaved changes · $words words'
                                  : (_savedItem != null
                                      ? 'Saved · $words words${_savedItem!.encrypted ? ' · Encrypted' : ''}'
                                      : 'New document · $words words'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 12,
                        color: _dirty && !_readOnlyMode
                            ? const Color(0xFFD97706)
                            : theme.colorScheme.onSurface.withValues(alpha: 0.6),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          actions: [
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
            if (!widget.readOnly && !_loading && _loadError == null)
              if (isWide)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: FilledButton.icon(
                    onPressed: _saving ? null : _saveDocument,
                    style: FilledButton.styleFrom(
                      backgroundColor:
                          _dirty ? _wordBlue : theme.colorScheme.primary,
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
                  onPressed: _saving ? null : _saveDocument,
                  icon: _saving
                      ? const SizedBox(
                          width: 19,
                          height: 19,
                          child: CircularProgressIndicator(strokeWidth: 2.2),
                        )
                      : Icon(
                          Icons.save_rounded,
                          color: _dirty ? _wordBlue : null,
                        ),
                ),
            PopupMenuButton<String>(
              tooltip: 'Document options',
              onSelected: (value) {
                switch (value) {
                  case 'save_copy':
                    _showSaveAsCopyDialog();
                  case 'export':
                    _exportToDevice();
                  case 'rename':
                    _showRenameDialog();
                  case 'paper':
                    _togglePaperTheme();
                  case 'info':
                    _showDocumentInfo();
                }
              },
              itemBuilder: (ctx) => [
                if (!widget.readOnly && _loadError == null)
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
                      title: Text('Export .docx to device'),
                    ),
                  ),
                if (!widget.readOnly && _loadError == null)
                  const PopupMenuItem(
                    value: 'rename',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.drive_file_rename_outline_rounded),
                      title: Text('Rename document'),
                    ),
                  ),
                PopupMenuItem(
                  value: 'paper',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      _darkPaper
                          ? Icons.light_mode_outlined
                          : Icons.dark_mode_outlined,
                    ),
                    title: Text(_darkPaper ? 'Light paper' : 'Dark paper'),
                  ),
                ),
                const PopupMenuItem(
                  value: 'info',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.info_outline_rounded),
                    title: Text('Document info'),
                  ),
                ),
              ],
            ),
            const SizedBox(width: 4),
          ],
          bottom: PreferredSize(
            preferredSize: Size.fromHeight(
              (!_loading && _loadError == null && !_readOnlyMode) ? 51 : 1,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Divider(height: 1, color: theme.colorScheme.outline),
                if (!_loading && _loadError == null && !_readOnlyMode)
                  _buildToolbar(theme),
              ],
            ),
          ),
        ),
        body: Column(
          children: [
            if (_showFindBar && !_loading && _loadError == null)
              FindReplaceBar(
                findController: _findCtrl,
                replaceController: _readOnlyMode ? null : _replaceCtrl,
                showReplace: !_readOnlyMode,
                matchCount: _findMatches.length,
                currentMatchIndex: _findMatchIndex,
                caseSensitive: _findCaseSensitive,
                onQueryChanged: (_) => _recomputeFindMatches(),
                onToggleCaseSensitive: () {
                  setState(() => _findCaseSensitive = !_findCaseSensitive);
                  _recomputeFindMatches();
                },
                onPrevious: () => _findStep(-1),
                onNext: () => _findStep(1),
                onReplace: _replaceCurrentMatch,
                onReplaceAll: _replaceAllMatches,
                onClose: () => setState(() => _showFindBar = false),
              ),
            Expanded(child: _buildBody(theme, isWide: isWide)),
          ],
        ),
        bottomNavigationBar: (!_loading && _loadError == null)
            ? _buildStatusBar(theme, words: words, chars: chars)
            : null,
        ),
      ),
    );
  }

  Widget _buildToolbar(ThemeData theme) {
    final active = _activeBlock;
    final style = active?.controller.activeStyle() ?? DocxRunStyle.normal;
    final blockType = active?.type ?? DocxBlockType.paragraph;
    final align = active?.align ?? DocxAlign.left;

    return Container(
      height: 50,
      color: theme.colorScheme.surface,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            _toolbarIcon(
              tooltip: 'Undo (Ctrl+Z)',
              icon: Icons.undo_rounded,
              enabled: _undoStack.isNotEmpty,
              onTap: _undo,
            ),
            _toolbarIcon(
              tooltip: 'Redo (Ctrl+Y)',
              icon: Icons.redo_rounded,
              enabled: _redoStack.isNotEmpty,
              onTap: _redo,
            ),
            _toolbarDivider(theme),
            PopupMenuButton<DocxBlockType>(
              tooltip: 'Paragraph style',
              onSelected: _setBlockType,
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: DocxBlockType.paragraph,
                  child: Text('Normal text'),
                ),
                PopupMenuItem(
                  value: DocxBlockType.heading1,
                  child: Text(
                    'Heading 1',
                    style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
                  ),
                ),
                PopupMenuItem(
                  value: DocxBlockType.heading2,
                  child: Text(
                    'Heading 2',
                    style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
                  ),
                ),
                PopupMenuItem(
                  value: DocxBlockType.heading3,
                  child: Text(
                    'Heading 3',
                    style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                  ),
                ),
                PopupMenuItem(
                  value: DocxBlockType.quote,
                  child: Text(
                    'Quote',
                    style: TextStyle(fontStyle: FontStyle.italic),
                  ),
                ),
              ],
              child: Container(
                height: 34,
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
                      _blockLabel(blockType),
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(width: 4),
                    const Icon(Icons.arrow_drop_down_rounded, size: 18),
                  ],
                ),
              ),
            ),
            _toolbarDivider(theme),
            _toolbarIcon(
              tooltip: 'Bold (Ctrl+B)',
              icon: Icons.format_bold_rounded,
              active: style.bold,
              onTap: () => _toggleInline(bold: true),
            ),
            _toolbarIcon(
              tooltip: 'Italic (Ctrl+I)',
              icon: Icons.format_italic_rounded,
              active: style.italic,
              onTap: () => _toggleInline(italic: true),
            ),
            _toolbarIcon(
              tooltip: 'Underline (Ctrl+U)',
              icon: Icons.format_underline_rounded,
              active: style.underline,
              onTap: () => _toggleInline(underline: true),
            ),
            _toolbarIcon(
              tooltip: 'Strikethrough',
              icon: Icons.format_strikethrough_rounded,
              active: style.strikethrough,
              onTap: () => _toggleInline(strikethrough: true),
            ),
            PopupMenuButton<int?>(
              tooltip: 'Text color',
              onSelected: (argb) => _setTextColor(argb == -1 ? null : argb),
              itemBuilder: (_) => [
                for (final c in _textColors)
                  PopupMenuItem<int?>(
                    value: c.argb ?? -1,
                    child: Row(
                      children: [
                        Container(
                          width: 18,
                          height: 18,
                          decoration: BoxDecoration(
                            color: c.argb == null ? _paperInk : c.swatch,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.black26),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Text(c.label),
                        if (style.colorArgb == c.argb) ...[
                          const Spacer(),
                          const Icon(Icons.check_rounded, size: 16),
                        ],
                      ],
                    ),
                  ),
              ],
              child: Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.format_color_text_rounded,
                      size: 19,
                      color: theme.colorScheme.onSurface,
                    ),
                    Container(
                      width: 16,
                      height: 3,
                      decoration: BoxDecoration(
                        color: style.colorArgb != null
                            ? Color(style.colorArgb!)
                            : _paperInk,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            _toolbarDivider(theme),
            _toolbarIcon(
              tooltip: 'Bullet list',
              icon: Icons.format_list_bulleted_rounded,
              active: blockType == DocxBlockType.bulletList,
              onTap: () => _setBlockType(DocxBlockType.bulletList),
            ),
            _toolbarIcon(
              tooltip: 'Numbered list',
              icon: Icons.format_list_numbered_rounded,
              active: blockType == DocxBlockType.numberedList,
              onTap: () => _setBlockType(DocxBlockType.numberedList),
            ),
            _toolbarIcon(
              tooltip: 'Quote block',
              icon: Icons.format_quote_rounded,
              active: blockType == DocxBlockType.quote,
              onTap: () => _setBlockType(DocxBlockType.quote),
            ),
            _toolbarDivider(theme),
            _toolbarIcon(
              tooltip: 'Align left',
              icon: Icons.format_align_left_rounded,
              active: align == DocxAlign.left,
              onTap: () => _setAlign(DocxAlign.left),
            ),
            _toolbarIcon(
              tooltip: 'Align center',
              icon: Icons.format_align_center_rounded,
              active: align == DocxAlign.center,
              onTap: () => _setAlign(DocxAlign.center),
            ),
            _toolbarIcon(
              tooltip: 'Align right',
              icon: Icons.format_align_right_rounded,
              active: align == DocxAlign.right,
              onTap: () => _setAlign(DocxAlign.right),
            ),
            _toolbarIcon(
              tooltip: 'Justify',
              icon: Icons.format_align_justify_rounded,
              active: align == DocxAlign.justify,
              onTap: () => _setAlign(DocxAlign.justify),
            ),
            _toolbarDivider(theme),
            _toolbarIcon(
              tooltip: _darkPaper ? 'White paper' : 'Dark paper',
              icon: _darkPaper
                  ? Icons.light_mode_outlined
                  : Icons.dark_mode_outlined,
              onTap: _togglePaperTheme,
            ),
          ],
        ),
      ),
    );
  }

  Widget _toolbarIcon({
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
          height: 34,
          margin: const EdgeInsets.symmetric(horizontal: 1),
          decoration: BoxDecoration(
            color: active
                ? _wordBlue.withValues(alpha: 0.16)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(
            icon,
            size: 19,
            color: !enabled
                ? theme.colorScheme.onSurface.withValues(alpha: 0.28)
                : (active
                    ? _wordBlue
                    : theme.colorScheme.onSurface.withValues(alpha: 0.85)),
          ),
        ),
      ),
    );
  }

  Widget _toolbarDivider(ThemeData theme) => Container(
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
                const CircularProgressIndicator(color: _wordBlue),
                const SizedBox(height: 18),
                Text(
                  _loadStage,
                  style: theme.textTheme.titleSmall,
                ),
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 6,
                    color: _wordBlue,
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
                      ? Icons.article_outlined
                      : Icons.error_outline_rounded,
                  size: 56,
                  color: _tooLarge ? Colors.amber : Colors.redAccent,
                ),
                const SizedBox(height: 14),
                Text(
                  _tooLarge
                      ? 'Document too large to edit'
                      : 'Could not open Word document',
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
                if (_tooLarge)
                  FilledButton.icon(
                    onPressed: _downloadOversizedItem,
                    icon: const Icon(Icons.download_rounded),
                    label: const Text('Save to device'),
                  )
                else if (widget.existingItem != null)
                  FilledButton.icon(
                    onPressed: () => _loadExistingDocument(widget.existingItem!),
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('Retry'),
                  ),
              ],
            ),
          ),
        ),
      );
    }

    final pagePadding = isWide
        ? const EdgeInsets.symmetric(horizontal: 64, vertical: 56)
        : const EdgeInsets.symmetric(horizontal: 24, vertical: 28);

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () {
        if (!_readOnlyMode && _blocks.isNotEmpty) {
          final last = _blocks.last;
          last.focusNode.requestFocus();
          last.controller.selection = TextSelection.collapsed(
            offset: last.controller.text.length,
          );
        }
      },
      child: SingleChildScrollView(
        controller: _scrollCtrl,
        padding: EdgeInsets.symmetric(
          horizontal: isWide ? 28 : 10,
          vertical: isWide ? 28 : 12,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 816, minHeight: 920),
            child: Container(
              width: double.infinity,
              constraints: BoxConstraints(
                minHeight: isWide ? 960 : MediaQuery.of(context).size.height * 0.72,
              ),
              padding: pagePadding,
              decoration: BoxDecoration(
                color: _paperBg,
                borderRadius: BorderRadius.circular(isWide ? 6 : 10),
                border: Border.all(
                  color: _darkPaper
                      ? const Color(0xFF252F3F)
                      : const Color(0xFFD7DEE8),
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: _darkPaper ? 0.45 : 0.08),
                    blurRadius: 24,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < _blocks.length; i++)
                    _buildParagraphBlock(i),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildParagraphBlock(int index) {
    final block = _blocks[index];
    final textStyle = _blockTextStyle(block);
    final align = _toTextAlign(block.align);

    final topPadding = switch (block.type) {
      DocxBlockType.heading1 => index == 0 ? 0.0 : 18.0,
      DocxBlockType.heading2 => index == 0 ? 0.0 : 14.0,
      DocxBlockType.heading3 => index == 0 ? 0.0 : 11.0,
      DocxBlockType.quote => 6.0,
      DocxBlockType.bulletList || DocxBlockType.numberedList => 2.0,
      DocxBlockType.paragraph => 3.0,
    };

    final bottomPadding = switch (block.type) {
      DocxBlockType.heading1 => 8.0,
      DocxBlockType.heading2 => 6.0,
      DocxBlockType.heading3 => 5.0,
      DocxBlockType.quote => 6.0,
      DocxBlockType.bulletList || DocxBlockType.numberedList => 2.0,
      DocxBlockType.paragraph => 5.0,
    };

    final editorField = Focus(
      key: ValueKey('block_${block.id}'),
      onKeyEvent: (_, event) => _handleBlockKeyEvent(index, event),
      child: TextField(
        controller: block.controller,
        focusNode: block.focusNode,
        readOnly: _readOnlyMode,
        maxLines: null,
        keyboardType: TextInputType.multiline,
        textAlign: align,
        style: textStyle,
        cursorColor: _wordBlue,
        onChanged: (value) => _handleBlockTextChanged(index, value),
        decoration: InputDecoration(
          isDense: true,
          filled: false,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          contentPadding: EdgeInsets.zero,
          hintText: index == 0 && _blocks.length == 1 && !_readOnlyMode
              ? 'Start writing your document…'
              : null,
          hintStyle: textStyle.copyWith(
            color: _paperMuted.withValues(alpha: 0.5),
          ),
        ),
      ),
    );

    Widget content = editorField;

    if (block.type == DocxBlockType.bulletList) {
      content = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 10, right: 10, top: 1),
            child: Text(
              '•',
              style: textStyle.copyWith(
                fontWeight: FontWeight.w800,
                color: _wordBlue,
              ),
            ),
          ),
          Expanded(child: editorField),
        ],
      );
    } else if (block.type == DocxBlockType.numberedList) {
      content = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 30,
            child: Padding(
              padding: const EdgeInsets.only(right: 6, top: 1),
              child: Text(
                '${_listNumberFor(index)}.',
                textAlign: TextAlign.right,
                style: textStyle.copyWith(
                  fontWeight: FontWeight.w600,
                  color: _wordBlue,
                ),
              ),
            ),
          ),
          Expanded(child: editorField),
        ],
      );
    } else if (block.type == DocxBlockType.quote) {
      content = Container(
        decoration: BoxDecoration(
          color: _darkPaper
              ? _wordBlue.withValues(alpha: 0.1)
              : const Color(0xFFF1F5F9),
          border: const Border(
            left: BorderSide(color: _wordBlue, width: 3.5),
          ),
          borderRadius: const BorderRadius.horizontal(right: Radius.circular(6)),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: editorField,
      );
    }

    return Padding(
      padding: EdgeInsets.only(top: topPadding, bottom: bottomPadding),
      child: content,
    );
  }

  Widget _buildStatusBar(
    ThemeData theme, {
    required int words,
    required int chars,
  }) {
    final readingMinutes = words == 0 ? 0 : (words / 200).ceil();
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border(top: BorderSide(color: theme.colorScheme.outline)),
      ),
      child: Row(
        children: [
          Text(
            '$words words · $chars chars · ${_blocks.length} ${_blocks.length == 1 ? 'paragraph' : 'paragraphs'}'
            '${readingMinutes > 0 ? ' · ~$readingMinutes min read' : ''}',
            style: theme.textTheme.labelSmall?.copyWith(
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
          const Spacer(),
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _dirty && !_readOnlyMode
                  ? const Color(0xFFD97706)
                  : const Color(0xFF16A34A),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            _readOnlyMode
                ? 'Read-only'
                : (_dirty ? 'Unsaved' : (_savedItem != null ? 'Saved' : 'Ready')),
            style: theme.textTheme.labelSmall?.copyWith(fontSize: 12),
          ),
        ],
      ),
    );
  }
}
