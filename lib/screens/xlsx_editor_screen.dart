import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/drive_item.dart';
import '../models/transfer_task.dart';
import '../services/format_utils.dart';
import '../services/office_file_utils.dart';
import '../services/xlsx_codec.dart';
import '../state/drive_controller.dart';
import '../widgets/find_replace_bar.dart';
import '../widgets/text_input_dialog.dart';

sealed class _UndoEntry {
  const _UndoEntry();
}

/// Lightweight O(1) undo record for single-cell edits (no full workbook clone).
class _CellEditUndo extends _UndoEntry {
  const _CellEditUndo({
    required this.sheetIndex,
    required this.row,
    required this.col,
    required this.oldValue,
    required this.newValue,
  });

  final int sheetIndex;
  final int row;
  final int col;
  final String oldValue;
  final String newValue;
}

/// Snapshot undo record used only for structural changes (add/delete row/col/sheet).
class _StructuralUndo extends _UndoEntry {
  const _StructuralUndo(this.snapshot, this.sheetIndex);

  final ExcelWorkbook snapshot;
  final int sheetIndex;
}

class XlsxEditorScreen extends StatefulWidget {
  const XlsxEditorScreen({
    super.key,
    this.existingItem,
    this.initialTitle = 'Untitled spreadsheet',
    this.readOnly = false,
  });

  final DriveItem? existingItem;
  final String initialTitle;
  final bool readOnly;

  @override
  State<XlsxEditorScreen> createState() => _XlsxEditorScreenState();
}

class _XlsxEditorScreenState extends State<XlsxEditorScreen> {
  static const Color _excelGreen = Color(0xFF1D6F42);
  static const int _maxUndoHistory = 100;
  static const double _rowNumWidth = 52;
  static const double _colWidth = 132;
  static const double _rowHeight = 36;

  final TextEditingController _titleCtrl = TextEditingController();
  final TextEditingController _formulaCtrl = TextEditingController();
  final TextEditingController _inlineCtrl = TextEditingController();
  final FocusNode _formulaFocus = FocusNode();
  final FocusNode _inlineFocus = FocusNode();
  final FocusNode _gridFocus = FocusNode();
  final ScrollController _hScroll = ScrollController();
  final ScrollController _vScroll = ScrollController();
  final TransferControl _loadControl = TransferControl();

  /// Notifier that bumps only when cell values/selection change, keeping
  /// AppBar/Toolbar rebuilds minimal during fast typing.
  final ValueNotifier<int> _cellEditTick = ValueNotifier<int>(0);

  late ExcelWorkbook _workbook;
  final List<_UndoEntry> _undoStack = [];
  final List<_UndoEntry> _redoStack = [];

  DriveItem? _savedItem;
  late String _extension;
  late bool _readOnlyMode;
  bool _truncatedReadOnly = false;
  bool _loading = false;
  bool _saving = false;
  bool _dirty = false;
  bool _boldHeaderRow = true;
  String? _loadError;
  bool _tooLarge = false;
  String _loadStage = 'Opening spreadsheet…';
  int _receivedBytes = 0;
  int _totalBytes = 0;

  int _sheetIndex = 0;
  int _selRow = 0;
  int _selCol = 0;

  bool _editingInline = false;
  bool _syncingControllers = false;
  String? _pendingEditOriginalValue;

  bool get _isDelimited => _extension == '.csv' || _extension == '.tsv';
  bool get _canEdit => !_readOnlyMode && !widget.readOnly && !_truncatedReadOnly;

  ExcelSheetData get _sheet {
    if (_workbook.sheets.isEmpty) {
      _workbook.sheets.add(ExcelWorkbook.empty().sheets.first);
    }
    return _workbook.sheets[_sheetIndex.clamp(0, _workbook.sheets.length - 1)];
  }

  String get _selectedCellRef => '${XlsxCodec.columnName(_selCol)}${_selRow + 1}';

  final TextEditingController _findCtrl = TextEditingController();
  final TextEditingController _replaceCtrl = TextEditingController();
  bool _showFindBar = false;
  bool _findCaseSensitive = false;
  List<({int row, int col})> _findMatches = const [];
  int _findMatchIndex = 0;

