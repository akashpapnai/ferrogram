import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/drive_item.dart';
import '../models/markdown_reading_prefs.dart';
import '../models/transfer_task.dart';
import '../services/clipboard_image_service.dart';
import '../services/format_utils.dart';
import '../services/markdown_links.dart';
import '../services/office_file_utils.dart';
import '../state/drive_controller.dart';
import '../widgets/find_replace_bar.dart';
import '../widgets/markdown_reading_controls.dart';
import '../widgets/text_input_dialog.dart';

enum _MarkdownViewMode { preview, edit, split }

typedef _MarkdownSpanBuilder = TextSpan Function(
  BuildContext context,
  String text,
  TextStyle? style,
);

class _MarkdownTextEditingController extends TextEditingController {
  _MarkdownTextEditingController(this._spanBuilder);

  final _MarkdownSpanBuilder _spanBuilder;

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final span = _spanBuilder(context, text, style);
    final composing = value.composing;
    if (!withComposing ||
        !composing.isValid ||
        composing.isCollapsed ||
        composing.end > text.length) {
      return span;
    }

    return _applyComposingUnderline(span, composing);
  }
}

TextSpan _applyComposingUnderline(TextSpan span, TextRange composing) {
  var offset = 0;

  TextSpan visit(TextSpan current) {
    final children = <InlineSpan>[];
    final text = current.text;
    if (text != null) {
      final end = offset + text.length;
      final overlapStart = offset < composing.start ? composing.start : offset;
      final overlapEnd = end > composing.end ? composing.end : end;
      if (overlapStart < overlapEnd) {
        final beforeLength = overlapStart - offset;
        if (beforeLength > 0) {
          children.add(TextSpan(text: text.substring(0, beforeLength)));
        }
        children.add(
          TextSpan(
            text: text.substring(beforeLength, overlapEnd - offset),
            style: const TextStyle(decoration: TextDecoration.underline),
          ),
        );
        if (overlapEnd < end) {
          children.add(TextSpan(text: text.substring(overlapEnd - offset)));
        }
      } else {
        children.add(TextSpan(text: text));
      }
      offset = end;
    }

    for (final child in current.children ?? const <InlineSpan>[]) {
      if (child is TextSpan) {
        children.add(visit(child));
      } else {
        children.add(child);
        offset += child.toPlainText().length;
      }
    }
    return TextSpan(style: current.style, children: children);
  }

  return visit(span);
}

class _MarkdownCodeBlockBuilder extends MarkdownElementBuilder {
  _MarkdownCodeBlockBuilder({
    required this.palette,
    required this.fontSize,
    required this.lineHeight,
  });

  final MarkdownSurfacePalette palette;
  final double fontSize;
  final double lineHeight;

  bool get isDark => palette.isDark;

  static const Map<String, String> _languageAliases = {
    'c++': 'cpp',
    'cc': 'cpp',
    'c#': 'csharp',
    'cs': 'csharp',
    'js': 'javascript',
    'jsx': 'javascript',
    'ts': 'typescript',
    'tsx': 'typescript',
    'py': 'python',
    'yml': 'yaml',
    'sh': 'shell',
    'bash': 'shell',
    'zsh': 'shell',
    'xml': 'html',
    'htm': 'html',
    'scss': 'css',
    'txt': 'plain',
    'plaintext': 'plain',
    'text': 'plain',
  };

  static const Map<String, Set<String>> _keywords = {
    'dart': {
      'abstract',
      'as',
      'assert',
      'async',
      'await',
      'break',
      'case',
      'catch',
      'class',
      'const',
      'continue',
      'default',
      'do',
      'else',
      'enum',
      'extends',
      'false',
      'final',
      'finally',
      'for',
      'if',
      'implements',
      'import',
      'in',
      'interface',
      'is',
      'late',
      'new',
      'null',
      'of',
      'on',
      'operator',
      'part',
      'required',
      'return',
      'sealed',
      'static',
      'super',
      'switch',
      'this',
      'throw',
      'true',
      'try',
      'typedef',
      'var',
      'void',
      'while',
      'with',
      'yield',
    },
    'javascript': {
      'async',
      'await',
      'break',
      'case',
      'catch',
      'class',
      'const',
      'continue',
      'debugger',
      'default',
      'delete',
      'do',
      'else',
      'export',
      'extends',
      'false',
      'finally',
      'for',
      'from',
      'function',
      'if',
      'import',
      'in',
      'instanceof',
      'let',
      'new',
      'null',
      'of',
      'return',
      'static',
      'super',
      'switch',
      'this',
      'throw',
      'true',
      'try',
      'typeof',
      'var',
      'void',
      'while',
      'yield',
    },
    'typescript': {
      'abstract',
      'any',
      'as',
      'async',
      'await',
      'boolean',
      'break',
      'case',
      'catch',
      'class',
      'const',
      'constructor',
      'continue',
      'default',
      'declare',
      'do',
      'else',
      'enum',
      'export',
      'extends',
      'false',
      'finally',
      'for',
      'from',
      'function',
      'if',
      'implements',
      'import',
      'in',
      'infer',
      'interface',
      'is',
      'keyof',
      'let',
      'never',
      'new',
      'null',
      'number',
      'of',
      'private',
      'protected',
      'public',
      'readonly',
      'return',
      'static',
      'string',
      'super',
      'switch',
      'this',
      'throw',
      'true',
      'try',
      'type',
      'typeof',
      'undefined',
      'unknown',
      'var',
      'void',
      'while',
    },
    'python': {
      'and',
      'as',
      'assert',
      'async',
      'await',
      'break',
      'class',
      'continue',
      'def',
      'del',
      'elif',
      'else',
      'except',
      'False',
      'finally',
      'for',
      'from',
      'global',
      'if',
      'import',
      'in',
      'is',
      'lambda',
      'None',
      'nonlocal',
      'not',
      'or',
      'pass',
      'raise',
      'return',
      'True',
      'try',
      'while',
      'with',
      'yield',
    },
    'sql': {
      'alter',
      'and',
      'as',
      'by',
      'case',
      'create',
      'delete',
      'distinct',
      'drop',
      'else',
      'end',
      'from',
      'group',
      'having',
      'insert',
      'into',
      'join',
      'left',
      'limit',
      'not',
      'null',
      'on',
      'or',
      'order',
      'right',
      'select',
      'set',
      'table',
      'then',
      'union',
      'update',
      'values',
      'when',
      'where',
    },
    'json': {'false', 'null', 'true'},
    'css': {
      'charset',
      'container',
      'font-face',
      'import',
      'important',
      'keyframes',
      'layer',
      'media',
      'supports',
    },
  };

  static const Set<String> _commonKeywords = {
    'break',
    'case',
    'catch',
    'class',
    'const',
    'continue',
    'else',
    'enum',
    'false',
    'final',
    'for',
    'function',
    'if',
    'import',
    'let',
    'new',
    'null',
    'return',
    'static',
    'super',
    'switch',
    'this',
    'throw',
    'true',
    'try',
    'var',
    'void',
    'while',
  };

  @override
  bool isBlockElement() => true;

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    md.Element? codeElement;
    for (final child in element.children ?? const []) {
      if (child is md.Element && child.tag == 'code') {
        codeElement = child;
        break;
      }
    }
    if (codeElement == null) return null;

    final rawLanguage = (codeElement.attributes['class'] ?? '')
        .replaceFirst('language-', '')
        .toLowerCase();
    final language = _languageAliases[rawLanguage] ?? rawLanguage;
    final code = codeElement.textContent.replaceFirst(RegExp(r'\n$'), '');
    final baseStyle = TextStyle(
      color: palette.codeInk,
      fontFamily: MarkdownFontFamily.mono.primaryFamily,
      fontFamilyFallback: MarkdownFontFamily.mono.fallbacks,
      fontSize: fontSize,
      height: lineHeight,
    );
    final spans = _highlightCode(code, language, baseStyle);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 8, 4),
          child: Row(
            children: [
              Text(
                language.isEmpty ? 'code' : language,
                style: TextStyle(
                  color: palette.mutedInk,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.6,
                ),
              ),
              const Spacer(),
              _CodeBlockCopyButton(code: code, iconColor: palette.mutedInk),
            ],
          ),
        ),
        Divider(height: 1, color: palette.codeBorder),
        Padding(
          padding: const EdgeInsets.all(14),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SelectionArea(
              child: Text.rich(
                TextSpan(style: baseStyle, children: spans),
                softWrap: false,
              ),
            ),
          ),
        ),
      ],
    );
  }

  List<TextSpan> _highlightCode(
    String code,
    String language,
    TextStyle baseStyle,
  ) {
    final spans = <TextSpan>[];
    final tokenPattern = RegExp(
      r'''//[^\n]*|/\*[\s\S]*?\*/|--[^\n]*|#[^\n]*|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\b\d+(?:\.\d+)?\b|\b[A-Za-z_$][A-Za-z0-9_$]*\b''',
    );
    var cursor = 0;
    for (final match in tokenPattern.allMatches(code)) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: code.substring(cursor, match.start)));
      }

      final token = match.group(0)!;
      final color = _colorForToken(
        code,
        match,
        token,
        language,
        baseStyle.color!,
      );
      spans.add(
        TextSpan(
          text: token,
          style: color == baseStyle.color
              ? null
              : baseStyle.copyWith(color: color),
        ),
      );
      cursor = match.end;
    }
    if (cursor < code.length) {
      spans.add(TextSpan(text: code.substring(cursor)));
    }
    return spans;
  }

  Color _colorForToken(
    String code,
    RegExpMatch match,
    String token,
    String language,
    Color baseColor,
  ) {
    if (language == 'plain') return baseColor;
    final isDark = this.isDark;
    final isComment =
        (token.startsWith('//') &&
            const {
              'cpp',
              'csharp',
              'dart',
              'go',
              'javascript',
              'java',
              'kotlin',
              'rust',
              'swift',
              'typescript',
            }.contains(language)) ||
        (token.startsWith('/*') &&
            !const {'python', 'shell', 'yaml', 'json'}.contains(language)) ||
        (token.startsWith('#') &&
            const {'python', 'ruby', 'shell', 'yaml'}.contains(language)) ||
        (token.startsWith('--') && language == 'sql');
    if (isComment) {
      return isDark ? const Color(0xFF8B949E) : const Color(0xFF6E7781);
    }

    if (token.startsWith('"') || token.startsWith("'")) {
      final remainder = code.substring(match.end).trimLeft();
      if ((language == 'json' || language == 'yaml') &&
          remainder.startsWith(':')) {
        return isDark ? const Color(0xFF79C0FF) : const Color(0xFF0550AE);
      }
      return isDark ? const Color(0xFFA5D6A7) : const Color(0xFF0A6B35);
    }

    if (RegExp(r'^\d').hasMatch(token)) {
      return isDark ? const Color(0xFFFFD580) : const Color(0xFF8250DF);
    }

    final languageKeywords = _keywords[language] ?? _commonKeywords;
    final keyword = language == 'sql' ? token.toLowerCase() : token;
    if (languageKeywords.contains(keyword)) {
      return isDark ? const Color(0xFFFF7B72) : const Color(0xFFCF222E);
    }

    final before = code.substring(0, match.start);
    final after = code.substring(match.end).trimLeft();
    if ((language == 'yaml' || language == 'css') && after.startsWith(':')) {
      return isDark ? const Color(0xFF79C0FF) : const Color(0xFF0550AE);
    }
    if (language == 'html' && (before.endsWith('<') || before.endsWith('</'))) {
      return isDark ? const Color(0xFFD2A8FF) : const Color(0xFF8250DF);
    }
    if (language == 'html' && after.startsWith('=')) {
      return isDark ? const Color(0xFF79C0FF) : const Color(0xFF0550AE);
    }
    if (after.startsWith('(')) {
      return isDark ? const Color(0xFFD2A8FF) : const Color(0xFF8250DF);
    }
    return baseColor;
  }
}

class _CodeBlockCopyButton extends StatefulWidget {
  const _CodeBlockCopyButton({required this.code, required this.iconColor});

  final String code;
  final Color iconColor;

  @override
  State<_CodeBlockCopyButton> createState() => _CodeBlockCopyButtonState();
}

