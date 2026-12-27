import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/drive_item.dart';
import '../services/format_utils.dart';
import '../services/office_file_utils.dart';
import '../state/drive_controller.dart';
import '../widgets/text_input_dialog.dart';

enum _MarkdownViewMode { preview, edit, split }

/// In-app GitHub-Flavored Markdown viewer & editor supporting `.md`, `.markdown`,
/// `.mdown`, and `.mkd` files with Preview, Edit, and wide-screen Split modes.
class MarkdownEditorScreen extends StatefulWidget {
  const MarkdownEditorScreen({
    super.key,
    this.existingItem,
    this.readOnly = false,
  });

  final DriveItem? existingItem;
  final bool readOnly;

  static const int maxFileBytes = 5 * 1024 * 1024; // 5 MB
  static const List<String> extensions = ['.md', '.markdown', '.mdown', '.mkd'];

  static bool isMarkdownMimeOrName({
    String? mimeType,
    required String fileName,
  }) {
    final lowerName = fileName.toLowerCase();
    for (final ext in extensions) {
      if (lowerName.endsWith(ext)) return true;
    }
    final lowerMime = (mimeType ?? '').toLowerCase();
    return lowerMime == 'text/markdown' || lowerMime == 'text/x-markdown';
  }

  @override
  State<MarkdownEditorScreen> createState() => _MarkdownEditorScreenState();
}

class _MarkdownEditorScreenState extends State<MarkdownEditorScreen> {
  final TextEditingController _editorCtrl = TextEditingController();
  final FocusNode _editorFocus = FocusNode();

  DriveItem? _item;
  String _fileName = 'Untitled.md';
  _MarkdownViewMode _mode = _MarkdownViewMode.preview;
  bool _loading = true;
  bool _saving = false;
  bool _dirty = false;
  String? _loadError;

  bool get _canEdit => !widget.readOnly;

  @override
  void initState() {
    super.initState();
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
  }

  @override
  void dispose() {
    _editorCtrl.removeListener(_onTextChanged);
    _editorCtrl.dispose();
    _editorFocus.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    if (!_dirty && !_loading) {
      setState(() => _dirty = true);
    } else if (_mode == _MarkdownViewMode.split) {
      setState(() {});
    }
  }

  Future<void> _loadExisting(DriveItem item) async {
    setState(() {
      _loading = true;
      _loadError = null;
    });

    try {
      if (item.size > MarkdownEditorScreen.maxFileBytes) {
        final mb = (item.size / (1024 * 1024)).toStringAsFixed(1);
        throw FormatException(
          'This Markdown file ($mb MB) is too large to open in-app (max 5 MB).',
        );
      }
      final controller = context.read<DriveController>();
      final file = await controller.downloadItemToCache(item);
      final bytes = await file.readAsBytes();
      final text = utf8.decode(bytes, allowMalformed: true);
      if (!mounted) return;
      _editorCtrl.value = TextEditingValue(text: text);
      setState(() {
        _dirty = false;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = OfficeFileUtils.friendlyError(
          e,
          formatLabel: 'Markdown',
        );
        _loading = false;
      });
    }
  }