  @override
  void initState() {
    super.initState();
    _savedItem = widget.existingItem;
    _readOnlyMode = widget.readOnly;
    _extension = widget.existingItem != null
        ? XlsxCodec.extensionForFileName(widget.existingItem!.name)
        : '.xlsx';
    final initialName = widget.existingItem != null
        ? XlsxCodec.stripSpreadsheetExtension(widget.existingItem!.name)
        : widget.initialTitle;
    _titleCtrl.text = initialName;
    _titleCtrl.addListener(_onTitleChanged);
    _formulaCtrl.addListener(_onFormulaTextChanged);
    _inlineCtrl.addListener(_onInlineTextChanged);
    _formulaFocus.addListener(_onFormulaFocusChanged);

    _workbook = ExcelWorkbook.empty(title: initialName);
    if (widget.existingItem != null) {
      _loadExisting(widget.existingItem!);
    } else {
      _syncControllersFromCell();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _canEdit) _gridFocus.requestFocus();
      });
    }
  }

  void _onTitleChanged() {
    if (!_canEdit) return;
    final baseName = _savedItem != null
        ? XlsxCodec.stripSpreadsheetExtension(_savedItem!.name)
        : widget.initialTitle;
    if (_titleCtrl.text.trim() != baseName.trim() && !_dirty) {
      setState(() => _dirty = true);
    }
  }

  void _onFormulaFocusChanged() {
    if (_formulaFocus.hasFocus) {
      if (_canEdit && _pendingEditOriginalValue == null) {
        _pendingEditOriginalValue = _sheet.cellAt(_selRow, _selCol);
      }
      if (_editingInline) {
        setState(() => _editingInline = false);
      }
    } else {
      _commitPendingCellEdit();
    }
  }

  void _onFormulaTextChanged() {
    if (_syncingControllers || !_canEdit || _loading || _loadError != null) {
      return;
    }
    _applyLiveCellValue(_formulaCtrl.text, fromFormulaBar: true);
  }

  void _onInlineTextChanged() {
    if (_syncingControllers || !_canEdit || _loading || _loadError != null) {
      return;
    }
    _applyLiveCellValue(_inlineCtrl.text, fromFormulaBar: false);
  }

  /// Writes [nextVal] directly to the selected cell in O(1) without cloning the
  /// workbook or forcing a full-screen rebuild on every keystroke.
  void _applyLiveCellValue(String nextVal, {required bool fromFormulaBar}) {
    _pendingEditOriginalValue ??= _sheet.cellAt(_selRow, _selCol);
    if (_sheet.cellAt(_selRow, _selCol) == nextVal) return;

    _sheet.setCell(_selRow, _selCol, nextVal);
    _syncingControllers = true;
    try {
      if (fromFormulaBar) {
        if (_inlineCtrl.text != nextVal) {
          _inlineCtrl.text = nextVal;
          _inlineCtrl.selection = TextSelection.collapsed(offset: nextVal.length);
        }
      } else {
        if (_formulaCtrl.text != nextVal) {
          _formulaCtrl.text = nextVal;
          _formulaCtrl.selection = TextSelection.collapsed(offset: nextVal.length);
        }
      }
    } finally {
      _syncingControllers = false;
    }

    if (!_dirty) {
      setState(() => _dirty = true);
    } else {
      // Only notify listeners inside the grid / formula status, not the whole Scaffold.
      _cellEditTick.value++;
    }
  }

  void _commitPendingCellEdit() {
    final oldVal = _pendingEditOriginalValue;
    _pendingEditOriginalValue = null;
    if (oldVal == null) return;
    final newVal = _sheet.cellAt(_selRow, _selCol);
    if (oldVal == newVal) return;
    _pushUndo(
      _CellEditUndo(
        sheetIndex: _sheetIndex,
        row: _selRow,
        col: _selCol,
        oldValue: oldVal,
        newValue: newVal,
      ),
    );
    _cellEditTick.value++;
  }

  void _cancelInlineEdit() {
    final oldVal = _pendingEditOriginalValue;
    _pendingEditOriginalValue = null;
    if (oldVal != null && _sheet.cellAt(_selRow, _selCol) != oldVal) {
      _sheet.setCell(_selRow, _selCol, oldVal);
    }
    _editingInline = false;
    _syncControllersFromCell();
    setState(() {});
    _gridFocus.requestFocus();
  }

  void _syncControllersFromCell() {
    _syncingControllers = true;
    try {
      final raw = _sheet.cellAt(_selRow, _selCol);
      if (_formulaCtrl.text != raw) {
        _formulaCtrl.text = raw;
        _formulaCtrl.selection = TextSelection.collapsed(offset: raw.length);
      }
      if (_inlineCtrl.text != raw) {
        _inlineCtrl.text = raw;
        _inlineCtrl.selection = TextSelection.collapsed(offset: raw.length);
      }
    } finally {
      _syncingControllers = false;
    }
  }

  Future<void> _loadExisting(DriveItem item) async {
    final controller = context.read<DriveController>();
    setState(() {
      _loading = true;
      _loadError = null;
      _tooLarge = false;
      _loadStage = 'Checking spreadsheet…';
      _receivedBytes = 0;
      _totalBytes = item.size;
    });

    try {
      XlsxCodec.checkSizeLimit(item.name, item.size);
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
      setState(() => _loadStage = 'Parsing workbook…');
      final parsed = await XlsxCodec.parseFile(file);
      if (!mounted) return;
      setState(() {
        _workbook = parsed;
        _sheetIndex = 0;
        _selRow = 0;
        _selCol = 0;
        _editingInline = false;
        _dirty = false;
        _truncatedReadOnly = parsed.anyTruncated;
        if (_truncatedReadOnly) _readOnlyMode = true;
        _undoStack.clear();
        _redoStack.clear();
        _loading = false;
      });
      _syncControllersFromCell();
      if (_canEdit) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _gridFocus.requestFocus();
        });
      }
    } on TransferCancelledException {
      // User closed screen while loading.
    } on ExcelTooLargeException catch (e) {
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
          formatLabel: 'spreadsheet',
        );
        _loading = false;
      });
    }
  }

  void _pushUndo(_UndoEntry entry) {
    _undoStack.add(entry);
    if (_undoStack.length > _maxUndoHistory) _undoStack.removeAt(0);
    _redoStack.clear();
  }

  void _pushStructuralUndo() {
    _commitPendingCellEdit();
    _pushUndo(_StructuralUndo(_workbook.deepCopy(), _sheetIndex));
  }

  void _undo() {
    if (!_canEdit) return;
    _commitPendingCellEdit();
    if (_undoStack.isEmpty) return;
    final entry = _undoStack.removeLast();
    if (entry is _CellEditUndo) {
      _redoStack.add(entry);
      if (entry.sheetIndex < _workbook.sheets.length) {
        _sheetIndex = entry.sheetIndex;
        _sheet.setCell(entry.row, entry.col, entry.oldValue);
        _selRow = entry.row;
        _selCol = entry.col;
      }
    } else if (entry is _StructuralUndo) {
      _redoStack.add(_StructuralUndo(_workbook.deepCopy(), _sheetIndex));
      _workbook = entry.snapshot;
      _sheetIndex = entry.sheetIndex.clamp(0, _workbook.sheets.length - 1);
      _selRow = _selRow.clamp(0, (_sheet.rows.length - 1).clamp(0, 99999));
      _selCol = _selCol.clamp(0, (_sheet.colCount - 1).clamp(0, 99999));
    }
    _editingInline = false;
    _syncControllersFromCell();
    setState(() => _dirty = true);
    _cellEditTick.value++;
  }

  void _redo() {
    if (!_canEdit) return;
    _commitPendingCellEdit();
    if (_redoStack.isEmpty) return;
    final entry = _redoStack.removeLast();
    if (entry is _CellEditUndo) {
      _undoStack.add(entry);
      if (entry.sheetIndex < _workbook.sheets.length) {
        _sheetIndex = entry.sheetIndex;
        _sheet.setCell(entry.row, entry.col, entry.newValue);
        _selRow = entry.row;
        _selCol = entry.col;
      }
    } else if (entry is _StructuralUndo) {
      _undoStack.add(_StructuralUndo(_workbook.deepCopy(), _sheetIndex));
      _workbook = entry.snapshot;
      _sheetIndex = entry.sheetIndex.clamp(0, _workbook.sheets.length - 1);
      _selRow = _selRow.clamp(0, (_sheet.rows.length - 1).clamp(0, 99999));
      _selCol = _selCol.clamp(0, (_sheet.colCount - 1).clamp(0, 99999));
    }
    _editingInline = false;
    _syncControllersFromCell();
    setState(() => _dirty = true);
    _cellEditTick.value++;
  }

  void _selectCell(int row, int col, {bool startInlineEdit = false}) {
    _commitPendingCellEdit();
    final maxR = (_sheet.rows.length - 1).clamp(0, XlsxCodec.maxEditRows - 1);
    final maxC = (_sheet.colCount - 1).clamp(0, XlsxCodec.maxEditCols - 1);
    final nextR = row.clamp(0, maxR);
    final nextC = col.clamp(0, maxC);

    setState(() {
      _selRow = nextR;
      _selCol = nextC;
      _editingInline = startInlineEdit && _canEdit;
      if (_editingInline) {
        _pendingEditOriginalValue = _sheet.cellAt(nextR, nextC);
      }
    });
    _syncControllersFromCell();
    _cellEditTick.value++;

    if (_editingInline) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_editingInline) return;
        _inlineFocus.requestFocus();
        _inlineCtrl.selection =
            TextSelection.collapsed(offset: _inlineCtrl.text.length);
      });
    } else {
      _gridFocus.requestFocus();
    }
  }

  /// Starts editing the currently selected cell immediately when the user types
  /// a character directly on the grid (Excel / Google Sheets behavior).
  void _beginTypingInSelectedCell(String initialText) {
    if (!_canEdit) return;
    _pendingEditOriginalValue = _sheet.cellAt(_selRow, _selCol);
    _sheet.setCell(_selRow, _selCol, initialText);

    _syncingControllers = true;
    try {
      _inlineCtrl.text = initialText;
      _inlineCtrl.selection =
          TextSelection.collapsed(offset: initialText.length);
      _formulaCtrl.text = initialText;
      _formulaCtrl.selection =
          TextSelection.collapsed(offset: initialText.length);
    } finally {
      _syncingControllers = false;
    }

    setState(() {
      _editingInline = true;
      _dirty = true;
    });
    _cellEditTick.value++;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_editingInline) return;
      _inlineFocus.requestFocus();
      _inlineCtrl.selection =
          TextSelection.collapsed(offset: _inlineCtrl.text.length);
    });
  }

  void _insertFormulaTemplate(String fnName) {
    if (!_canEdit) return;
    _commitPendingCellEdit();
    final sampleRange = _selRow > 0
        ? '${XlsxCodec.columnName(_selCol)}1:${XlsxCodec.columnName(_selCol)}$_selRow'
        : 'A1:A5';
    final formula = '=$fnName($sampleRange)';
    _pendingEditOriginalValue = _sheet.cellAt(_selRow, _selCol);
    _sheet.setCell(_selRow, _selCol, formula);
    _syncControllersFromCell();
    setState(() {
      _editingInline = false;
      _dirty = true;
    });
    _cellEditTick.value++;
    _formulaFocus.requestFocus();
    _formulaCtrl.selection = TextSelection(
      baseOffset: fnName.length + 2,
      extentOffset: formula.length - 1,
    );
  }

  void _addRow() {
    if (!_canEdit) return;
    if (_sheet.rows.length >= XlsxCodec.maxEditRows) {
      _showNotice('Maximum ${XlsxCodec.maxEditRows} rows reached in the in-app editor.');
      return;
    }
    _pushStructuralUndo();
    setState(() {
      _sheet.addRow(at: _selRow + 1);
      _selRow = (_selRow + 1).clamp(0, _sheet.rows.length - 1);
      _editingInline = false;
      _dirty = true;
    });
    _syncControllersFromCell();
    _cellEditTick.value++;
  }

  void _deleteRow() {
    if (!_canEdit) return;
    if (_sheet.rows.length <= 1) {
      _showNotice('A sheet must have at least one row.');
      return;
    }
    _pushStructuralUndo();
    setState(() {
      _sheet.deleteRow(_selRow);
      _selRow = _selRow.clamp(0, _sheet.rows.length - 1);
      _editingInline = false;
      _dirty = true;
    });
    _syncControllersFromCell();
    _cellEditTick.value++;
  }

  void _addColumn() {
    if (!_canEdit) return;
    if (_sheet.colCount >= XlsxCodec.maxEditCols) {
      _showNotice('Maximum ${XlsxCodec.maxEditCols} columns reached in the in-app editor.');
      return;
    }
    _pushStructuralUndo();
    setState(() {
      _sheet.addColumn(at: _selCol + 1);
      _selCol = (_selCol + 1).clamp(0, _sheet.colCount - 1);
      _editingInline = false;
      _dirty = true;
    });
    _syncControllersFromCell();
    _cellEditTick.value++;
  }

  void _deleteColumn() {
    if (!_canEdit) return;
    if (_sheet.colCount <= 1) {
      _showNotice('A sheet must have at least one column.');
      return;
    }
    _pushStructuralUndo();
    setState(() {
      _sheet.deleteColumn(_selCol);
      _selCol = _selCol.clamp(0, _sheet.colCount - 1);
      _editingInline = false;
      _dirty = true;
    });
    _syncControllersFromCell();
    _cellEditTick.value++;
  }

  void _clearSelectedCell() {
    if (!_canEdit) return;
    final oldVal = _sheet.cellAt(_selRow, _selCol);
    if (oldVal.isEmpty) return;
    _pushUndo(
      _CellEditUndo(
        sheetIndex: _sheetIndex,
        row: _selRow,
        col: _selCol,
        oldValue: oldVal,
        newValue: '',
      ),
    );
    _sheet.setCell(_selRow, _selCol, '');
    _syncControllersFromCell();
    setState(() {
      _editingInline = false;
      _dirty = true;
    });
    _cellEditTick.value++;
  }

  void _addSheet() {
    if (!_canEdit || _isDelimited) return;
    final taken = _workbook.sheets.map((s) => s.name.toLowerCase()).toSet();
    final name = XlsxCodec.sanitizeSheetName(
      'Sheet${_workbook.sheets.length + 1}',
      taken: taken,
    );
    _pushStructuralUndo();
    final sheet = ExcelSheetData(
      name: name,
      rows: List.generate(
        XlsxCodec.defaultRows,
        (_) => List<String>.filled(XlsxCodec.defaultCols, '', growable: true),
      ),
    );
    setState(() {
      _workbook.sheets.add(sheet);
      _sheetIndex = _workbook.sheets.length - 1;
      _selRow = 0;
      _selCol = 0;
      _editingInline = false;
      _dirty = true;
    });
    _syncControllersFromCell();
    _cellEditTick.value++;
  }

  Future<void> _renameSheet(int index) async {
    if (!_canEdit || _isDelimited) return;
    final sheet = _workbook.sheets[index];
    final chosen = await showFerroTextInputDialog(
      context: context,
      title: 'Rename sheet',
      labelText: 'Sheet name',
      initialValue: sheet.name,
      maxLength: 31,
      confirmLabel: 'Rename',
    );
    if (chosen == null || chosen.trim().isEmpty) return;

    final taken = <String>{
      for (var i = 0; i < _workbook.sheets.length; i++)
        if (i != index) _workbook.sheets[i].name.toLowerCase(),
    };
    final safe = XlsxCodec.sanitizeSheetName(chosen, taken: taken);
    _pushStructuralUndo();
    setState(() {
      sheet.name = safe;
      _dirty = true;
    });
  }

  void _deleteSheet(int index) {
    if (!_canEdit || _isDelimited) return;
    if (_workbook.sheets.length <= 1) {
      _showNotice('A workbook must contain at least one sheet.');
      return;
    }
    _pushStructuralUndo();
    setState(() {
      _workbook.sheets.removeAt(index);
      _sheetIndex = _sheetIndex.clamp(0, _workbook.sheets.length - 1);
      _selRow = 0;
      _selCol = 0;
      _editingInline = false;
      _dirty = true;
    });
    _syncControllersFromCell();
    _cellEditTick.value++;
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

  Future<bool> _saveWorkbook({
    String? overrideFileName,
    bool saveAsCopy = false,
  }) async {
    if (_saving || _loading || _truncatedReadOnly) return false;
    _commitPendingCellEdit();
    final controller = context.read<DriveController>();
    final fileName = XlsxCodec.ensureSpreadsheetExtension(
      overrideFileName ?? _titleCtrl.text,
      extension: _extension,
    );
    final mimeType = XlsxCodec.mimeTypeForFileName(fileName);

    setState(() => _saving = true);
    try {
      final bytes = await XlsxCodec.encodeAsync(
        _workbook,
        fileName: fileName,
      );
      final saved = await controller.saveDocumentBytes(
        fileName: fileName,
        bytes: bytes,
        mimeType: mimeType,
        existingItem: saveAsCopy ? null : _savedItem,
      );
      if (!mounted) return saved != null;
      if (saved != null) {
        setState(() {
          if (!saveAsCopy) {
            _savedItem = saved;
            _dirty = false;
            final display = XlsxCodec.stripSpreadsheetExtension(saved.name);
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
        'Could not save spreadsheet: ${OfficeFileUtils.friendlyError(e, formatLabel: 'spreadsheet')}',
        isError: true,
      );
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _showSaveAsCopyDialog() async {
    final current = XlsxCodec.stripSpreadsheetExtension(
      XlsxCodec.ensureSpreadsheetExtension(_titleCtrl.text, extension: _extension),
    );
    final chosen = await showFerroTextInputDialog(
      context: context,
      title: 'Save a copy in Drive',
      labelText: 'File name',
      initialValue: '$current (copy)',
      suffixText: _extension,
      confirmLabel: 'Save copy',
    );
    if (chosen != null && chosen.trim().isNotEmpty) {
      await _saveWorkbook(overrideFileName: chosen, saveAsCopy: true);
    }
  }

  Future<void> _showRenameDialog() async {
    final chosen = await showFerroTextInputDialog(
      context: context,
      title: 'Rename spreadsheet',
      labelText: 'File name',
      initialValue: _titleCtrl.text,
      suffixText: _extension,
      confirmLabel: 'Apply',
    );
    if (chosen != null && chosen.trim().isNotEmpty) {
      setState(() {
        _titleCtrl.text = XlsxCodec.stripSpreadsheetExtension(chosen.trim());
        _dirty = true;
      });
    }
  }

  Future<void> _exportToDevice() async {
    try {
      _commitPendingCellEdit();
      final fileName = XlsxCodec.ensureSpreadsheetExtension(
        _titleCtrl.text,
        extension: _extension,
      );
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

      if (_truncatedReadOnly && widget.existingItem != null) {
        if (!mounted) return;
        final controller = context.read<DriveController>();
        final savePath = '$targetDir/${widget.existingItem!.name}';
        await controller.downloadItem(widget.existingItem!, savePath);
        return;
      }

      final bytes = await XlsxCodec.encodeAsync(_workbook, fileName: fileName);
      final savedPath = await OfficeFileUtils.writeExportFile(
        targetDir,
        fileName,
        bytes,
      );
      _showNotice('Exported to $savedPath');
    } catch (e) {
      _showNotice(
        'Export failed: ${OfficeFileUtils.friendlyError(e, formatLabel: 'spreadsheet')}',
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
        'Download failed: ${OfficeFileUtils.friendlyError(e, formatLabel: 'spreadsheet')}',
        isError: true,
      );
    }
  }

  void _showInfoDialog() {
    final s = _sheet;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Spreadsheet info'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _infoRow(
              'File name',
              XlsxCodec.ensureSpreadsheetExtension(
                _titleCtrl.text,
                extension: _extension,
              ),
            ),
            _infoRow('Sheets', '${_workbook.sheets.length}'),
            _infoRow('Active sheet', s.name),
            _infoRow('Rows × Cols', '${s.rows.length} × ${s.colCount}'),
            if (_truncatedReadOnly)
              _infoRow('Mode', 'Read-only (file exceeds in-app edit cap)'),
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
          'Save changes to "${XlsxCodec.ensureSpreadsheetExtension(_titleCtrl.text, extension: _extension)}" before closing?',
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
            style: FilledButton.styleFrom(backgroundColor: _excelGreen),
            onPressed: () => Navigator.pop(ctx, 'save'),
            child: const Text('Save & close'),
          ),
        ],
      ),
    );
    if (choice == 'discard') return true;
    if (choice == 'save') return _saveWorkbook();
    return false;
  }

  KeyEventResult _handleGridKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final hw = HardwareKeyboard.instance;
    final hasModifier = hw.isControlPressed || hw.isMetaPressed || hw.isAltPressed;

    if (key == LogicalKeyboardKey.arrowDown || key == LogicalKeyboardKey.enter) {
      _selectCell(_selRow + 1, _selCol);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _selectCell(_selRow - 1, _selCol);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.tab) {
      _selectCell(_selRow, hw.isShiftPressed ? _selCol - 1 : _selCol + 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _selectCell(_selRow, _selCol + 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      _selectCell(_selRow, _selCol - 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.f2 && _canEdit) {
      _selectCell(_selRow, _selCol, startInlineEdit: true);
      return KeyEventResult.handled;
    }
    if ((key == LogicalKeyboardKey.delete ||
            key == LogicalKeyboardKey.backspace) &&
        _canEdit &&
        !_editingInline) {
      _clearSelectedCell();
      return KeyEventResult.handled;
    }

    // Direct type-to-edit: any printable character starts editing the selected cell!
    if (_canEdit && !_editingInline && !hasModifier) {
      final ch = event.character;
      if (ch != null && ch.isNotEmpty) {
        final code = ch.codeUnitAt(0);
        if (code >= 32 && code != 127) {
          _beginTypingInSelectedCell(ch);
          return KeyEventResult.handled;
        }
      }
    }

    return KeyEventResult.ignored;
  }

  KeyEventResult _handleInlineKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final hw = HardwareKeyboard.instance;
    if (key == LogicalKeyboardKey.escape) {
      _cancelInlineEdit();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.tab) {
      _selectCell(_selRow, hw.isShiftPressed ? _selCol - 1 : _selCol + 1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    _loadControl.cancel();
    _cellEditTick.dispose();
    _titleCtrl.dispose();
    _formulaCtrl.dispose();
    _inlineCtrl.dispose();
    _formulaFocus.dispose();
    _inlineFocus.dispose();
    _gridFocus.dispose();
    _hScroll.dispose();
    _vScroll.dispose();
    _findCtrl.dispose();
    _replaceCtrl.dispose();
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
    final matches = <({int row, int col})>[];
    for (var r = 0; r < _sheet.rows.length; r++) {
      final row = _sheet.rows[r];
      for (var c = 0; c < row.length; c++) {
        final hay = _findCaseSensitive ? row[c] : row[c].toLowerCase();
        if (hay.contains(needle)) {
          matches.add((row: r, col: c));
        }
      }
    }
    setState(() {
      _findMatches = matches;
      _findMatchIndex =
          matches.isEmpty ? 0 : _findMatchIndex.clamp(0, matches.length - 1);
    });
    _jumpToCurrentFindMatch();
  }

  void _jumpToCurrentFindMatch() {
    if (_findMatches.isEmpty) return;
    final match = _findMatches[_findMatchIndex];
    setState(() {
      _selRow = match.row;
      _selCol = match.col;
    });
    _syncControllersFromCell();
  }

  void _findStep(int delta) {
    if (_findMatches.isEmpty) return;
    setState(() {
      _findMatchIndex =
          (_findMatchIndex + delta + _findMatches.length) % _findMatches.length;
    });
    _jumpToCurrentFindMatch();
  }

  void _replaceCurrentMatch() {
    if (_findMatches.isEmpty || _findCtrl.text.isEmpty || !_canEdit) return;
    final match = _findMatches[_findMatchIndex];
    final re = RegExp(
      RegExp.escape(_findCtrl.text),
      caseSensitive: _findCaseSensitive,
    );
    final oldVal = _sheet.cellAt(match.row, match.col);
    final nextVal = oldVal.replaceFirst(re, _replaceCtrl.text);
    _sheet.setCell(match.row, match.col, nextVal);
    setState(() => _dirty = true);
    _cellEditTick.value++;
    _recomputeFindMatches();
  }

  void _replaceAllMatches() {
    final query = _findCtrl.text;
    if (query.isEmpty || !_canEdit || _findMatches.isEmpty) return;
    final re = RegExp(RegExp.escape(query), caseSensitive: _findCaseSensitive);
    final repl = _replaceCtrl.text;
    for (final match in _findMatches) {
      final oldVal = _sheet.cellAt(match.row, match.col);
      final nextVal = oldVal.replaceAll(re, repl);
      if (nextVal != oldVal) {
        _sheet.setCell(match.row, match.col, nextVal);
      }
    }
    setState(() => _dirty = true);
    _cellEditTick.value++;
    _recomputeFindMatches();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isWide = MediaQuery.of(context).size.width >= 760;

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
              _saveWorkbook();
            },
            const SingleActivator(LogicalKeyboardKey.keyS, meta: true): () {
              _saveWorkbook();
            },
            const SingleActivator(LogicalKeyboardKey.keyZ, control: true): _undo,
            const SingleActivator(LogicalKeyboardKey.keyZ, meta: true): _undo,
            const SingleActivator(LogicalKeyboardKey.keyY, control: true): _redo,
          },
          if (!_loading && _loadError == null) ...{
            const SingleActivator(LogicalKeyboardKey.keyF, control: true): () {
              setState(() => _showFindBar = true);
              _recomputeFindMatches();
            },
            const SingleActivator(LogicalKeyboardKey.keyF, meta: true): () {
              setState(() => _showFindBar = true);
              _recomputeFindMatches();
            },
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
                    color: _excelGreen.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(
                    Icons.table_chart_rounded,
                    color: _excelGreen,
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
                                hintText: 'Untitled spreadsheet',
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
                                color: _excelGreen.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                _extension,
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: _excelGreen,
                                ),
                              ),
                            ),
                        ],
                      ),
                      Text(
                        _saving
                            ? 'Saving to Drive…'
                            : !_canEdit
                                ? 'Read-only · $_selectedCellRef'
                                : _dirty
                                    ? 'Unsaved changes · $_selectedCellRef'
                                    : (_savedItem != null
                                        ? 'Saved · $_selectedCellRef${_savedItem!.encrypted ? ' · Encrypted' : ''}'
                                        : 'New spreadsheet · $_selectedCellRef'),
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
              if (!widget.readOnly &&
                  !_truncatedReadOnly &&
                  !_loading &&
                  _loadError == null)
                IconButton(
                  tooltip: _readOnlyMode ? 'Switch to edit mode' : 'View mode',
                  onPressed: () {
                    _commitPendingCellEdit();
                    setState(() {
                      _readOnlyMode = !_readOnlyMode;
                      if (_readOnlyMode) _editingInline = false;
                    });
                  },
                  icon: Icon(
                    _readOnlyMode
                        ? Icons.edit_outlined
                        : Icons.visibility_outlined,
                  ),
                ),
              if (_canEdit && !_loading && _loadError == null)
                if (isWide)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: FilledButton.icon(
                      onPressed: _saving ? null : _saveWorkbook,
                      style: FilledButton.styleFrom(
                        backgroundColor: _excelGreen,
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
                    onPressed: _saving ? null : _saveWorkbook,
                    icon: _saving
                        ? const SizedBox(
                            width: 19,
                            height: 19,
                            child: CircularProgressIndicator(strokeWidth: 2.2),
                          )
                        : Icon(
                            Icons.save_rounded,
                            color: _dirty ? _excelGreen : null,
                          ),
                  ),
              PopupMenuButton<String>(
                tooltip: 'Spreadsheet options',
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
                        title: Text('Export to device'),
                      ),
                    ),
                  if (_canEdit && _loadError == null)
                    const PopupMenuItem(
                      value: 'rename',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.drive_file_rename_outline_rounded),
                        title: Text('Rename spreadsheet'),
                      ),
                    ),
                  const PopupMenuItem(
                    value: 'info',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.info_outline_rounded),
                      title: Text('Spreadsheet info'),
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 4),
            ],
            bottom: PreferredSize(
              preferredSize: Size.fromHeight(
                (!_loading && _loadError == null)
                    ? (_canEdit ? 98 : 49)
                    : 1,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Divider(height: 1, color: theme.colorScheme.outline),
                  if (!_loading && _loadError == null && _canEdit)
                    _buildToolbar(theme),
                  if (!_loading && _loadError == null)
                    _buildFormulaBar(theme),
                ],
              ),
            ),
          ),
          body: Column(
            children: [
              if (_showFindBar && !_loading && _loadError == null)
                FindReplaceBar(
                  findController: _findCtrl,
                  replaceController: _canEdit ? _replaceCtrl : null,
                  showReplace: _canEdit,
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
              Expanded(child: _buildBody(theme)),
            ],
          ),
          bottomNavigationBar: (!_loading && _loadError == null)
              ? _buildSheetTabsBar(theme)
              : null,
        ),
      ),
    );
  }

  Widget _buildToolbar(ThemeData theme) {
    return Container(
      height: 46,
      color: theme.colorScheme.surface,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            _tbIcon(
              tooltip: 'Undo (Ctrl+Z)',
              icon: Icons.undo_rounded,
              enabled: _undoStack.isNotEmpty || _pendingEditOriginalValue != null,
              onTap: _undo,
            ),
            _tbIcon(
              tooltip: 'Redo (Ctrl+Y)',
              icon: Icons.redo_rounded,
              enabled: _redoStack.isNotEmpty,
              onTap: _redo,
            ),
            _tbDivider(theme),
            _tbChip(icon: Icons.add_rounded, label: 'Row', onTap: _addRow),
            _tbChip(icon: Icons.remove_rounded, label: 'Row', onTap: _deleteRow),
            _tbDivider(theme),
            _tbChip(icon: Icons.add_rounded, label: 'Col', onTap: _addColumn),
            _tbChip(icon: Icons.remove_rounded, label: 'Col', onTap: _deleteColumn),
            _tbDivider(theme),
            PopupMenuButton<String>(
              tooltip: 'Insert formula',
              onSelected: _insertFormulaTemplate,
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'SUM', child: Text('SUM(range)')),
                PopupMenuItem(value: 'AVERAGE', child: Text('AVERAGE(range)')),
                PopupMenuItem(value: 'MIN', child: Text('MIN(range)')),
                PopupMenuItem(value: 'MAX', child: Text('MAX(range)')),
                PopupMenuItem(value: 'COUNT', child: Text('COUNT(range)')),
              ],
              child: Container(
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: _excelGreen.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'fx',
                      style: TextStyle(
                        fontStyle: FontStyle.italic,
                        fontWeight: FontWeight.w800,
                        color: _excelGreen,
                      ),
                    ),
                    SizedBox(width: 4),
                    Text(
                      'Formula',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: _excelGreen,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            _tbDivider(theme),
            _tbIcon(
              tooltip: 'Clear cell',
              icon: Icons.backspace_outlined,
              onTap: _clearSelectedCell,
            ),
            _tbIcon(
              tooltip: 'Copy cell value',
              icon: Icons.copy_rounded,
              onTap: () {
                final text = _sheet.displayValue(_selRow, _selCol);
                Clipboard.setData(ClipboardData(text: text));
                _showNotice('Copied "$text"');
              },
            ),
            _tbIcon(
              tooltip: 'Highlight header row',
              icon: Icons.view_headline_rounded,
              active: _boldHeaderRow,
              onTap: () => setState(() => _boldHeaderRow = !_boldHeaderRow),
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
                ? _excelGreen.withValues(alpha: 0.16)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(
            icon,
            size: 19,
            color: !enabled
                ? theme.colorScheme.onSurface.withValues(alpha: 0.28)
                : (active
                    ? _excelGreen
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
          padding: const EdgeInsets.symmetric(horizontal: 8),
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
              Icon(icon, size: 15),
              const SizedBox(width: 3),
              Text(
                label,
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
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

  Widget _buildFormulaBar(ThemeData theme) {
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border(top: BorderSide(color: theme.colorScheme.outline)),
      ),
      child: Row(
        children: [
          Container(
            width: 58,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _excelGreen.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: _excelGreen.withValues(alpha: 0.35)),
            ),
            child: Text(
              _selectedCellRef,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: _excelGreen,
              ),
            ),
          ),
          const SizedBox(width: 8),
          const Text(
            'fx',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              fontStyle: FontStyle.italic,
              color: _excelGreen,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _formulaCtrl,
              focusNode: _formulaFocus,
              readOnly: !_canEdit,
              maxLines: 1,
              style: theme.textTheme.bodyMedium?.copyWith(fontSize: 14),
              decoration: InputDecoration(
                isDense: true,
                hintText: _canEdit
                    ? 'Select a cell and type, or enter a formula (e.g. =SUM(A1:A5))'
                    : (_truncatedReadOnly
                        ? 'Read-only (file exceeds ${XlsxCodec.maxEditRows}×${XlsxCodec.maxEditCols} edit cap)'
                        : 'Read-only mode — tap Edit to modify'),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: theme.colorScheme.outline),
                ),
              ),
              onSubmitted: (_) => _selectCell(_selRow + 1, _selCol),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(ThemeData theme) {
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
                const CircularProgressIndicator(color: _excelGreen),
                const SizedBox(height: 18),
                Text(_loadStage, style: theme.textTheme.titleSmall),
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 6,
                    color: _excelGreen,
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
                      ? Icons.table_chart_outlined
                      : Icons.error_outline_rounded,
                  size: 56,
                  color: _tooLarge ? Colors.amber : Colors.redAccent,
                ),
                const SizedBox(height: 14),
                Text(
                  _tooLarge
                      ? 'Spreadsheet is too large to open'
                      : 'Could not open spreadsheet',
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
                          backgroundColor: _excelGreen,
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
    final sheet = _sheet;
    final cols = sheet.colCount;
    final gridBg = isDark ? const Color(0xFF0E131B) : Colors.white;
    final zebraBg = isDark ? const Color(0xFF131924) : const Color(0xFFF8FAFC);
    final headerBg = isDark ? const Color(0xFF1A2230) : const Color(0xFFF1F5F9);
    final borderColor =
        isDark ? const Color(0xFF232D3E) : const Color(0xFFE2E8F0);
    final headerTextColor =
        theme.colorScheme.onSurface.withValues(alpha: 0.72);
    final cellTextColor = theme.colorScheme.onSurface.withValues(alpha: 0.92);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_truncatedReadOnly)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            color: Colors.amber.withValues(alpha: 0.16),
            child: Row(
              children: [
                const Icon(
                  Icons.info_outline_rounded,
                  size: 18,
                  color: Colors.amber,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Showing first ${sheet.rows.length} of ${sheet.totalRows} rows (${sheet.colCount} of ${sheet.totalCols} cols). Opened read-only to prevent data loss.',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: RepaintBoundary(
            child: Focus(
              focusNode: _gridFocus,
              onKeyEvent: (_, event) => _handleGridKeyEvent(event),
              child: Scrollbar(
                controller: _hScroll,
                thumbVisibility: true,
                child: SingleChildScrollView(
                  controller: _hScroll,
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(
                    width: _rowNumWidth + cols * _colWidth,
                    child: Column(
                      children: [
                        Container(
                          height: 34,
                          color: headerBg,
                          child: Row(
                            children: [
                              _headerCell(
                                '#',
                                width: _rowNumWidth,
                                borderColor: borderColor,
                                selected: false,
                                textColor: headerTextColor,
                              ),
                              for (var c = 0; c < cols; c++)
                                GestureDetector(
                                  onTap: () => _selectCell(0, c),
                                  child: _headerCell(
                                    XlsxCodec.columnName(c),
                                    width: _colWidth,
                                    borderColor: borderColor,
                                    selected: c == _selCol,
                                    textColor: headerTextColor,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: ValueListenableBuilder<int>(
                            valueListenable: _cellEditTick,
                            builder: (_, _, _) => Scrollbar(
                              controller: _vScroll,
                              thumbVisibility: true,
                              child: ListView.builder(
                                controller: _vScroll,
                                itemExtent: _rowHeight,
                                addAutomaticKeepAlives: false,
                                itemCount: sheet.rows.length,
                                itemBuilder: (_, r) {
                                  final isHeaderRow = _boldHeaderRow && r == 0;
                                  final bg = isHeaderRow
                                      ? (isDark
                                          ? const Color(0xFF16212C)
                                          : const Color(0xFFECFDF5))
                                      : (r.isEven ? gridBg : zebraBg);
                                  final isRowSelected = r == _selRow;

                                  return ColoredBox(
                                    color: bg,
                                    child: Row(
                                      children: [
                                        GestureDetector(
                                          onTap: () => _selectCell(r, 0),
                                          child: Container(
                                            width: _rowNumWidth,
                                            height: _rowHeight,
                                            alignment: Alignment.center,
                                            decoration: BoxDecoration(
                                              color: isRowSelected
                                                  ? _excelGreen.withValues(
                                                      alpha: 0.2,
                                                    )
                                                  : headerBg,
                                              border: Border(
                                                right: BorderSide(
                                                  color: borderColor,
                                                ),
                                                bottom: BorderSide(
                                                  color: borderColor,
                                                ),
                                              ),
                                            ),
                                            child: Text(
                                              '${r + 1}',
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: isRowSelected
                                                    ? FontWeight.w800
                                                    : FontWeight.w500,
                                                color: isRowSelected
                                                    ? _excelGreen
                                                    : headerTextColor,
                                              ),
                                            ),
                                          ),
                                        ),
                                        for (var c = 0; c < cols; c++)
                                          _buildDataCell(
                                            sheet: sheet,
                                            row: r,
                                            col: c,
                                            bold: isHeaderRow,
                                            borderColor: borderColor,
                                            cellTextColor: cellTextColor,
                                            selected: isRowSelected &&
                                                c == _selCol,
                                          ),
                                      ],
                                    ),
                                  );
                                },
                              ),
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
        ),
      ],
    );
  }

  Widget _headerCell(
    String label, {
    required double width,
    required Color borderColor,
    required bool selected,
    required Color textColor,
  }) {
    return Container(
      width: width,
      height: 34,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: selected ? _excelGreen.withValues(alpha: 0.2) : null,
        border: Border(
          right: BorderSide(color: borderColor),
          bottom: BorderSide(color: borderColor),
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          color: selected ? _excelGreen : textColor,
        ),
      ),
    );
  }

  Widget _buildDataCell({
    required ExcelSheetData sheet,
    required int row,
    required int col,
    required bool bold,
    required Color borderColor,
    required Color cellTextColor,
    required bool selected,
  }) {
    if (selected && _editingInline && _canEdit) {
      return Container(
        key: ValueKey('inline_${row}_$col'),
        width: _colWidth,
        height: _rowHeight,
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          color: _excelGreen.withValues(alpha: 0.08),
          border: Border.all(color: _excelGreen, width: 2),
        ),
        child: Focus(
          onKeyEvent: (_, event) => _handleInlineKeyEvent(event),
          child: TextField(
            controller: _inlineCtrl,
            focusNode: _inlineFocus,
            autofocus: true,
            maxLines: 1,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
              color: cellTextColor,
            ),
            cursorColor: _excelGreen,
            decoration: const InputDecoration(
              isDense: true,
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              contentPadding: EdgeInsets.zero,
            ),
            onSubmitted: (_) => _selectCell(_selRow + 1, _selCol),
          ),
        ),
      );
    }

    final raw = sheet.cellAt(row, col);
    final display = raw.isEmpty ? '' : sheet.displayValue(row, col);
    final isNumeric = raw.isNotEmpty && sheet.isNumericCell(row, col);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (selected && _canEdit && !_editingInline) {
          // Clicking an already-selected cell leaves focus ready to type; double-tap edits preserving text.
          _gridFocus.requestFocus();
        } else {
          _selectCell(row, col);
        }
      },
      onDoubleTap: () => _selectCell(row, col, startInlineEdit: true),
      onLongPress: () {
        if (display.isEmpty) return;
        Clipboard.setData(ClipboardData(text: display));
        _showNotice('Cell copied to clipboard');
      },
      child: Container(
        width: _colWidth,
        height: _rowHeight,
        alignment: isNumeric ? Alignment.centerRight : Alignment.centerLeft,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: selected ? _excelGreen.withValues(alpha: 0.1) : null,
          border: selected
              ? Border.all(color: _excelGreen, width: 2)
              : Border(
                  right: BorderSide(color: borderColor),
                  bottom: BorderSide(color: borderColor),
                ),
        ),
        child: display.isEmpty
            ? null
            : Text(
                display,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
                  color: raw.startsWith('=') && display == raw
                      ? Colors.redAccent
                      : cellTextColor,
                ),
              ),
      ),
    );
  }

  Widget _buildSheetTabsBar(ThemeData theme) {
    final sheet = _sheet;
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border(top: BorderSide(color: theme.colorScheme.outline)),
      ),
      child: Row(
        children: [
          if (_canEdit && !_isDelimited)
            IconButton(
              tooltip: 'Add sheet',
              visualDensity: VisualDensity.compact,
              onPressed: _addSheet,
              icon: const Icon(Icons.add_rounded, size: 20),
            ),
          Expanded(
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              itemCount: _workbook.sheets.length,
              itemBuilder: (_, i) {
                final s = _workbook.sheets[i];
                final active = i == _sheetIndex;
                return Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 3,
                    vertical: 6,
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () {
                      _commitPendingCellEdit();
                      setState(() {
                        _sheetIndex = i;
                        _selRow = 0;
                        _selCol = 0;
                        _editingInline = false;
                      });
                      _syncControllersFromCell();
                      _cellEditTick.value++;
                    },
                    onDoubleTap:
                        (_canEdit && !_isDelimited) ? () => _renameSheet(i) : null,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: active
                            ? _excelGreen.withValues(alpha: 0.16)
                            : theme.colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: active
                              ? _excelGreen
                              : theme.colorScheme.outline.withValues(alpha: 0.6),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            s.name,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight:
                                  active ? FontWeight.w700 : FontWeight.w500,
                              color: active
                                  ? _excelGreen
                                  : theme.colorScheme.onSurface,
                            ),
                          ),
                          if (active && _canEdit && !_isDelimited) ...[
                            const SizedBox(width: 4),
                            PopupMenuButton<String>(
                              padding: EdgeInsets.zero,
                              tooltip: 'Sheet options',
                              onSelected: (v) {
                                if (v == 'rename') _renameSheet(i);
                                if (v == 'delete') _deleteSheet(i);
                              },
                              itemBuilder: (_) => [
                                const PopupMenuItem(
                                  value: 'rename',
                                  child: Text('Rename sheet'),
                                ),
                                if (_workbook.sheets.length > 1)
                                  const PopupMenuItem(
                                    value: 'delete',
                                    child: Text(
                                      'Delete sheet',
                                      style: TextStyle(color: Colors.redAccent),
                                    ),
                                  ),
                              ],
                              child: const Icon(
                                Icons.arrow_drop_down_rounded,
                                size: 16,
                                color: _excelGreen,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '${sheet.rows.length}×${sheet.colCount}',
            style: theme.textTheme.labelSmall?.copyWith(fontSize: 11.5),
          ),
          const SizedBox(width: 8),
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _dirty && _canEdit
                  ? const Color(0xFFD97706)
                  : const Color(0xFF16A34A),
            ),
          ),
        ],
      ),
    );
  }
}