class _CodeBlockCopyButtonState extends State<_CodeBlockCopyButton> {
  bool _copied = false;
  Timer? _resetTimer;

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.code));
    if (!mounted) return;
    setState(() => _copied = true);
    _resetTimer?.cancel();
    _resetTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: _copied ? 'Copied' : 'Copy code',
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: _copy,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                _copied ? Icons.check_rounded : Icons.copy_rounded,
                size: 14,
                color: _copied ? Colors.green : widget.iconColor,
              ),
              const SizedBox(width: 4),
              Text(
                _copied ? 'Copied' : 'Copy',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: _copied ? Colors.green : widget.iconColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// In-app GitHub-Flavored Markdown viewer & editor supporting `.md`, `.markdown`,
/// `.mdown`, and `.mkd` files with Preview, Edit, and wide-screen Split modes.
class MarkdownEditorScreen extends StatefulWidget {
  const MarkdownEditorScreen({
    super.key,
    this.existingItem,
    this.readOnly = false,
    this.onDownload,
  });

  final DriveItem? existingItem;
  final bool readOnly;
  final void Function(DriveItem item)? onDownload;

  static const int maxFileBytes = 5 * 1024 * 1024; // 5 MB
  static const List<String> extensions = ['.md', '.markdown', '.mdown', '.mkd'];

  static bool isMarkdownMimeOrName({
    String? mimeType,
    required String fileName,
  }) {
    final lowerName = fileName.trim().toLowerCase();
    for (final ext in extensions) {
      if (lowerName.endsWith(ext)) return true;
    }
    final lowerMime = (mimeType ?? '').trim().toLowerCase();
    return lowerMime == 'text/markdown' || lowerMime == 'text/x-markdown';
  }

  @override
  State<MarkdownEditorScreen> createState() => _MarkdownEditorScreenState();
}

class _MarkdownEditorScreenState extends State<MarkdownEditorScreen> {
  late final _MarkdownTextEditingController _editorCtrl;
  final UndoHistoryController _undoHistoryCtrl = UndoHistoryController();
  final FocusNode _screenFocus = FocusNode();
  final FocusNode _editorFocus = FocusNode();
  final TextEditingController _findCtrl = TextEditingController();
  final TextEditingController _replaceCtrl = TextEditingController();
  final ScrollController _editorScrollCtrl = ScrollController();
  final ScrollController _previewScrollCtrl = ScrollController();
  bool _syncingScroll = false;
  bool _showFindBar = false;
  bool _findCaseSensitive = false;
  List<int> _findMatches = const [];
  int _findMatchIndex = 0;

  DriveItem? _item;
  String _fileName = 'Untitled.md';
  _MarkdownViewMode _mode = _MarkdownViewMode.preview;
  TransferControl _loadControl = TransferControl();
  bool _loading = true;
  bool _saving = false;
  bool _dirty = false;
  bool _tooLarge = false;
  bool _suppressTextListener = false;
  late final DriveController _driveController;
  DriveItem? _remoteUpdateAvailable;
  String _loadStage = 'Loading Markdown…';
  int _receivedBytes = 0;
  int _totalBytes = 0;
  String? _loadError;
  MarkdownReadingPrefs _readingPrefs = const MarkdownReadingPrefs();
  bool _readingPrefsModified = false;
  List<DriveItem> _allNotes = const [];
  List<({DriveItem item, String excerpt})> _backlinks = const [];
  bool _uploadingImage = false;
  String? _loadedCachePath;
  final Map<String, File> _localPreviewImages = {};

  bool get _canEdit => !widget.readOnly;
  bool get _isEditorFocused => _editorFocus.hasFocus;
  String get _modLabel => Platform.isMacOS ? '⌘' : 'Ctrl';

  @override
  void initState() {
    super.initState();
    _editorCtrl = _MarkdownTextEditingController(_buildMarkdownTextSpan);
    _driveController = context.read<DriveController>();
    _driveController.addListener(_onDriveControllerChanged);
    unawaited(_loadReadingPrefs());
    _item = widget.existingItem;
    if (_item == null) {
      _fileName = 'Untitled.md';
      _mode = _MarkdownViewMode.edit;
      _loading = false;
    } else {
      _fileName = _item!.name;
      _loadExisting(_item!);
    }
    _editorCtrl.addListener(_onTextChanged);
    _editorScrollCtrl.addListener(_syncEditorScroll);
    _previewScrollCtrl.addListener(_syncPreviewScroll);
  }

  Future<void> _loadReadingPrefs() async {
    final raw = await _driveController.loadMarkdownReaderPrefsJson();
    if (!mounted || _readingPrefsModified || raw == null || raw.isEmpty) {
      return;
    }
    final decoded = MarkdownReadingPrefs.decode(raw);
    if (decoded != _readingPrefs) {
      setState(() => _readingPrefs = decoded);
    }
  }

  void _updateReadingPrefs(MarkdownReadingPrefs next) {
    _readingPrefsModified = true;
    if (next == _readingPrefs) return;
    setState(() => _readingPrefs = next);
    unawaited(_driveController.saveMarkdownReaderPrefsJson(next.encode()));
  }

  void _adjustFontSize(double delta) {
    _updateReadingPrefs(
      _readingPrefs.copyWith(fontSize: _readingPrefs.fontSize + delta),
    );
  }

  void _resetFontSize() {
    _updateReadingPrefs(
      _readingPrefs.copyWith(fontSize: MarkdownReadingPrefs.defaultFontSize),
    );
  }

  void _openReadingSheet() {
    showMarkdownReadingSheet(
      context: context,
      initialPrefs: _readingPrefs,
      onChanged: _updateReadingPrefs,
      onOpenShortcuts: _openShortcutsDialog,
    );
  }

  void _openShortcutsDialog() {
    showMarkdownShortcutsDialog(context: context, canEdit: _canEdit);
  }

  void _togglePreviewEditMode() {
    if (!_canEdit || _loading || _loadError != null) return;
    setState(() {
      _mode = _mode == _MarkdownViewMode.preview
          ? _MarkdownViewMode.edit
          : _MarkdownViewMode.preview;
    });
    if (_mode == _MarkdownViewMode.edit) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _editorFocus.requestFocus();
      });
    } else if (_mode == _MarkdownViewMode.preview) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _screenFocus.requestFocus();
      });
    }
  }

  void _toggleSplitMode(bool isWide) {
    if (!_canEdit || !isWide || _loading || _loadError != null) return;
    setState(() {
      _mode = _mode == _MarkdownViewMode.split
          ? _MarkdownViewMode.edit
          : _MarkdownViewMode.split;
    });
  }

  @override
  void dispose() {
    _loadControl.cancel();
    _driveController.removeListener(_onDriveControllerChanged);
    _editorCtrl.removeListener(_onTextChanged);
    _editorScrollCtrl
      ..removeListener(_syncEditorScroll)
      ..dispose();
    _previewScrollCtrl
      ..removeListener(_syncPreviewScroll)
      ..dispose();
    _editorCtrl.dispose();
    _undoHistoryCtrl.dispose();
    _screenFocus.dispose();
    _editorFocus.dispose();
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
    final text = _editorCtrl.text;
    final haystack = _findCaseSensitive ? text : text.toLowerCase();
    final needle = _findCaseSensitive ? query : query.toLowerCase();
    final offsets = <int>[];
    var start = 0;
    while (true) {
      final idx = haystack.indexOf(needle, start);
      if (idx == -1) break;
      offsets.add(idx);
      start = idx + needle.length;
    }
    setState(() {
      _findMatches = offsets;
      _findMatchIndex = offsets.isEmpty
          ? 0
          : _findMatchIndex.clamp(0, offsets.length - 1);
    });
    _selectCurrentFindMatch();
  }

  void _selectCurrentFindMatch() {
    if (_findMatches.isEmpty || _findCtrl.text.isEmpty) return;
    final start = _findMatches[_findMatchIndex];
    final end = (start + _findCtrl.text.length).clamp(
      0,
      _editorCtrl.text.length,
    );
    _editorCtrl.selection = TextSelection(baseOffset: start, extentOffset: end);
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
    if (_findMatches.isEmpty || _findCtrl.text.isEmpty || !_canEdit) return;
    final start = _findMatches[_findMatchIndex];
    final end = start + _findCtrl.text.length;
    final replacement = _replaceCtrl.text;
    final text = _editorCtrl.text;
    _editorCtrl.value = TextEditingValue(
      text: text.replaceRange(start, end, replacement),
      selection: TextSelection.collapsed(offset: start + replacement.length),
    );
    _recomputeFindMatches();
  }

  void _replaceAllMatches() {
    final query = _findCtrl.text;
    if (query.isEmpty || !_canEdit || _findMatches.isEmpty) return;
    final replacement = _replaceCtrl.text;
    final re = RegExp(RegExp.escape(query), caseSensitive: _findCaseSensitive);
    final updated = _editorCtrl.text.replaceAll(re, replacement);
    _editorCtrl.text = updated;
    _recomputeFindMatches();
  }

  void _onTextChanged() {
    if (_suppressTextListener) return;
    if (!_dirty && !_loading) {
      setState(() => _dirty = true);
    } else if (_mode == _MarkdownViewMode.split) {
      setState(() {});
    }
  }

  bool _sameMarkdownContent(DriveItem first, DriveItem second) {
    if (first.size != second.size) return false;
    final firstHash = first.sha256;
    final secondHash = second.sha256;
    if (firstHash != null && secondHash != null) {
      return firstHash == secondHash;
    }
    if (first.chunks.length != second.chunks.length) return false;
    for (var index = 0; index < first.chunks.length; index++) {
      final firstChunk = first.chunks[index];
      final secondChunk = second.chunks[index];
      if (firstChunk.messageId != secondChunk.messageId ||
          firstChunk.size != secondChunk.size ||
          firstChunk.encrypted != secondChunk.encrypted) {
        return false;
      }
    }
    return true;
  }

  void _onDriveControllerChanged() {
    final currentItem = _item;
    if (!mounted || currentItem == null || _saving || _loading) return;

    DriveItem? latestItem;
    for (final item in _driveController.items) {
      if (item.id == currentItem.id) {
        latestItem = item;
        break;
      }
    }
    if (latestItem == null) return;

    if (_sameMarkdownContent(currentItem, latestItem)) {
      if (currentItem.name != latestItem.name ||
          currentItem.updatedAt != latestItem.updatedAt) {
        setState(() {
          _item = latestItem;
          _fileName = latestItem!.name;
        });
      }
      return;
    }

    if (_dirty) {
      final pendingUpdate = _remoteUpdateAvailable;
      if (pendingUpdate != null &&
          _sameMarkdownContent(pendingUpdate, latestItem)) {
        return;
      }
      setState(() => _remoteUpdateAvailable = latestItem);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'This Markdown file changed on another device. Reload to discard local edits.',
          ),
          action: SnackBarAction(
            label: 'Reload',
            onPressed: _reloadRemoteUpdate,
          ),
        ),
      );
      return;
    }

    _remoteUpdateAvailable = null;
    _loadExisting(latestItem, forceRefresh: true);
  }

  void _reloadRemoteUpdate() {
    final item = _remoteUpdateAvailable;
    if (!mounted || item == null) return;
    _remoteUpdateAvailable = null;
    _dirty = false;
    _loadExisting(item, forceRefresh: true);
  }

  void _syncEditorScroll() {
    _syncScroll(_editorScrollCtrl, _previewScrollCtrl);
  }

  void _syncPreviewScroll() {
    _syncScroll(_previewScrollCtrl, _editorScrollCtrl);
  }

  void _syncScroll(ScrollController source, ScrollController target) {
    if (_syncingScroll ||
        _mode != _MarkdownViewMode.split ||
        !source.hasClients ||
        !target.hasClients) {
      return;
    }

    final sourcePosition = source.position;
    final targetPosition = target.position;
    if (!sourcePosition.hasContentDimensions ||
        !targetPosition.hasContentDimensions) {
      return;
    }

    final sourceExtent = sourcePosition.maxScrollExtent;
    final targetExtent = targetPosition.maxScrollExtent;
    final progress = sourceExtent == 0
        ? 0.0
        : sourcePosition.pixels / sourceExtent;
    final targetOffset = (targetExtent * progress)
        .clamp(0.0, targetExtent)
        .toDouble();
    if ((targetPosition.pixels - targetOffset).abs() < 1) return;

    _syncingScroll = true;
    try {
      target.jumpTo(targetOffset);
    } finally {
      _syncingScroll = false;
    }
  }

  void _applyEditorHistory(void Function() action) {
    final scrollOffset = _editorScrollCtrl.hasClients
        ? _editorScrollCtrl.offset
        : null;
    action();
    if (scrollOffset == null) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_editorScrollCtrl.hasClients) return;
      final position = _editorScrollCtrl.position;
      _editorScrollCtrl.jumpTo(
        scrollOffset.clamp(0.0, position.maxScrollExtent).toDouble(),
      );
    });
  }

  void _undoEditor() => _applyEditorHistory(_undoHistoryCtrl.undo);

  void _redoEditor() => _applyEditorHistory(_undoHistoryCtrl.redo);

  Future<void> _loadExisting(
    DriveItem item, {
    bool forceRefresh = false,
  }) async {
    _item = item;
    _fileName = item.name;
    _loadControl.cancel();
    final control = TransferControl();
    _loadControl = control;

    setState(() {
      _loading = true;
      _loadError = null;
      _tooLarge = false;
      _loadStage = 'Loading Markdown…';
      _receivedBytes = 0;
      _totalBytes = item.size;
    });

    try {
      if (item.size > MarkdownEditorScreen.maxFileBytes) {
        final mb = (item.size / (1024 * 1024)).toStringAsFixed(1);
        if (!mounted) return;
        setState(() {
          _tooLarge = true;
          _loadError =
              'This Markdown file ($mb MB) is too large to open in-app (max 5 MB). Save it to your device to view it externally.';
          _loading = false;
        });
        return;
      }
      final controller = context.read<DriveController>();
      final file = await controller.downloadItemToCache(
        item,
        control: control,
        forceRefresh: forceRefresh,
        onProgress: (received, total, stage) {
          if (!mounted || control.isCancelled) return;
          setState(() {
            _receivedBytes = received;
            _totalBytes = total > 0 ? total : item.size;
            _loadStage = stage;
          });
        },
      );
      if (!mounted || control.isCancelled) return;
      final bytes = await file.readAsBytes();
      final text = utf8.decode(bytes, allowMalformed: true);
      if (!mounted || control.isCancelled) return;
      _suppressTextListener = true;
      _editorCtrl.value = TextEditingValue(text: text);
      _suppressTextListener = false;
      _loadedCachePath = file.path;
      setState(() {
        _dirty = false;
        _loading = false;
      });
      unawaited(
        controller.indexCachedTextNow(
          item: item,
          content: text,
          cachePath: file.path,
        ),
      );
      unawaited(_refreshLinksAndBacklinks());
      _onDriveControllerChanged();
    } on TransferCancelledException {
      // Closed while loading.
    } catch (e) {
      _suppressTextListener = false;
      if (!mounted || control.isCancelled) return;
      setState(() {
        _loadError = OfficeFileUtils.friendlyError(e, formatLabel: 'Markdown');
        _loading = false;
      });
    }
  }

  Future<bool> _save({bool saveAs = false}) async {
    if (!_canEdit || _saving) return false;
    if (!saveAs && _remoteUpdateAvailable != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'Reload the newer version before saving, or use Save As to keep your edits.',
          ),
          action: SnackBarAction(
            label: 'Reload',
            onPressed: _reloadRemoteUpdate,
          ),
        ),
      );
      return false;
    }
    var targetName = _fileName;

    if (saveAs || _item == null) {
      final stem = OfficeFileUtils.stripExtension(targetName, '.md');
      final entered = await showFerroTextInputDialog(
        context: context,
        title: saveAs ? 'Save Markdown as' : 'Save Markdown file',
        labelText: 'File name',
        initialValue: stem,
        suffixText: '.md',
        confirmLabel: 'Save',
      );
      if (entered == null || !mounted) return false;
      targetName = OfficeFileUtils.sanitizeFileName(
        entered,
        defaultStem: 'Untitled',
        extension: '.md',
      );
    }

    setState(() => _saving = true);
    try {
      final bytes = Uint8List.fromList(utf8.encode(_editorCtrl.text));
      final controller = context.read<DriveController>();
      final saved = await controller.saveDocumentBytes(
        fileName: targetName,
        bytes: bytes,
        mimeType: 'text/markdown',
        existingItem: saveAs ? null : _item,
      );
      if (!mounted) return false;
      if (saved == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(controller.error ?? 'Failed to save Markdown file.'),
          ),
        );
        return false;
      }
      setState(() {
        _item = saved;
        _fileName = saved.name;
        _dirty = false;
        _remoteUpdateAvailable = null;
      });
      unawaited(
        controller.indexCachedTextNow(
          item: saved,
          content: _editorCtrl.text,
          cachePath: _loadedCachePath ?? saved.id,
        ),
      );
      unawaited(_refreshLinksAndBacklinks());
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Saved "${saved.name}"')));
      return true;
    } catch (e) {
      if (!mounted) return false;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Save failed: $e')));
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<bool> _confirmLeaveIfDirty() async {
    if (!_dirty || !_canEdit) return true;
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Unsaved changes'),
        content: Text('Save changes to "$_fileName" before closing?'),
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
    if (choice == 'save') return _save();
    return false;
  }

  void _wrapSelection(
    String prefix,
    String suffix, {
    String placeholder = '',
    bool toggle = true,
  }) {
    final value = _editorCtrl.value;
    final sel = value.selection;
    final text = value.text;
    if (!sel.isValid) {
      final insert = '$prefix$placeholder$suffix';
      _editorCtrl.value = TextEditingValue(
        text: '$text$insert',
        selection: TextSelection(
          baseOffset: text.length + prefix.length,
          extentOffset: text.length + prefix.length + placeholder.length,
        ),
      );
      _editorFocus.requestFocus();
      return;
    }

    // Toggle off if the selection itself is already wrapped.
    final selected = sel.textInside(text);
    if (toggle &&
        suffix.isNotEmpty &&
        selected.length >= prefix.length + suffix.length &&
        selected.startsWith(prefix) &&
        selected.endsWith(suffix)) {
      final unwrapped = selected.substring(
        prefix.length,
        selected.length - suffix.length,
      );
      final nextText = text.replaceRange(sel.start, sel.end, unwrapped);
      _editorCtrl.value = TextEditingValue(
        text: nextText,
        selection: TextSelection(
          baseOffset: sel.start,
          extentOffset: sel.start + unwrapped.length,
        ),
      );
      _editorFocus.requestFocus();
      return;
    }

    // Toggle off if the exact delimiters sit immediately outside the selection.
    if (toggle &&
        suffix.isNotEmpty &&
        sel.start >= prefix.length &&
        sel.end + suffix.length <= text.length &&
        text.substring(sel.start - prefix.length, sel.start) == prefix &&
        text.substring(sel.end, sel.end + suffix.length) == suffix) {
      final nextText = text.replaceRange(
        sel.start - prefix.length,
        sel.end + suffix.length,
        selected,
      );
      _editorCtrl.value = TextEditingValue(
        text: nextText,
        selection: TextSelection(
          baseOffset: sel.start - prefix.length,
          extentOffset: sel.end - prefix.length,
        ),
      );
      _editorFocus.requestFocus();
      return;
    }

    final inner = selected.isEmpty ? placeholder : selected;
    final replacement = '$prefix$inner$suffix';
    final nextText = text.replaceRange(sel.start, sel.end, replacement);
    _editorCtrl.value = TextEditingValue(
      text: nextText,
      selection: TextSelection(
        baseOffset: sel.start + prefix.length,
        extentOffset: sel.start + prefix.length + inner.length,
      ),
    );
    _editorFocus.requestFocus();
  }

  void _insertLink() {
    final value = _editorCtrl.value;
    final sel = value.selection;
    final text = value.text;
    if (!sel.isValid) {
      _wrapSelection('[', '](https://)', placeholder: 'link text', toggle: false);
      return;
    }
    final selected = sel.textInside(text).trim();
    if (selected.startsWith('http://') || selected.startsWith('https://')) {
      final replacement = '[link]($selected)';
      final nextText = text.replaceRange(sel.start, sel.end, replacement);
      _editorCtrl.value = TextEditingValue(
        text: nextText,
        selection: TextSelection(
          baseOffset: sel.start + 1,
          extentOffset: sel.start + 5,
        ),
      );
      _editorFocus.requestFocus();
      return;
    }
    _wrapSelection('[', '](https://)', placeholder: 'link text', toggle: false);
  }

  (int start, int end) _currentLineBounds(String text, TextSelection sel) {
    final safeStart = sel.isValid ? sel.start.clamp(0, text.length) : text.length;
    final safeEnd = sel.isValid ? sel.end.clamp(0, text.length) : text.length;
    final lineStart = safeStart == 0 ? 0 : text.lastIndexOf('\n', safeStart - 1) + 1;
    var lineEnd = text.indexOf('\n', safeEnd);
    if (lineEnd == -1) lineEnd = text.length;
    return (lineStart, lineEnd);
  }

  void _setHeadingLevel(int level) {
    final value = _editorCtrl.value;
    final text = value.text;
    final (lineStart, lineEnd) = _currentLineBounds(text, value.selection);
    final line = text.substring(lineStart, lineEnd);
    final headingMatch = RegExp(r'^(#{1,6})\s+').firstMatch(line);
    final targetPrefix = '${'#' * level} ';
    final String updatedLine;
    if (headingMatch != null && headingMatch.group(1)!.length == level) {
      updatedLine = line.substring(headingMatch.end);
    } else if (headingMatch != null) {
      updatedLine = '$targetPrefix${line.substring(headingMatch.end)}';
    } else {
      updatedLine = '$targetPrefix$line';
    }
    final nextText = text.replaceRange(lineStart, lineEnd, updatedLine);
    final delta = updatedLine.length - line.length;
    final base = (value.selection.start + delta).clamp(lineStart, nextText.length);
    final extent = (value.selection.end + delta).clamp(lineStart, nextText.length);
    _editorCtrl.value = TextEditingValue(
      text: nextText,
      selection: TextSelection(baseOffset: base, extentOffset: extent),
    );
    _editorFocus.requestFocus();
  }

  void _toggleLinePrefix(String prefix, {String placeholder = ''}) {
    final value = _editorCtrl.value;
    final text = value.text;
    final (blockStart, blockEnd) = _currentLineBounds(text, value.selection);
    final lines = text.substring(blockStart, blockEnd).split('\n');
    final allHavePrefix =
        lines.isNotEmpty && lines.every((l) => l.startsWith(prefix));
    final updatedLines = lines.map((line) {
      if (allHavePrefix) {
        return line.substring(prefix.length);
      }
      if (line.isEmpty && lines.length == 1 && placeholder.isNotEmpty) {
        return '$prefix$placeholder';
      }
      return '$prefix$line';
    }).toList();
    final replacement = updatedLines.join('\n');
    final nextText = text.replaceRange(blockStart, blockEnd, replacement);
    final cursorOffset = (lines.length == 1 &&
            !allHavePrefix &&
            lines.first.isEmpty &&
            placeholder.isNotEmpty)
        ? TextSelection(
            baseOffset: blockStart + prefix.length,
            extentOffset: blockStart + replacement.length,
          )
        : TextSelection(
            baseOffset: blockStart,
            extentOffset: blockStart + replacement.length,
          );
    _editorCtrl.value = TextEditingValue(text: nextText, selection: cursorOffset);
    _editorFocus.requestFocus();
  }

  void _toggleNumberedList() {
    final value = _editorCtrl.value;
    final text = value.text;
    final (blockStart, blockEnd) = _currentLineBounds(text, value.selection);
    final lines = text.substring(blockStart, blockEnd).split('\n');
    final pattern = RegExp(r'^\d+\.\s+');
    final allNumbered =
        lines.isNotEmpty && lines.every((l) => pattern.hasMatch(l));
    final updatedLines = <String>[];
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (allNumbered) {
        updatedLines.add(line.replaceFirst(pattern, ''));
      } else {
        final stripped = line.replaceFirst(pattern, '');
        updatedLines.add('${i + 1}. $stripped');
      }
    }
    final replacement = updatedLines.join('\n');
    final nextText = text.replaceRange(blockStart, blockEnd, replacement);
    _editorCtrl.value = TextEditingValue(
      text: nextText,
      selection: TextSelection(
        baseOffset: blockStart,
        extentOffset: blockStart + replacement.length,
      ),
    );
    _editorFocus.requestFocus();
  }

  void _toggleTaskLine() {
    final value = _editorCtrl.value;
    final text = value.text;
    final (blockStart, blockEnd) = _currentLineBounds(text, value.selection);
    final lines = text.substring(blockStart, blockEnd).split('\n');
    final pattern = RegExp(r'^-\s+\[[ xX]\]\s+');
    final allTasks =
        lines.isNotEmpty && lines.every((l) => pattern.hasMatch(l));
    final updatedLines = lines.map((line) {
      if (allTasks) return line.replaceFirst(pattern, '');
      return '- [ ] ${line.replaceFirst(RegExp(r'^[-*+]\s+'), '')}';
    }).toList();
    final replacement = updatedLines.join('\n');
    final nextText = text.replaceRange(blockStart, blockEnd, replacement);
    _editorCtrl.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(
        offset: blockStart + replacement.length,
      ),
    );
    _editorFocus.requestFocus();
  }

  void _toggleTaskDoneOrNewline() {
    final value = _editorCtrl.value;
    final text = value.text;
    final (lineStart, lineEnd) = _currentLineBounds(text, value.selection);
    final line = text.substring(lineStart, lineEnd);
    final unchecked = RegExp(r'^(\s*[-*+]\s+)\[ \]');
    final checked = RegExp(r'^(\s*[-*+]\s+)\[[xX]\]');
    if (unchecked.hasMatch(line)) {
      final updated = line.replaceFirstMapped(unchecked, (m) => '${m.group(1)}[x]');
      _editorCtrl.value = TextEditingValue(
        text: text.replaceRange(lineStart, lineEnd, updated),
        selection: value.selection,
      );
      return;
    }
    if (checked.hasMatch(line)) {
      final updated = line.replaceFirstMapped(checked, (m) => '${m.group(1)}[ ]');
      _editorCtrl.value = TextEditingValue(
        text: text.replaceRange(lineStart, lineEnd, updated),
        selection: value.selection,
      );
      return;
    }
    final nextText = text.replaceRange(lineEnd, lineEnd, '\n');
    _editorCtrl.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: lineEnd + 1),
    );
  }

  void _insertHorizontalRule() {
    final value = _editorCtrl.value;
    final text = value.text;
    final (lineStart, lineEnd) = _currentLineBounds(text, value.selection);
    final line = text.substring(lineStart, lineEnd);
    final insert = line.trim().isEmpty ? '---\n' : '\n\n---\n\n';
    final pos = line.trim().isEmpty ? lineStart : lineEnd;
    final nextText = text.replaceRange(pos, lineEnd, insert);
    _editorCtrl.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: pos + insert.length),
    );
    _editorFocus.requestFocus();
  }

  void _duplicateCurrentLine() {
    final value = _editorCtrl.value;
    final text = value.text;
    final (lineStart, lineEnd) = _currentLineBounds(text, value.selection);
    final block = text.substring(lineStart, lineEnd);
    final insertion = '\n$block';
    final nextText = text.replaceRange(lineEnd, lineEnd, insertion);
    final delta = insertion.length;
    _editorCtrl.value = TextEditingValue(
      text: nextText,
      selection: TextSelection(
        baseOffset: (value.selection.start + delta).clamp(0, nextText.length),
        extentOffset: (value.selection.end + delta).clamp(0, nextText.length),
      ),
    );
  }

  void _indentLines({required bool indent}) {
    const unit = '  ';
    final value = _editorCtrl.value;
    final text = value.text;
    final sel = value.selection;
    final (blockStart, blockEnd) = _currentLineBounds(text, sel);
    final lines = text.substring(blockStart, blockEnd).split('\n');
    var totalDelta = 0;
    var firstDelta = 0;
    final updated = <String>[];
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (indent) {
        updated.add('$unit$line');
        totalDelta += unit.length;
        if (i == 0) firstDelta = unit.length;
      } else {
        var removed = 0;
        if (line.startsWith(unit)) {
          removed = unit.length;
        } else if (line.startsWith('\t') || line.startsWith(' ')) {
          removed = 1;
        }
        updated.add(line.substring(removed));
        totalDelta -= removed;
        if (i == 0) firstDelta = -removed;
      }
    }
    final replacement = updated.join('\n');
    final nextText = text.replaceRange(blockStart, blockEnd, replacement);
    final nextBase = (sel.start + firstDelta).clamp(blockStart, nextText.length);
    final nextExtent = (sel.end + totalDelta).clamp(blockStart, nextText.length);
    _editorCtrl.value = TextEditingValue(
      text: nextText,
      selection: sel.isCollapsed
          ? TextSelection.collapsed(offset: nextBase)
          : TextSelection(baseOffset: nextBase, extentOffset: nextExtent),
    );
  }

  KeyEventResult _handleEditorKeyEvent(FocusNode node, KeyEvent event) {
    if (!_canEdit || event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.tab &&
        !HardwareKeyboard.instance.isControlPressed &&
        !HardwareKeyboard.instance.isMetaPressed &&
        !HardwareKeyboard.instance.isAltPressed) {
      _indentLines(indent: !HardwareKeyboard.instance.isShiftPressed);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _launchLink(String? href) async {
    if (href == null || href.trim().isEmpty) return;
    final trimmed = href.trim();
    if (trimmed.startsWith('ferrogram-wiki:')) {
      final rawTarget = Uri.decodeComponent(
        trimmed.substring('ferrogram-wiki:'.length),
      );
      await _openWikiLink(rawTarget);
      return;
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !{'http', 'https', 'mailto'}.contains(uri.scheme)) {
      return;
    }
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  Future<void> _refreshLinksAndBacklinks() async {
    try {
      final notes = await _driveController.listAllMarkdownNotes();
      final current = _item;
      final backlinks = current == null
          ? const <({DriveItem item, String excerpt})>[]
          : await _driveController.findMarkdownBacklinks(current);
      if (!mounted) return;
      setState(() {
        _allNotes = notes;
        _backlinks = backlinks;
      });
    } catch (_) {}
  }

  Future<void> _openWikiLink(String rawInner) async {
    final parsed = MarkdownLinks.parseInner(rawInner);
    if (parsed == null) return;
    if (_allNotes.isEmpty) {
      await _refreshLinksAndBacklinks();
      if (!mounted) return;
    }
    final match = MarkdownLinks.resolveNote(
      parsed.target,
      _allNotes,
      currentParentId: _item?.parentId,
    );
    if (match != null) {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => MarkdownEditorScreen(
            existingItem: match,
            onDownload: widget.onDownload,
          ),
        ),
      );
      if (mounted) unawaited(_refreshLinksAndBacklinks());
      return;
    }

    if (!_canEdit) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Note "${parsed.target}" was not found.')),
      );
      return;
    }

    final newName = MarkdownLinks.normalizeNewNoteName(parsed.target);
    final create = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Create linked note?'),
        content: Text('"$newName" does not exist yet. Create it now?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Create'),
          ),
        ],
      ),
    );
    if (create != true || !mounted) return;

    final stem = MarkdownLinks.stemOfNote(newName);
    final initial = Uint8List.fromList(utf8.encode('# $stem\n\n'));
    final created = await _driveController.saveDocumentBytes(
      fileName: newName,
      bytes: initial,
      mimeType: 'text/markdown',
      parentId: _item?.parentId,
      useCurrentFolder: _item?.parentId == null,
    );
    if (created == null || !mounted) return;
    unawaited(_refreshLinksAndBacklinks());
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MarkdownEditorScreen(
          existingItem: created,
          onDownload: widget.onDownload,
        ),
      ),
    );
    if (mounted) unawaited(_refreshLinksAndBacklinks());
  }

  Future<void> _insertWikiLinkPicker() async {
    await _refreshLinksAndBacklinks();
    if (!mounted) return;
    final notes = _allNotes
        .where((n) => n.id != _item?.id)
        .toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    final filterCtrl = TextEditingController();
    final selected = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final q = filterCtrl.text.trim().toLowerCase();
          final filtered = q.isEmpty
              ? notes
              : notes
                    .where((n) => n.name.toLowerCase().contains(q))
                    .toList();
          return AlertDialog(
            title: const Text('Insert wikilink'),
            content: SizedBox(
              width: 380,
              height: 320,
              child: Column(
                children: [
                  TextField(
                    controller: filterCtrl,
                    autofocus: true,
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search_rounded),
                      hintText: 'Search notes or type a new name…',
                    ),
                    onChanged: (_) => setDialogState(() {}),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: ListView(
                      children: [
                        for (final note in filtered)
                          ListTile(
                            dense: true,
                            leading: const Icon(Icons.description_outlined),
                            title: Text(MarkdownLinks.stemOfNote(note.name)),
                            subtitle: Text(note.name),
                            onTap: () => Navigator.pop(
                              ctx,
                              MarkdownLinks.stemOfNote(note.name),
                            ),
                          ),
                        if (q.isNotEmpty)
                          ListTile(
                            dense: true,
                            leading: const Icon(Icons.add_link_rounded),
                            title: Text('Link new note "${filterCtrl.text.trim()}"'),
                            onTap: () =>
                                Navigator.pop(ctx, filterCtrl.text.trim()),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
            ],
          );
        },
      ),
    );
    filterCtrl.dispose();
    if (selected == null || selected.trim().isEmpty || !mounted) return;
    _insertTextAtCursor('[[${selected.trim()}]]');
  }

  void _insertTextAtCursor(String snippet) {
    final value = _editorCtrl.value;
    final sel = value.selection;
    final start = sel.isValid ? sel.start : value.text.length;
    final end = sel.isValid ? sel.end : value.text.length;
    final nextText = value.text.replaceRange(start, end, snippet);
    _editorCtrl.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: start + snippet.length),
    );
    _editorFocus.requestFocus();
  }

  Future<void> _handleSmartPaste() async {
    if (!_canEdit || !_isEditorFocused) return;
    final img = await ClipboardImageService.readImage();
    if (img != null && mounted) {
      await _uploadAndInsertImageBytes(
        bytes: img.bytes,
        extension: img.extension,
        mimeType: img.mimeType,
        altLabel: 'pasted image',
      );
      return;
    }
    // Fall back cleanly to standard plain-text paste.
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text != null && text.isNotEmpty && mounted) {
      _insertTextAtCursor(text);
    }
  }

  Future<void> _pickAndInsertImageFromDevice() async {
    final picked = await FilePicker.pickFiles(type: FileType.image);
    if (picked.isEmpty || !mounted) return;
    final filePath = picked.first.path;
    if (filePath == null || filePath.isEmpty) return;
    final file = File(filePath);
    if (!await file.exists()) return;
    final bytes = await file.readAsBytes();
    final ext = p.extension(filePath).replaceFirst('.', '').toLowerCase();
    final safeExt = ext.isEmpty ? 'png' : ext;
    final mime = switch (safeExt) {
      'jpg' || 'jpeg' => 'image/jpeg',
      'webp' => 'image/webp',
      'gif' => 'image/gif',
      _ => 'image/png',
    };
    await _uploadAndInsertImageBytes(
      bytes: bytes,
      extension: safeExt,
      mimeType: mime,
      altLabel: p.basenameWithoutExtension(filePath),
    );
  }

  Future<void> _uploadAndInsertImageBytes({
    required Uint8List bytes,
    required String extension,
    required String mimeType,
    required String altLabel,
  }) async {
    if (_uploadingImage) return;
    setState(() => _uploadingImage = true);
    try {
      final now = DateTime.now();
      String two(int n) => n.toString().padLeft(2, '0');
      final stamp =
          '${now.year}${two(now.month)}${two(now.day)}-${two(now.hour)}${two(now.minute)}${two(now.second)}';
      final fileName = 'image-$stamp.$extension';
      final saved = await _driveController.saveDocumentBytes(
        fileName: fileName,
        bytes: bytes,
        mimeType: mimeType,
        parentId: _item?.parentId,
        useCurrentFolder: _item?.parentId == null,
      );
      if (saved == null || !mounted) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                _driveController.error ?? 'Could not upload image.',
              ),
            ),
          );
        }
        return;
      }
      // Cache locally for instant preview rendering.
      try {
        final tempDir = await getTemporaryDirectory();
        final cacheDir = Directory(p.join(tempDir.path, 'ferrogram_media_cache'));
        await cacheDir.create(recursive: true);
        final cachedFile = File(p.join(cacheDir.path, '${saved.id}_${saved.name}'));
        await cachedFile.writeAsBytes(bytes, flush: true);
        _localPreviewImages[saved.id] = cachedFile;
      } catch (_) {}

      if (!mounted) return;
      final cleanAlt = altLabel.replaceAll(RegExp(r'[\[\]]'), '').trim();
      _insertTextAtCursor(
        '![${cleanAlt.isEmpty ? 'image' : cleanAlt}](ferrogram://item/${saved.id})',
      );
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Inserted "$fileName"')),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Image insert failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _uploadingImage = false);
    }
  }

  void _openBacklinksSheet() {
    unawaited(_refreshLinksAndBacklinks());
    final outgoing = MarkdownLinks.extractOutgoingLinks(_editorCtrl.text);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: DraggableScrollableSheet(
          initialChildSize: 0.52,
          minChildSize: 0.3,
          maxChildSize: 0.85,
          expand: false,
          builder: (ctx, scrollCtrl) {
            final theme = Theme.of(ctx);
            return ListView(
              controller: scrollCtrl,
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
              children: [
                Row(
                  children: [
                    Text(
                      'Links & Backlinks',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    if (_canEdit)
                      TextButton.icon(
                        onPressed: () {
                          Navigator.pop(ctx);
                          _insertWikiLinkPicker();
                        },
                        icon: const Icon(Icons.add_link_rounded, size: 18),
                        label: const Text('Insert link'),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  'BACKLINKS (${_backlinks.length})',
                  style: theme.textTheme.labelSmall?.copyWith(
                    letterSpacing: 1.0,
                    fontWeight: FontWeight.w700,
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.55),
                  ),
                ),
                const SizedBox(height: 6),
                if (_backlinks.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      'No cached notes link to "${MarkdownLinks.stemOfNote(_fileName)}" yet.',
                      style: theme.textTheme.bodySmall,
                    ),
                  )
                else
                  for (final hit in _backlinks)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.call_received_rounded, size: 18),
                      title: Text(MarkdownLinks.stemOfNote(hit.item.name)),
                      subtitle: Text(
                        hit.excerpt,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () {
                        Navigator.pop(ctx);
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => MarkdownEditorScreen(
                              existingItem: hit.item,
                              onDownload: widget.onDownload,
                            ),
                          ),
                        );
                      },
                    ),
                const Divider(height: 28),
                Text(
                  'OUTGOING WIKILINKS (${outgoing.length})',
                  style: theme.textTheme.labelSmall?.copyWith(
                    letterSpacing: 1.0,
                    fontWeight: FontWeight.w700,
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.55),
                  ),
                ),
                const SizedBox(height: 6),
                if (outgoing.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      'Use [[Note Name]] to link to other Markdown files in your Drive.',
                      style: theme.textTheme.bodySmall,
                    ),
                  )
                else
                  for (final link in outgoing)
                    Builder(
                      builder: (_) {
                        final resolved = MarkdownLinks.resolveNote(
                          link.target,
                          _allNotes,
                          currentParentId: _item?.parentId,
                        );
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            resolved != null
                                ? Icons.call_made_rounded
                                : Icons.add_circle_outline_rounded,
                            size: 18,
                            color: resolved != null
                                ? theme.colorScheme.primary
                                : theme.colorScheme.onSurface.withValues(
                                    alpha: 0.5,
                                  ),
                          ),
                          title: Text(link.displayLabel),
                          subtitle: Text(
                            resolved != null ? resolved.name : 'Not created yet',
                          ),
                          onTap: () {
                            Navigator.pop(ctx);
                            _openWikiLink(link.raw);
                          },
                        );
                      },
                    ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildToolbar(ThemeData theme, MarkdownSurfacePalette palette) {
    final mod = _modLabel;
    return Material(
      color: palette.toolbarBackground,
      child: Container(
        height: 44,
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: palette.border)),
        ),
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          children: [
            _toolBtn(
              Icons.title_rounded,
              'Heading ($mod+1–6)',
              () => _setHeadingLevel(2),
              color: palette.ink,
            ),
            _toolBtn(
              Icons.format_bold_rounded,
              'Bold ($mod+B)',
              () => _wrapSelection('**', '**', placeholder: 'bold'),
              color: palette.ink,
            ),
            _toolBtn(
              Icons.format_italic_rounded,
              'Italic ($mod+I)',
              () => _wrapSelection('*', '*', placeholder: 'italic'),
              color: palette.ink,
            ),
            _toolBtn(
              Icons.format_strikethrough_rounded,
              'Strikethrough ($mod+Shift+X)',
              () => _wrapSelection('~~', '~~', placeholder: 'text'),
              color: palette.ink,
            ),
            _toolBtn(
              Icons.code_rounded,
              'Inline code ($mod+E)',
              () => _wrapSelection('`', '`', placeholder: 'code'),
              color: palette.ink,
            ),
            _toolBtn(
              Icons.data_object_rounded,
              'Code block ($mod+Shift+C)',
              () => _wrapSelection('```\n', '\n```', placeholder: 'code'),
              color: palette.ink,
            ),
            _toolBtn(
              Icons.link_rounded,
              'Link ($mod+K)',
              _insertLink,
              color: palette.ink,
            ),
            _toolBtn(
              Icons.hub_outlined,
              'Insert wikilink ([[note]])',
              _insertWikiLinkPicker,
              color: palette.ink,
            ),
            PopupMenuButton<String>(
              tooltip: 'Insert or paste image',
              icon: _uploadingImage
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(
                      Icons.image_outlined,
                      size: 20,
                      color: palette.ink.withValues(alpha: 0.85),
                    ),
              onSelected: (choice) {
                if (choice == 'paste') _handleSmartPaste();
                if (choice == 'device') _pickAndInsertImageFromDevice();
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'paste',
                  child: Row(
                    children: [
                      const Icon(Icons.content_paste_rounded, size: 18),
                      const SizedBox(width: 10),
                      Text('Paste image ($mod+V)'),
                    ],
                  ),
                ),
                const PopupMenuItem(
                  value: 'device',
                  child: Row(
                    children: [
                      Icon(Icons.photo_library_outlined, size: 18),
                      SizedBox(width: 10),
                      Text('Pick image from device…'),
                    ],
                  ),
                ),
              ],
            ),
            _toolBtn(
              Icons.format_quote_rounded,
              'Quote ($mod+Shift+Q)',
              () => _toggleLinePrefix('> ', placeholder: 'quote'),
              color: palette.ink,
            ),
            _toolBtn(
              Icons.format_list_bulleted_rounded,
              'Bullet list ($mod+Shift+L)',
              () => _toggleLinePrefix('- ', placeholder: 'item'),
              color: palette.ink,
            ),
            _toolBtn(
              Icons.format_list_numbered_rounded,
              'Numbered list ($mod+Shift+7)',
              _toggleNumberedList,
              color: palette.ink,
            ),
            _toolBtn(
              Icons.check_box_outlined,
              'Task item ($mod+Shift+9)',
              _toggleTaskLine,
              color: palette.ink,
            ),
            _toolBtn(
              Icons.horizontal_rule_rounded,
              'Horizontal rule ($mod+Shift+H)',
              _insertHorizontalRule,
              color: palette.ink,
            ),
          ],
        ),
      ),
    );
  }

  Widget _toolBtn(
    IconData icon,
    String tooltip,
    VoidCallback onPressed, {
    Color? color,
  }) {
    return IconButton(
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      icon: Icon(icon, size: 20, color: color?.withValues(alpha: 0.85)),
      onPressed: onPressed,
    );
  }

  Widget _buildImagePlaceholder(
    ThemeData theme,
    MarkdownSurfacePalette palette,
    String? alt,
  ) {
    final label = (alt != null && alt.trim().isNotEmpty) ? alt.trim() : 'Image';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: palette.codeBackground,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: palette.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.broken_image_outlined,
            size: 16,
            color: palette.mutedInk,
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: palette.mutedInk,
              ),
            ),
          ),
        ],
      ),
    );
  }

  EdgeInsets _readingPadding(
    double availableWidth, {
    required bool isSplit,
    double top = 28,
    double bottom = 56,
  }) {
    final maxWidth = isSplit
        ? (_readingPrefs.readingWidth == MarkdownReadingWidth.narrow
              ? 620.0
              : null)
        : _readingPrefs.readingWidth.maxWidth;
    final horizontal = (maxWidth != null && availableWidth > maxWidth + 48)
        ? (availableWidth - maxWidth) / 2
        : 24.0;
    return EdgeInsets.fromLTRB(horizontal, top, horizontal, bottom);
  }

  Widget _buildPreviewPane(
    ThemeData theme,
    MarkdownSurfacePalette palette, {
    bool syncScroll = false,
  }) {
    final rawText = _editorCtrl.text;
    final lineHeightPx = _readingPrefs.fontSize * _readingPrefs.lineHeight;
    final baseStyle = _readingPrefs.applyTypography(color: palette.ink);
    final codeInlineStyle = _readingPrefs.codeTextStyle(
      color: palette.codeInk,
      backgroundColor: palette.codeBackground,
    );

    Widget wrapSurface(Widget child) => MarkdownPaperBackground(
      palette: palette,
      texture: _readingPrefs.paperTexture,
      lineHeightPx: lineHeightPx,
      child: child,
    );

    if (rawText.trim().isEmpty) {
      return wrapSurface(
        LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            controller: syncScroll ? _previewScrollCtrl : null,
            padding: _readingPadding(constraints.maxWidth, isSplit: syncScroll),
            child: Align(
              alignment: Alignment.topLeft,
              child: Text(
                'Empty Markdown file.',
                style: baseStyle.copyWith(
                  color: palette.mutedInk,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
          ),
        ),
      );
    }

    // Pre-validate parsing so unusual syntax can fall back cleanly to raw text
    // instead of leaving the viewer unusable.
    try {
      md.Document(
        extensionSet: md.ExtensionSet.gitHubFlavored,
        inlineSyntaxes: [_WikiLinkInlineSyntax()],
      ).parseLines(const LineSplitter().convert(rawText));
    } catch (_) {
      return wrapSurface(
        LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            controller: syncScroll ? _previewScrollCtrl : null,
            padding: _readingPadding(constraints.maxWidth, isSplit: syncScroll),
            child: SelectableText(
              rawText,
              style: _readingPrefs.codeTextStyle(
                color: palette.ink,
                scale: 0.96,
              ),
            ),
          ),
        ),
      );
    }

    TextStyle headingStyle(double scale, FontWeight weight) =>
        _readingPrefs.applyTypography(
          color: palette.ink,
          fontWeight: weight,
          scale: scale,
          heightOverride: 1.3,
        );

    return wrapSurface(
      Theme(
        data: theme.copyWith(
          textSelectionTheme: TextSelectionThemeData(
            selectionColor: palette.selectionColor,
            cursorColor: palette.accent,
          ),
          checkboxTheme: CheckboxThemeData(
            fillColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.selected)
                  ? palette.accent
                  : Colors.transparent,
            ),
            side: BorderSide(color: palette.mutedInk, width: 1.4),
          ),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final padding = _readingPadding(
              constraints.maxWidth,
              isSplit: syncScroll,
            );
            return Markdown(
              data: rawText,
              controller: syncScroll ? _previewScrollCtrl : null,
              selectable: true,
              extensionSet: md.ExtensionSet.gitHubFlavored,
              inlineSyntaxes: [_WikiLinkInlineSyntax()],
              builders: {
                'pre': _MarkdownCodeBlockBuilder(
                  palette: palette,
                  fontSize: _readingPrefs.fontSize * 0.9,
                  lineHeight: (_readingPrefs.lineHeight - 0.05).clamp(1.3, 2.0),
                ),
              },
              onTapLink: (_, href, _) => _launchLink(href),
              imageBuilder: (uri, title, alt) {
                if (uri.scheme == 'http' || uri.scheme == 'https') {
                  return ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.network(
                      uri.toString(),
                      errorBuilder: (_, _, _) =>
                          _buildImagePlaceholder(theme, palette, alt),
                    ),
                  );
                }
                if (uri.scheme == 'data' && uri.data != null) {
                  try {
                    return ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.memory(
                        uri.data!.contentAsBytes(),
                        errorBuilder: (_, _, _) =>
                            _buildImagePlaceholder(theme, palette, alt),
                      ),
                    );
                  } catch (_) {
                    return _buildImagePlaceholder(theme, palette, alt);
                  }
                }
                if (uri.scheme == 'ferrogram' && uri.host == 'item') {
                  final itemId = uri.pathSegments.isNotEmpty
                      ? uri.pathSegments.first
                      : '';
                  if (itemId.isNotEmpty) {
                    return _DriveMarkdownImage(
                      itemId: itemId,
                      localFile: _localPreviewImages[itemId],
                      controller: _driveController,
                      placeholder: _buildImagePlaceholder(theme, palette, alt),
                    );
                  }
                }
                return _buildImagePlaceholder(theme, palette, alt);
              },
              padding: padding,
              styleSheet: MarkdownStyleSheet(
                p: baseStyle,
                pPadding: EdgeInsets.only(bottom: _readingPrefs.fontSize * 0.55),
                a: baseStyle.copyWith(
                  color: palette.linkColor,
                  decoration: TextDecoration.underline,
                  decorationColor: palette.linkColor.withValues(alpha: 0.65),
                ),
                strong: baseStyle.copyWith(fontWeight: FontWeight.w700),
                em: baseStyle.copyWith(fontStyle: FontStyle.italic),
                del: baseStyle.copyWith(
                  color: palette.mutedInk,
                  decoration: TextDecoration.lineThrough,
                ),
                h1: headingStyle(1.85, FontWeight.w800),
                h1Padding: const EdgeInsets.only(top: 14, bottom: 10),
                h2: headingStyle(1.5, FontWeight.w700),
                h2Padding: const EdgeInsets.only(top: 22, bottom: 8),
                h3: headingStyle(1.25, FontWeight.w700),
                h3Padding: const EdgeInsets.only(top: 18, bottom: 6),
                h4: headingStyle(1.1, FontWeight.w700),
                h4Padding: const EdgeInsets.only(top: 14, bottom: 4),
                h5: headingStyle(1.0, FontWeight.w700),
                h5Padding: const EdgeInsets.only(top: 12, bottom: 4),
                h6: headingStyle(0.92, FontWeight.w700).copyWith(
                  color: palette.mutedInk,
                ),
                h6Padding: const EdgeInsets.only(top: 10, bottom: 4),
                listBullet: baseStyle.copyWith(color: palette.accent),
                listIndent: 26,
                blockSpacing: _readingPrefs.fontSize * 0.72,
                code: codeInlineStyle,
                codeblockPadding: EdgeInsets.zero,
                codeblockDecoration: BoxDecoration(
                  color: palette.codeBackground,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: palette.codeBorder),
                ),
                blockquote: baseStyle.copyWith(
                  color: palette.mutedInk,
                  fontStyle: FontStyle.italic,
                ),
                blockquotePadding: const EdgeInsets.fromLTRB(16, 10, 14, 10),
                blockquoteDecoration: BoxDecoration(
                  color: palette.quoteBackground,
                  borderRadius: const BorderRadius.horizontal(
                    right: Radius.circular(8),
                  ),
                  border: Border(
                    left: BorderSide(color: palette.quoteBorder, width: 3.5),
                  ),
                ),
                horizontalRuleDecoration: BoxDecoration(
                  border: Border(
                    top: BorderSide(color: palette.border, width: 1.5),
                  ),
                ),
                tableHead: baseStyle.copyWith(fontWeight: FontWeight.w700),
                tableBody: baseStyle,
                tableBorder: TableBorder.all(
                  color: palette.border,
                  width: 1,
                ),
                tableHeadAlign: TextAlign.left,
                tableCellsPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                tableCellsDecoration: BoxDecoration(
                  color: palette.background,
                ),
                checkbox: TextStyle(
                  color: palette.accent,
                  fontSize: _readingPrefs.fontSize * 1.1,
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  TextStyle _rawMarkdownBaseStyle(MarkdownSurfacePalette palette) =>
      _readingPrefs.applyTypography(color: palette.ink);

  TextSpan _buildMarkdownTextSpan(
    BuildContext context,
    String text,
    TextStyle? style,
  ) {
    final palette = MarkdownSurfacePalette.resolve(
      _readingPrefs.surfaceTheme,
      Theme.of(context),
    );
    return _highlightRawMarkdown(
      text,
      palette,
      style ?? _rawMarkdownBaseStyle(palette),
    );
  }

  TextSpan _highlightRawMarkdown(
    String source,
    MarkdownSurfacePalette palette,
    TextStyle baseStyle,
  ) {
    final markerStyle = baseStyle.copyWith(
      color: palette.syntaxMarker,
      fontWeight: FontWeight.w600,
    );
    final accentMarkerStyle = baseStyle.copyWith(
      color: palette.accent.withValues(alpha: 0.9),
      fontWeight: FontWeight.w700,
    );
    final codeStyle = _readingPrefs.codeTextStyle(
      color: palette.codeInk,
      backgroundColor: palette.codeBackground,
    );
    final codeHighlighter = _MarkdownCodeBlockBuilder(
      palette: palette,
      fontSize: _readingPrefs.fontSize * 0.9,
      lineHeight: (_readingPrefs.lineHeight - 0.05).clamp(1.3, 2.0),
    );
    final children = <InlineSpan>[];
    var inCodeFence = false;
    var fenceLanguage = '';
    final lines = source.split('\n');
    final fencePattern = RegExp(r'^\s*(`{3,}|~{3,})\s*([^\s`]*)');
    final headingPattern = RegExp(r'^( {0,3})(#{1,6})(\s+)(.*)$');
    final quotePattern = RegExp(r'^( {0,3}>\s?)(.*)$');
    final taskPattern = RegExp(r'^(\s*[-*+]\s+\[[ xX]\]\s+)(.*)$');
    final listPattern = RegExp(r'^(\s*(?:[-*+]|\d+[.)])\s+)(.*)$');
    final hrPattern = RegExp(r'^ {0,3}(?:[-*_]\s*){3,}$');
    final inlinePattern = RegExp(
      r'''(`+[^`]+`+|!?\[\[[^\[\]\n]+\]\]|\*\*[^*]+\*\*|__[^_]+__|~~[^~]+~~|\[[^\]]+\]\([^)]+\)|\*[^*]+\*|_[^_]+_)''',
    );

    for (var index = 0; index < lines.length; index++) {
      final line = lines[index];
      final fence = fencePattern.firstMatch(line);
      if (fence != null) {
        children.add(TextSpan(text: line, style: accentMarkerStyle));
        if (inCodeFence) {
          inCodeFence = false;
          fenceLanguage = '';
        } else {
          inCodeFence = true;
          final rawLanguage = fence.group(2)!.toLowerCase();
          fenceLanguage =
              _MarkdownCodeBlockBuilder._languageAliases[rawLanguage] ??
              rawLanguage;
        }
      } else if (inCodeFence) {
        final lineCodeStyle = codeStyle.copyWith(color: palette.codeInk);
        children.add(
          TextSpan(
            style: lineCodeStyle,
            children: codeHighlighter._highlightCode(
              line,
              fenceLanguage,
              lineCodeStyle,
            ),
          ),
        );
      } else if (hrPattern.hasMatch(line)) {
        children.add(TextSpan(text: line, style: markerStyle));
      } else {
        final heading = headingPattern.firstMatch(line);
        final quote = quotePattern.firstMatch(line);
        final task = taskPattern.firstMatch(line);
        final list = listPattern.firstMatch(line);
        if (heading != null) {
          final level = heading.group(2)!.length;
          final scale = switch (level) {
            1 => 1.55,
            2 => 1.35,
            3 => 1.2,
            4 => 1.1,
            5 => 1.03,
            _ => 0.98,
          };
          final headingStyle = _readingPrefs.applyTypography(
            color: level == 6 ? palette.mutedInk : palette.ink,
            scale: scale,
            heightOverride: 1.32,
            fontWeight: FontWeight.w700,
          );
          children
            ..add(TextSpan(text: heading.group(1)))
            ..add(
              TextSpan(
                text: heading.group(2),
                style: headingStyle.copyWith(
                  color: palette.accent.withValues(alpha: 0.72),
                ),
              ),
            )
            ..add(TextSpan(text: heading.group(3), style: headingStyle))
            ..add(
              TextSpan(
                style: headingStyle,
                children: _highlightInlineMarkdown(
                  heading.group(4)!,
                  inlinePattern,
                  headingStyle,
                  codeStyle,
                  palette,
                ),
              ),
            );
        } else if (quote != null) {
          children
            ..add(TextSpan(text: quote.group(1), style: accentMarkerStyle))
            ..addAll(
              _highlightInlineMarkdown(
                quote.group(2)!,
                inlinePattern,
                baseStyle.copyWith(
                  color: palette.mutedInk,
                  fontStyle: FontStyle.italic,
                ),
                codeStyle,
                palette,
              ),
            );
        } else if (task != null) {
          final isDone = task.group(1)!.toLowerCase().contains('[x]');
          children
            ..add(TextSpan(text: task.group(1), style: accentMarkerStyle))
            ..addAll(
              _highlightInlineMarkdown(
                task.group(2)!,
                inlinePattern,
                isDone
                    ? baseStyle.copyWith(
                        color: palette.mutedInk,
                        decoration: TextDecoration.lineThrough,
                      )
                    : baseStyle,
                codeStyle,
                palette,
              ),
            );
        } else if (list != null) {
          children
            ..add(TextSpan(text: list.group(1), style: accentMarkerStyle))
            ..addAll(
              _highlightInlineMarkdown(
                list.group(2)!,
                inlinePattern,
                baseStyle,
                codeStyle,
                palette,
              ),
            );
        } else {
          children.addAll(
            _highlightInlineMarkdown(
              line,
              inlinePattern,
              baseStyle,
              codeStyle,
              palette,
            ),
          );
        }
      }
      if (index < lines.length - 1) {
        children.add(const TextSpan(text: '\n'));
      }
    }

    return TextSpan(style: baseStyle, children: children);
  }

  List<InlineSpan> _highlightInlineMarkdown(
    String line,
    RegExp pattern,
    TextStyle baseStyle,
    TextStyle codeStyle,
    MarkdownSurfacePalette palette,
  ) {
    final spans = <InlineSpan>[];
    final dimMarker = baseStyle.copyWith(
      color: palette.syntaxMarker,
      fontWeight: FontWeight.w400,
      fontStyle: FontStyle.normal,
      decoration: TextDecoration.none,
    );
    var cursor = 0;
    for (final match in pattern.allMatches(line)) {
      if (match.start > cursor) {
        spans.add(
          TextSpan(
            text: line.substring(cursor, match.start),
            style: baseStyle,
          ),
        );
      }
      final token = match.group(0)!;
      if (token.startsWith('`')) {
        spans.add(TextSpan(text: token, style: codeStyle));
      } else if (token.startsWith('[[') || token.startsWith('![[')) {
        final isEmbed = token.startsWith('!');
        final inner = token.substring(isEmbed ? 3 : 2, token.length - 2);
        spans
          ..add(TextSpan(text: isEmbed ? '![[' : '[[', style: dimMarker))
          ..add(
            TextSpan(
              text: inner,
              style: baseStyle.copyWith(
                color: isEmbed ? palette.accent : palette.linkColor,
                fontWeight: FontWeight.w600,
              ),
            ),
          )
          ..add(TextSpan(text: ']]', style: dimMarker));
      } else if (token.startsWith('[')) {
        final closeBracket = token.indexOf('](');
        if (closeBracket > 0) {
          spans
            ..add(TextSpan(text: '[', style: dimMarker))
            ..add(
              TextSpan(
                text: token.substring(1, closeBracket),
                style: baseStyle.copyWith(
                  color: palette.linkColor,
                  decoration: TextDecoration.underline,
                  decorationColor: palette.linkColor.withValues(alpha: 0.6),
                ),
              ),
            )
            ..add(
              TextSpan(
                text: token.substring(closeBracket),
                style: dimMarker,
              ),
            );
        } else {
          spans.add(
            TextSpan(
              text: token,
              style: baseStyle.copyWith(
                color: palette.linkColor,
                decoration: TextDecoration.underline,
              ),
            ),
          );
        }
      } else if ((token.startsWith('**') && token.endsWith('**')) ||
          (token.startsWith('__') && token.endsWith('__'))) {
        spans
          ..add(TextSpan(text: token.substring(0, 2), style: dimMarker))
          ..add(
            TextSpan(
              text: token.substring(2, token.length - 2),
              style: baseStyle.copyWith(fontWeight: FontWeight.w700),
            ),
          )
          ..add(
            TextSpan(text: token.substring(token.length - 2), style: dimMarker),
          );
      } else if (token.startsWith('~~') && token.endsWith('~~')) {
        spans
          ..add(TextSpan(text: '~~', style: dimMarker))
          ..add(
            TextSpan(
              text: token.substring(2, token.length - 2),
              style: baseStyle.copyWith(
                color: palette.mutedInk,
                decoration: TextDecoration.lineThrough,
              ),
            ),
          )
          ..add(TextSpan(text: '~~', style: dimMarker));
      } else if ((token.startsWith('*') && token.endsWith('*')) ||
          (token.startsWith('_') && token.endsWith('_'))) {
        spans
          ..add(TextSpan(text: token.substring(0, 1), style: dimMarker))
          ..add(
            TextSpan(
              text: token.substring(1, token.length - 1),
              style: baseStyle.copyWith(fontStyle: FontStyle.italic),
            ),
          )
          ..add(
            TextSpan(text: token.substring(token.length - 1), style: dimMarker),
          );
      } else {
        spans.add(TextSpan(text: token, style: baseStyle));
      }
      cursor = match.end;
    }
    if (cursor < line.length) {
      spans.add(TextSpan(text: line.substring(cursor), style: baseStyle));
    }
    return spans;
  }

  Widget _buildEditorPane(
    ThemeData theme,
    MarkdownSurfacePalette palette, {
    bool isSplit = false,
  }) {
    final lineHeightPx = _readingPrefs.fontSize * _readingPrefs.lineHeight;
    final editorStyle = _rawMarkdownBaseStyle(palette);
    return MarkdownPaperBackground(
      palette: palette,
      texture: _readingPrefs.paperTexture,
      lineHeightPx: lineHeightPx,
      child: Theme(
        data: theme.copyWith(
          textSelectionTheme: TextSelectionThemeData(
            selectionColor: palette.selectionColor,
            cursorColor: palette.accent,
            selectionHandleColor: palette.accent,
          ),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final padding = _readingPadding(
              constraints.maxWidth,
              isSplit: isSplit,
              top: 24,
              bottom: 64,
            );
            return Focus(
              onKeyEvent: _handleEditorKeyEvent,
              child: TextField(
                controller: _editorCtrl,
                undoController: _undoHistoryCtrl,
                focusNode: _editorFocus,
                scrollController: _editorScrollCtrl,
                readOnly: !_canEdit,
                maxLines: null,
                expands: true,
                textAlignVertical: TextAlignVertical.top,
                cursorColor: palette.accent,
                style: editorStyle,
                decoration: InputDecoration(
                  filled: false,
                  hintText: 'Write Markdown here…',
                  hintStyle: editorStyle.copyWith(color: palette.mutedInk),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: padding,
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildStatusBar(MarkdownSurfacePalette palette, bool isWide) {
    final muted = palette.mutedInk;
    return Material(
      color: palette.toolbarBackground,
      child: Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: palette.border)),
        ),
        child: Row(
          children: [
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _editorCtrl,
              builder: (context, value, _) {
                final trimmed = value.text.trim();
                final words = trimmed.isEmpty
                    ? 0
                    : trimmed.split(RegExp(r'\s+')).length;
                final readMins = (words / 220).ceil();
                final label = words == 0
                    ? 'Empty'
                    : '$words ${words == 1 ? 'word' : 'words'} · ~$readMins min read';
                return Text(
                  label,
                  style: TextStyle(fontSize: 11.5, color: muted),
                );
              },
            ),
            const Spacer(),
            if (isWide) ...[
              Text(
                '${_readingPrefs.fontFamily.label} · ${_readingPrefs.surfaceTheme.label}',
                style: TextStyle(fontSize: 11.5, color: muted),
              ),
              const SizedBox(width: 8),
            ],
            IconButton(
              tooltip: 'Decrease text size ($_modLabel+-)',
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 26, height: 26),
              icon: Icon(Icons.remove_rounded, size: 15, color: muted),
              onPressed:
                  _readingPrefs.fontSize > MarkdownReadingPrefs.minFontSize
                  ? () => _adjustFontSize(-1)
                  : null,
            ),
            InkWell(
              borderRadius: BorderRadius.circular(4),
              onTap: _openReadingSheet,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Text(
                  '${_readingPrefs.fontSize.round()}px',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: muted,
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Increase text size ($_modLabel++)',
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 26, height: 26),
              icon: Icon(Icons.add_rounded, size: 15, color: muted),
              onPressed:
                  _readingPrefs.fontSize < MarkdownReadingPrefs.maxFontSize
                  ? () => _adjustFontSize(1)
                  : null,
            ),
            if (isWide) ...[
              const SizedBox(width: 4),
              IconButton(
                tooltip: 'Keyboard shortcuts ($_modLabel+/)',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 26,
                  height: 26,
                ),
                icon: Icon(Icons.keyboard_rounded, size: 15, color: muted),
                onPressed: _openShortcutsDialog,
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _runIfEditorFocused(VoidCallback action) {
    if (_canEdit && _isEditorFocused) {
      action();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = MarkdownSurfacePalette.resolve(
      _readingPrefs.surfaceTheme,
      theme,
    );
    final isWide = MediaQuery.of(context).size.width >= 820;
    final effectiveMode = (!isWide && _mode == _MarkdownViewMode.split)
        ? _MarkdownViewMode.edit
        : _mode;
    final mod = _modLabel;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final canLeave = await _confirmLeaveIfDirty();
        if (canLeave && context.mounted) {
          Navigator.of(context).pop();
        }
      },
      child: CallbackShortcuts(
        bindings: {
          if (_canEdit) ...{
            const SingleActivator(LogicalKeyboardKey.keyS, control: true): () =>
                _save(),
            const SingleActivator(LogicalKeyboardKey.keyS, meta: true): () =>
                _save(),
            const SingleActivator(
              LogicalKeyboardKey.keyS,
              control: true,
              shift: true,
            ): () => _save(saveAs: true),
            const SingleActivator(
              LogicalKeyboardKey.keyS,
              meta: true,
              shift: true,
            ): () => _save(saveAs: true),
            const SingleActivator(LogicalKeyboardKey.keyZ, control: true):
                _undoEditor,
            const SingleActivator(LogicalKeyboardKey.keyZ, meta: true):
                _undoEditor,
            const SingleActivator(
              LogicalKeyboardKey.keyZ,
              control: true,
              shift: true,
            ): _redoEditor,
            const SingleActivator(
              LogicalKeyboardKey.keyZ,
              meta: true,
              shift: true,
            ): _redoEditor,
            const SingleActivator(LogicalKeyboardKey.keyY, control: true):
                _redoEditor,
            // Formatting shortcuts (active only when editing text)
            const SingleActivator(LogicalKeyboardKey.keyB, control: true): () =>
                _runIfEditorFocused(
                  () => _wrapSelection('**', '**', placeholder: 'bold'),
                ),
            const SingleActivator(LogicalKeyboardKey.keyB, meta: true): () =>
                _runIfEditorFocused(
                  () => _wrapSelection('**', '**', placeholder: 'bold'),
                ),
            const SingleActivator(LogicalKeyboardKey.keyI, control: true): () =>
                _runIfEditorFocused(
                  () => _wrapSelection('*', '*', placeholder: 'italic'),
                ),
            const SingleActivator(LogicalKeyboardKey.keyI, meta: true): () =>
                _runIfEditorFocused(
                  () => _wrapSelection('*', '*', placeholder: 'italic'),
                ),
            const SingleActivator(
              LogicalKeyboardKey.keyX,
              control: true,
              shift: true,
            ): () => _runIfEditorFocused(
              () => _wrapSelection('~~', '~~', placeholder: 'text'),
            ),
            const SingleActivator(
              LogicalKeyboardKey.keyX,
              meta: true,
              shift: true,
            ): () => _runIfEditorFocused(
              () => _wrapSelection('~~', '~~', placeholder: 'text'),
            ),
            const SingleActivator(LogicalKeyboardKey.keyE, control: true): () =>
                _runIfEditorFocused(
                  () => _wrapSelection('`', '`', placeholder: 'code'),
                ),
            const SingleActivator(LogicalKeyboardKey.keyE, meta: true): () =>
                _runIfEditorFocused(
                  () => _wrapSelection('`', '`', placeholder: 'code'),
                ),
            const SingleActivator(
              LogicalKeyboardKey.keyC,
              control: true,
              shift: true,
            ): () => _runIfEditorFocused(
              () => _wrapSelection('```\n', '\n```', placeholder: 'code'),
            ),
            const SingleActivator(
              LogicalKeyboardKey.keyC,
              meta: true,
              shift: true,
            ): () => _runIfEditorFocused(
              () => _wrapSelection('```\n', '\n```', placeholder: 'code'),
            ),
            const SingleActivator(LogicalKeyboardKey.keyK, control: true): () =>
                _runIfEditorFocused(_insertLink),
            const SingleActivator(LogicalKeyboardKey.keyK, meta: true): () =>
                _runIfEditorFocused(_insertLink),
            const SingleActivator(LogicalKeyboardKey.keyV, control: true): () =>
                _runIfEditorFocused(_handleSmartPaste),
            const SingleActivator(LogicalKeyboardKey.keyV, meta: true): () =>
                _runIfEditorFocused(_handleSmartPaste),
            const SingleActivator(
              LogicalKeyboardKey.keyQ,
              control: true,
              shift: true,
            ): () => _runIfEditorFocused(
              () => _toggleLinePrefix('> ', placeholder: 'quote'),
            ),
            const SingleActivator(
              LogicalKeyboardKey.keyQ,
              meta: true,
              shift: true,
            ): () => _runIfEditorFocused(
              () => _toggleLinePrefix('> ', placeholder: 'quote'),
            ),
            const SingleActivator(
              LogicalKeyboardKey.keyL,
              control: true,
              shift: true,
            ): () => _runIfEditorFocused(
              () => _toggleLinePrefix('- ', placeholder: 'item'),
            ),
            const SingleActivator(
              LogicalKeyboardKey.keyL,
              meta: true,
              shift: true,
            ): () => _runIfEditorFocused(
              () => _toggleLinePrefix('- ', placeholder: 'item'),
            ),
            const SingleActivator(
              LogicalKeyboardKey.digit7,
              control: true,
              shift: true,
            ): () => _runIfEditorFocused(_toggleNumberedList),
            const SingleActivator(
              LogicalKeyboardKey.digit7,
              meta: true,
              shift: true,
            ): () => _runIfEditorFocused(_toggleNumberedList),
            const SingleActivator(
              LogicalKeyboardKey.digit9,
              control: true,
              shift: true,
            ): () => _runIfEditorFocused(_toggleTaskLine),
            const SingleActivator(
              LogicalKeyboardKey.digit9,
              meta: true,
              shift: true,
            ): () => _runIfEditorFocused(_toggleTaskLine),
            const SingleActivator(
              LogicalKeyboardKey.keyH,
              control: true,
              shift: true,
            ): () => _runIfEditorFocused(_insertHorizontalRule),
            const SingleActivator(
              LogicalKeyboardKey.keyH,
              meta: true,
              shift: true,
            ): () => _runIfEditorFocused(_insertHorizontalRule),
            const SingleActivator(LogicalKeyboardKey.keyD, control: true): () =>
                _runIfEditorFocused(_duplicateCurrentLine),
            const SingleActivator(LogicalKeyboardKey.keyD, meta: true): () =>
                _runIfEditorFocused(_duplicateCurrentLine),
            const SingleActivator(LogicalKeyboardKey.enter, control: true):
                () => _runIfEditorFocused(_toggleTaskDoneOrNewline),
            const SingleActivator(LogicalKeyboardKey.enter, meta: true): () =>
                _runIfEditorFocused(_toggleTaskDoneOrNewline),
            for (final (key, level) in [
              (LogicalKeyboardKey.digit1, 1),
              (LogicalKeyboardKey.digit2, 2),
              (LogicalKeyboardKey.digit3, 3),
              (LogicalKeyboardKey.digit4, 4),
              (LogicalKeyboardKey.digit5, 5),
              (LogicalKeyboardKey.digit6, 6),
            ]) ...{
              SingleActivator(key, control: true): () =>
                  _runIfEditorFocused(() => _setHeadingLevel(level)),
              SingleActivator(key, meta: true): () =>
                  _runIfEditorFocused(() => _setHeadingLevel(level)),
            },
            // View mode toggles
            const SingleActivator(
              LogicalKeyboardKey.keyV,
              control: true,
              shift: true,
            ): _togglePreviewEditMode,
            const SingleActivator(
              LogicalKeyboardKey.keyV,
              meta: true,
              shift: true,
            ): _togglePreviewEditMode,
            const SingleActivator(LogicalKeyboardKey.backslash, control: true):
                () => _toggleSplitMode(isWide),
            const SingleActivator(LogicalKeyboardKey.backslash, meta: true):
                () => _toggleSplitMode(isWide),
          },
          // Find & close
          const SingleActivator(LogicalKeyboardKey.keyF, control: true): () {
            setState(() => _showFindBar = true);
            _recomputeFindMatches();
          },
          const SingleActivator(LogicalKeyboardKey.keyF, meta: true): () {
            setState(() => _showFindBar = true);
            _recomputeFindMatches();
          },
          const SingleActivator(LogicalKeyboardKey.escape): () {
            if (_showFindBar) {
              setState(() => _showFindBar = false);
              if (_canEdit && _mode != _MarkdownViewMode.preview) {
                _editorFocus.requestFocus();
              } else {
                _screenFocus.requestFocus();
              }
            }
          },
          // Reading zoom & shortcuts dialog (also available in read-only mode)
          const SingleActivator(LogicalKeyboardKey.equal, control: true): () =>
              _adjustFontSize(1),
          const SingleActivator(LogicalKeyboardKey.equal, meta: true): () =>
              _adjustFontSize(1),
          const SingleActivator(
            LogicalKeyboardKey.equal,
            control: true,
            shift: true,
          ): () => _adjustFontSize(1),
          const SingleActivator(
            LogicalKeyboardKey.equal,
            meta: true,
            shift: true,
          ): () => _adjustFontSize(1),
          const SingleActivator(LogicalKeyboardKey.add, control: true): () =>
              _adjustFontSize(1),
          const SingleActivator(LogicalKeyboardKey.add, meta: true): () =>
              _adjustFontSize(1),
          const SingleActivator(LogicalKeyboardKey.numpadAdd, control: true):
              () => _adjustFontSize(1),
          const SingleActivator(LogicalKeyboardKey.numpadAdd, meta: true): () =>
              _adjustFontSize(1),
          const SingleActivator(LogicalKeyboardKey.minus, control: true): () =>
              _adjustFontSize(-1),
          const SingleActivator(LogicalKeyboardKey.minus, meta: true): () =>
              _adjustFontSize(-1),
          const SingleActivator(
            LogicalKeyboardKey.numpadSubtract,
            control: true,
          ): () => _adjustFontSize(-1),
          const SingleActivator(LogicalKeyboardKey.numpadSubtract, meta: true):
              () => _adjustFontSize(-1),
          const SingleActivator(LogicalKeyboardKey.digit0, control: true):
              _resetFontSize,
          const SingleActivator(LogicalKeyboardKey.digit0, meta: true):
              _resetFontSize,
          const SingleActivator(LogicalKeyboardKey.numpad0, control: true):
              _resetFontSize,
          const SingleActivator(LogicalKeyboardKey.numpad0, meta: true):
              _resetFontSize,
          const SingleActivator(LogicalKeyboardKey.slash, control: true):
              _openShortcutsDialog,
          const SingleActivator(LogicalKeyboardKey.slash, meta: true):
              _openShortcutsDialog,
        },
        child: Focus(
          focusNode: _screenFocus,
          autofocus: true,
          canRequestFocus: true,
          child: Scaffold(
          appBar: AppBar(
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
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _fileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  widget.readOnly
                      ? 'Markdown · Read-only'
                      : (_dirty
                            ? 'Markdown · Unsaved changes'
                            : (_item != null
                                  ? 'Markdown · ${FormatUtils.formatBytes(_item!.size)}'
                                  : 'New Markdown file')),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: _dirty
                        ? Colors.amber
                        : theme.colorScheme.onSurface.withValues(alpha: 0.6),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
            actions: [
              if (!_loading && _loadError == null)
                IconButton(
                  tooltip: 'Reading style & font',
                  onPressed: _openReadingSheet,
                  icon: const Icon(Icons.text_fields_rounded),
                ),
              if (!_loading && _loadError == null && _canEdit) ...[
                if (isWide)
                  SegmentedButton<_MarkdownViewMode>(
                    showSelectedIcon: false,
                    style: const ButtonStyle(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    segments: [
                      ButtonSegment(
                        value: _MarkdownViewMode.preview,
                        icon: const Icon(Icons.visibility_outlined, size: 18),
                        tooltip: 'Preview ($mod+Shift+V)',
                      ),
                      ButtonSegment(
                        value: _MarkdownViewMode.edit,
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        tooltip: 'Edit ($mod+Shift+V)',
                      ),
                      ButtonSegment(
                        value: _MarkdownViewMode.split,
                        icon: const Icon(
                          Icons.vertical_split_outlined,
                          size: 18,
                        ),
                        tooltip: 'Split view ($mod+\\)',
                      ),
                    ],
                    selected: {effectiveMode},
                    onSelectionChanged: (sel) {
                      if (sel.isNotEmpty) {
                        setState(() => _mode = sel.first);
                      }
                    },
                  )
                else
                  PopupMenuButton<_MarkdownViewMode>(
                    tooltip: 'Markdown view mode',
                    icon: Icon(switch (effectiveMode) {
                      _MarkdownViewMode.preview => Icons.visibility_outlined,
                      _MarkdownViewMode.edit => Icons.edit_outlined,
                      _MarkdownViewMode.split => Icons.vertical_split_outlined,
                    }),
                    onSelected: (mode) => setState(() => _mode = mode),
                    itemBuilder: (context) => [
                      for (final (mode, label, icon) in [
                        (
                          _MarkdownViewMode.preview,
                          'Preview',
                          Icons.visibility_outlined,
                        ),
                        (_MarkdownViewMode.edit, 'Edit', Icons.edit_outlined),
                      ])
                        PopupMenuItem(
                          value: mode,
                          child: Row(
                            children: [
                              Icon(icon, size: 18),
                              const SizedBox(width: 10),
                              Text(label),
                            ],
                          ),
                        ),
                    ],
                  ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Links & Backlinks (${_backlinks.length})',
                  onPressed: _openBacklinksSheet,
                  icon: Badge(
                    isLabelVisible: _backlinks.isNotEmpty,
                    label: Text('${_backlinks.length}'),
                    child: const Icon(Icons.hub_outlined),
                  ),
                ),
                IconButton(
                  tooltip: 'Find & Replace ($mod+F)',
                  onPressed: () {
                    setState(() => _showFindBar = !_showFindBar);
                    if (_showFindBar) _recomputeFindMatches();
                  },
                  icon: const Icon(Icons.find_replace_rounded),
                ),
                IconButton(
                  tooltip: 'Save ($mod+S)',
                  onPressed: _saving ? null : () => _save(),
                  icon: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.save_rounded),
                ),
                if (isWide)
                  IconButton(
                    tooltip: 'Save As ($mod+Shift+S)',
                    onPressed: _saving ? null : () => _save(saveAs: true),
                    icon: const Icon(Icons.save_as_outlined),
                  )
                else
                  PopupMenuButton<String>(
                    onSelected: (value) {
                      if (value == 'save_as') _save(saveAs: true);
                      if (value == 'shortcuts') _openShortcutsDialog();
                      if (value == 'download' && _item != null) {
                        widget.onDownload?.call(_item!);
                      }
                    },
                    itemBuilder: (_) => [
                      const PopupMenuItem(
                        value: 'save_as',
                        child: Text('Save As'),
                      ),
                      const PopupMenuItem(
                        value: 'shortcuts',
                        child: Text('Keyboard shortcuts'),
                      ),
                      if (_item != null && widget.onDownload != null)
                        const PopupMenuItem(
                          value: 'download',
                          child: Text('Save to device'),
                        ),
                    ],
                  ),
              ] else if (!_loading &&
                  _loadError == null &&
                  _item != null &&
                  widget.onDownload != null)
                IconButton(
                  tooltip: 'Save to device',
                  onPressed: () => widget.onDownload!(_item!),
                  icon: const Icon(Icons.download_rounded),
                ),
              const SizedBox(width: 4),
            ],
          ),
          body: Column(
            children: [
              if (_showFindBar)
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
              Expanded(
                child: _loading
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(32),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 320),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const CircularProgressIndicator(),
                                const SizedBox(height: 18),
                                Text(
                                  _loadStage,
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(6),
                                  child: LinearProgressIndicator(
                                    value: _totalBytes > 0
                                        ? (_receivedBytes / _totalBytes).clamp(
                                            0.0,
                                            1.0,
                                          )
                                        : null,
                                    minHeight: 6,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      )
                    : _loadError != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(28),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 420),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  _tooLarge
                                      ? Icons.description_outlined
                                      : Icons.error_outline_rounded,
                                  size: 48,
                                  color: _tooLarge
                                      ? Colors.amber
                                      : Colors.redAccent,
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  _loadError!,
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.bodyMedium,
                                ),
                                const SizedBox(height: 18),
                                Wrap(
                                  alignment: WrapAlignment.center,
                                  spacing: 12,
                                  runSpacing: 10,
                                  children: [
                                    if (_item != null && !_tooLarge)
                                      FilledButton.icon(
                                        onPressed: () => _loadExisting(
                                          _item!,
                                          forceRefresh: true,
                                        ),
                                        icon: const Icon(Icons.refresh_rounded),
                                        label: const Text('Retry'),
                                      ),
                                    if (_item != null &&
                                        widget.onDownload != null)
                                      _tooLarge
                                          ? FilledButton.icon(
                                              onPressed: () =>
                                                  widget.onDownload!(_item!),
                                              icon: const Icon(
                                                Icons.download_rounded,
                                              ),
                                              label: const Text(
                                                'Save to device',
                                              ),
                                            )
                                          : OutlinedButton.icon(
                                              onPressed: () =>
                                                  widget.onDownload!(_item!),
                                              icon: const Icon(
                                                Icons.download_rounded,
                                              ),
                                              label: const Text(
                                                'Save to device',
                                              ),
                                            ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      )
                    : Column(
                        children: [
                          if (_canEdit &&
                              (effectiveMode == _MarkdownViewMode.edit ||
                                  effectiveMode == _MarkdownViewMode.split))
                            _buildToolbar(theme, palette),
                          Expanded(
                            child: switch (effectiveMode) {
                              _MarkdownViewMode.preview => _buildPreviewPane(
                                theme,
                                palette,
                              ),
                              _MarkdownViewMode.edit => _buildEditorPane(
                                theme,
                                palette,
                              ),
                              _MarkdownViewMode.split => Row(
                                children: [
                                  Expanded(
                                    child: _buildEditorPane(
                                      theme,
                                      palette,
                                      isSplit: true,
                                    ),
                                  ),
                                  VerticalDivider(
                                    width: 1,
                                    color: palette.border,
                                  ),
                                  Expanded(
                                    child: _buildPreviewPane(
                                      theme,
                                      palette,
                                      syncScroll: true,
                                    ),
                                  ),
                                ],
                              ),
                            },
                          ),
                          _buildStatusBar(palette, isWide),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
      ),
    );
  }
}

class _WikiLinkInlineSyntax extends md.InlineSyntax {
  _WikiLinkInlineSyntax() : super(r'\[\[([^\[\]\n]+)\]\]');

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final inner = match.group(1) ?? '';
    final parsed = MarkdownLinks.parseInner(inner);
    if (parsed == null) return false;
    final el = md.Element.text('a', parsed.displayLabel);
    el.attributes['href'] = 'ferrogram-wiki:${Uri.encodeComponent(inner)}';
    parser.addNode(el);
    return true;
  }
}

class _DriveMarkdownImage extends StatefulWidget {
  const _DriveMarkdownImage({
    required this.itemId,
    required this.controller,
    required this.placeholder,
    this.localFile,
  });

  final String itemId;
  final File? localFile;
  final DriveController controller;
  final Widget placeholder;

  @override
  State<_DriveMarkdownImage> createState() => _DriveMarkdownImageState();
}

class _DriveMarkdownImageState extends State<_DriveMarkdownImage> {
  Future<File?>? _fileFuture;

  @override
  void initState() {
    super.initState();
    _fileFuture = _resolve();
  }

  @override
  void didUpdateWidget(covariant _DriveMarkdownImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.itemId != widget.itemId ||
        oldWidget.localFile?.path != widget.localFile?.path) {
      _fileFuture = _resolve();
    }
  }

  Future<File?> _resolve() async {
    final local = widget.localFile;
    if (local != null && await local.exists()) return local;
    final item = await widget.controller.getItemById(widget.itemId);
    if (item == null || !item.isFile) return null;
    try {
      return await widget.controller.downloadItemToCache(item);
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<File?>(
      future: _fileFuture,
      builder: (context, snapshot) {
        final file = snapshot.data;
        if (file != null) {
          return ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.file(
              file,
              errorBuilder: (_, _, _) => widget.placeholder,
            ),
          );
        }
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const SizedBox(
            height: 96,
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          );
        }
        return widget.placeholder;
      },
    );
  }
}