  Future<bool> _save({bool saveAs = false}) async {
    if (!_canEdit || _saving) return false;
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
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Saved "${saved.name}"')),
      );
      return true;
    } catch (e) {
      if (!mounted) return false;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Save failed: $e')),
      );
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

  void _wrapSelection(String prefix, String suffix, {String placeholder = ''}) {
    final value = _editorCtrl.value;
    final sel = value.selection;
    final text = value.text;
    if (!sel.isValid) {
      final insert = '$prefix$placeholder$suffix';
      _editorCtrl.value = TextEditingValue(
        text: '$text$insert',
        selection: TextSelection.collapsed(offset: text.length + insert.length),
      );
      _editorFocus.requestFocus();
      return;
    }
    final selected = sel.textInside(text);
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

  Future<void> _launchLink(String? href) async {
    if (href == null || href.trim().isEmpty) return;
    final uri = Uri.tryParse(href.trim());
    if (uri == null || !{'http', 'https', 'mailto'}.contains(uri.scheme)) {
      return;
    }
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  Widget _buildToolbar(ThemeData theme) {
    return Material(
      color: theme.colorScheme.surface,
      child: Container(
        height: 44,
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: theme.colorScheme.outline)),
        ),
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          children: [
            _toolBtn(Icons.title_rounded, 'Heading', () => _wrapSelection('## ', '', placeholder: 'Heading')),
            _toolBtn(Icons.format_bold_rounded, 'Bold', () => _wrapSelection('**', '**', placeholder: 'bold')),
            _toolBtn(Icons.format_italic_rounded, 'Italic', () => _wrapSelection('*', '*', placeholder: 'italic')),
            _toolBtn(Icons.format_strikethrough_rounded, 'Strikethrough', () => _wrapSelection('~~', '~~', placeholder: 'text')),
            _toolBtn(Icons.code_rounded, 'Code', () => _wrapSelection('`', '`', placeholder: 'code')),
            _toolBtn(Icons.data_object_rounded, 'Code block', () => _wrapSelection('```\n', '\n```', placeholder: 'code')),
            _toolBtn(Icons.link_rounded, 'Link', () => _wrapSelection('[', '](https://)', placeholder: 'link text')),
            _toolBtn(Icons.format_quote_rounded, 'Quote', () => _wrapSelection('> ', '', placeholder: 'quote')),
            _toolBtn(Icons.format_list_bulleted_rounded, 'Bullet list', () => _wrapSelection('- ', '', placeholder: 'item')),
            _toolBtn(Icons.check_box_outlined, 'Task item', () => _wrapSelection('- [ ] ', '', placeholder: 'task')),
          ],
        ),
      ),
    );
  }

  Widget _toolBtn(IconData icon, String tooltip, VoidCallback onPressed) {
    return IconButton(
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      icon: Icon(icon, size: 20),
      onPressed: onPressed,
    );
  }

  Widget _buildPreviewPane(ThemeData theme) {
    final isDark = theme.brightness == Brightness.dark;
    final codeBg = isDark ? const Color(0xFF161B22) : const Color(0xFFF3F4F6);
    final baseStyle = theme.textTheme.bodyMedium?.copyWith(height: 1.55);

    return Markdown(
      data: _editorCtrl.text.isEmpty
          ? '*Empty Markdown file.*'
          : _editorCtrl.text,
      selectable: true,
      extensionSet: md.ExtensionSet.gitHubFlavored,
      onTapLink: (_, href, _) => _launchLink(href),
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 48),
      styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
        p: baseStyle,
        h1: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800),
        h2: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
        h3: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
        code: TextStyle(
          fontFamily: Platform.isMacOS ? 'Menlo' : 'monospace',
          fontSize: 13.5,
          backgroundColor: codeBg,
        ),
        codeblockDecoration: BoxDecoration(
          color: codeBg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: theme.colorScheme.outline),
        ),
        blockquoteDecoration: BoxDecoration(
          color: theme.colorScheme.primary.withValues(alpha: 0.06),
          border: Border(
            left: BorderSide(color: theme.colorScheme.primary, width: 3.5),
          ),
        ),
      ),
    );
  }

  Widget _buildEditorPane(ThemeData theme) {
    return TextField(
      controller: _editorCtrl,
      focusNode: _editorFocus,
      readOnly: !_canEdit,
      maxLines: null,
      expands: true,
      textAlignVertical: TextAlignVertical.top,
      style: TextStyle(
        fontFamily: Platform.isMacOS ? 'Menlo' : 'monospace',
        fontSize: 14,
        height: 1.5,
      ),
      decoration: const InputDecoration(
        hintText: 'Write Markdown here…',
        border: InputBorder.none,
        contentPadding: EdgeInsets.fromLTRB(20, 18, 20, 48),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isWide = MediaQuery.of(context).size.width >= 820;
    final effectiveMode = (!isWide && _mode == _MarkdownViewMode.split)
        ? _MarkdownViewMode.edit
        : _mode;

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
          if (_canEdit)
            const SingleActivator(LogicalKeyboardKey.keyS, control: true):
                () => _save(),
          if (_canEdit)
            const SingleActivator(LogicalKeyboardKey.keyS, meta: true):
                () => _save(),
        },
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
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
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
              if (!_loading && _loadError == null && _canEdit) ...[
                SegmentedButton<_MarkdownViewMode>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  segments: [
                    const ButtonSegment(
                      value: _MarkdownViewMode.preview,
                      icon: Icon(Icons.visibility_outlined, size: 18),
                      tooltip: 'Preview',
                    ),
                    const ButtonSegment(
                      value: _MarkdownViewMode.edit,
                      icon: Icon(Icons.edit_outlined, size: 18),
                      tooltip: 'Edit',
                    ),
                    if (isWide)
                      const ButtonSegment(
                        value: _MarkdownViewMode.split,
                        icon: Icon(Icons.vertical_split_outlined, size: 18),
                        tooltip: 'Split view',
                      ),
                  ],
                  selected: {effectiveMode},
                  onSelectionChanged: (sel) {
                    if (sel.isNotEmpty) {
                      setState(() => _mode = sel.first);
                    }
                  },
                ),
                const SizedBox(width: 8),
                IconButton(
                  tooltip: 'Save (Ctrl+S)',
                  onPressed: _saving ? null : () => _save(),
                  icon: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.save_rounded),
                ),
                IconButton(
                  tooltip: 'Save As',
                  onPressed: _saving ? null : () => _save(saveAs: true),
                  icon: const Icon(Icons.save_as_outlined),
                ),
              ],
              const SizedBox(width: 4),
            ],
          ),
          body: _loading
              ? const Center(child: CircularProgressIndicator())
              : _loadError != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(28),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.error_outline_rounded,
                              size: 48,
                              color: Colors.redAccent,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              _loadError!,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium,
                            ),
                            const SizedBox(height: 18),
                            if (_item != null)
                              FilledButton.icon(
                                onPressed: () => _loadExisting(_item!),
                                icon: const Icon(Icons.refresh_rounded),
                                label: const Text('Retry'),
                              ),
                          ],
                        ),
                      ),
                    )
                  : Column(
                      children: [
                        if (_canEdit &&
                            (effectiveMode == _MarkdownViewMode.edit ||
                                effectiveMode == _MarkdownViewMode.split))
                          _buildToolbar(theme),
                        Expanded(
                          child: switch (effectiveMode) {
                            _MarkdownViewMode.preview =>
                              _buildPreviewPane(theme),
                            _MarkdownViewMode.edit => _buildEditorPane(theme),
                            _MarkdownViewMode.split => Row(
                                children: [
                                  Expanded(child: _buildEditorPane(theme)),
                                  const VerticalDivider(width: 1),
                                  Expanded(child: _buildPreviewPane(theme)),
                                ],
                              ),
                          },
                        ),
                      ],
                    ),
        ),
      ),
    );
  }
}
