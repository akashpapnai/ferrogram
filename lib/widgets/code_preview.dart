import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/format_utils.dart';
import '../services/text_preview_service.dart';

/// Lightweight, read-only text & code viewer with line numbers, syntax tinting,
/// word-wrap toggle, copy button, in-file Find, and large-file truncation banner.
class CodePreview extends StatefulWidget {
  const CodePreview({
    super.key,
    required this.result,
    required this.onDownload,
  });

  final TextPreviewResult result;
  final VoidCallback onDownload;

  @override
  State<CodePreview> createState() => _CodePreviewState();
}

class _CodePreviewState extends State<CodePreview> {
  final TextEditingController _searchCtrl = TextEditingController();
  final ScrollController _verticalCtrl = ScrollController();

  bool _wrapLines = false;
  bool _showSearch = false;
  String _query = '';
  List<int> _matchLines = const [];
  int _activeMatch = 0;

  static const Set<String> _keywords = {
    'abstract', 'as', 'assert', 'async', 'await', 'bool', 'break', 'case',
    'catch', 'class', 'const', 'continue', 'def', 'default', 'defer', 'do',
    'double', 'elif', 'else', 'enum', 'except', 'export', 'extends', 'false',
    'final', 'finally', 'float', 'for', 'from', 'fn', 'func', 'function',
    'if', 'impl', 'implements', 'import', 'in', 'int', 'interface', 'is',
    'lambda', 'late', 'let', 'match', 'new', 'nil', 'none', 'null', 'override',
    'package', 'pass', 'private', 'protected', 'pub', 'public', 'raise',
    'required', 'return', 'select', 'self', 'static', 'String', 'struct',
    'super', 'switch', 'this', 'throw', 'true', 'try', 'type', 'typedef',
    'using', 'var', 'void', 'while', 'with', 'yield', 'SELECT', 'FROM',
    'WHERE', 'INSERT', 'UPDATE', 'DELETE', 'CREATE', 'TABLE', 'JOIN',
  };

  void _updateSearch(String value) {
    final trimmed = value.trim().toLowerCase();
    if (trimmed.isEmpty) {
      setState(() {
        _query = '';
        _matchLines = const [];
        _activeMatch = 0;
      });
      return;
    }
    final hits = <int>[];
    final lines = widget.result.lines;
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].toLowerCase().contains(trimmed)) {
        hits.add(i);
      }
    }
    setState(() {
      _query = trimmed;
      _matchLines = hits;
      _activeMatch = 0;
    });
    if (hits.isNotEmpty) {
      _scrollToLine(hits.first);
    }
  }

  void _jumpMatch(int delta) {
    if (_matchLines.isEmpty) return;
    final next = (_activeMatch + delta + _matchLines.length) % _matchLines.length;
    setState(() => _activeMatch = next);
    _scrollToLine(_matchLines[next]);
  }

  void _scrollToLine(int lineIndex) {
    if (!_verticalCtrl.hasClients) return;
    final target = (lineIndex * 22.0 - 80).clamp(
      0.0,
      _verticalCtrl.position.maxScrollExtent,
    );
    _verticalCtrl.animateTo(
      target,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _verticalCtrl.dispose();
    super.dispose();
  }

  List<TextSpan> _highlightLine(String line, int lineIndex) {
    final lang = widget.result.language;
    final baseStyle = const TextStyle(
      fontFamily: 'monospace',
      fontSize: 13.5,
      height: 1.55,
      color: Color(0xFFDDE3EC),
    );
    if (line.isEmpty) return [TextSpan(text: ' ', style: baseStyle)];

    final isMatchLine =
        _query.isNotEmpty && _matchLines.contains(lineIndex);
    final isCurrentMatch = isMatchLine &&
        _matchLines.isNotEmpty &&
        _matchLines[_activeMatch] == lineIndex;

    if (_query.isNotEmpty && isMatchLine) {
      final spans = <TextSpan>[];
      final lower = line.toLowerCase();
      var cursor = 0;
      while (cursor < line.length) {
        final idx = lower.indexOf(_query, cursor);
        if (idx == -1) {
          spans.add(TextSpan(text: line.substring(cursor), style: baseStyle));
          break;
        }
        if (idx > cursor) {
          spans.add(
            TextSpan(text: line.substring(cursor, idx), style: baseStyle),
          );
        }
        spans.add(
          TextSpan(
            text: line.substring(idx, idx + _query.length),
            style: baseStyle.copyWith(
              backgroundColor: isCurrentMatch
                  ? const Color(0xFFF5B301).withValues(alpha: 0.65)
                  : const Color(0xFFF5B301).withValues(alpha: 0.28),
              color: isCurrentMatch ? Colors.black : const Color(0xFFFFE599),
              fontWeight: FontWeight.w700,
            ),
          ),
        );
        cursor = idx + _query.length;
      }
      return spans;
    }

    if (lang == 'plain' || lang == 'log') {
      return [TextSpan(text: line, style: baseStyle)];
    }

    final trimmed = line.trimLeft();
    if (trimmed.startsWith('//') ||
        (lang == 'python' && trimmed.startsWith('#')) ||
        (lang == 'shell' && trimmed.startsWith('#')) ||
        (lang == 'yaml' && trimmed.startsWith('#')) ||
        (lang == 'config' && (trimmed.startsWith('#') || trimmed.startsWith(';'))) ||
        (lang == 'sql' && trimmed.startsWith('--'))) {
      return [
        TextSpan(
          text: line,
          style: baseStyle.copyWith(color: const Color(0xFF7D8B9D)),
        ),
      ];
    }

    final spans = <TextSpan>[];
    final tokenRe = RegExp(
      r'("([^"\\]|\\.)*"|' r"'([^'\\]|\\.)*'|\b\d+(\.\d+)?\b|\b[A-Za-z_][A-Za-z0-9_]*\b)",
    );
    var cursor = 0;
    for (final m in tokenRe.allMatches(line)) {
      if (m.start > cursor) {
        spans.add(
          TextSpan(text: line.substring(cursor, m.start), style: baseStyle),
        );
      }
      final tok = m.group(0)!;
      Color? color;
      if (tok.startsWith('"') || tok.startsWith("'")) {
        // JSON/YAML keys in quotes get cyan tint.
        final after = line.substring(m.end).trimLeft();
        color = (lang == 'json' && after.startsWith(':'))
            ? const Color(0xFF79C0FF)
            : const Color(0xFF9ECBFF);
      } else if (RegExp(r'^\d').hasMatch(tok)) {
        color = const Color(0xFFF2CC60);
      } else if (_keywords.contains(tok)) {
        color = const Color(0xFFFF7B72);
      } else if (lang == 'yaml' || lang == 'config') {
        final after = line.substring(m.end).trimLeft();
        if (after.startsWith(':') || after.startsWith('=')) {
          color = const Color(0xFF79C0FF);
        }
      }
      spans.add(
        TextSpan(
          text: tok,
          style: color == null ? baseStyle : baseStyle.copyWith(color: color),
        ),
      );
      cursor = m.end;
    }
    if (cursor < line.length) {
      spans.add(TextSpan(text: line.substring(cursor), style: baseStyle));
    }
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    final res = widget.result;
    final gutterWidth = (res.lines.length.toString().length * 9.5 + 20)
        .clamp(44.0, 88.0);

    return Container(
      color: const Color(0xFF0D1117),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: const Color(0xFF141923),
              border: Border(
                bottom: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
              ),
            ),
            child: Row(
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    res.language.toUpperCase(),
                    style: const TextStyle(
                      color: Color(0xFF9ECBFF),
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.6,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  '${res.lines.length} lines',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.6),
                    fontSize: 12.5,
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Find in file',
                  visualDensity: VisualDensity.compact,
                  color: _showSearch ? Colors.amberAccent : Colors.white70,
                  icon: const Icon(Icons.search_rounded, size: 20),
                  onPressed: () => setState(() {
                    _showSearch = !_showSearch;
                    if (!_showSearch) {
                      _searchCtrl.clear();
                      _query = '';
                      _matchLines = const [];
                    }
                  }),
                ),
                IconButton(
                  tooltip: _wrapLines ? 'Disable word wrap' : 'Enable word wrap',
                  visualDensity: VisualDensity.compact,
                  color: _wrapLines ? Colors.amberAccent : Colors.white70,
                  icon: const Icon(Icons.wrap_text_rounded, size: 20),
                  onPressed: () => setState(() => _wrapLines = !_wrapLines),
                ),
                IconButton(
                  tooltip: 'Copy preview text',
                  visualDensity: VisualDensity.compact,
                  color: Colors.white70,
                  icon: const Icon(Icons.copy_rounded, size: 19),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: res.content));
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Copied to clipboard')),
                    );
                  },
                ),
              ],
            ),
          ),
          if (_showSearch)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              color: const Color(0xFF19202B),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchCtrl,
                      autofocus: true,
                      style: const TextStyle(color: Colors.white, fontSize: 13.5),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: 'Find in preview…',
                        hintStyle: TextStyle(
                          color: Colors.white.withValues(alpha: 0.45),
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide.none,
                        ),
                        filled: true,
                        fillColor: Colors.black.withValues(alpha: 0.3),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                      ),
                      onChanged: _updateSearch,
                      onSubmitted: (_) => _jumpMatch(1),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _query.isEmpty
                        ? ''
                        : (_matchLines.isEmpty
                            ? '0 / 0'
                            : '${_activeMatch + 1} / ${_matchLines.length}'),
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    color: Colors.white70,
                    icon: const Icon(Icons.keyboard_arrow_up_rounded),
                    onPressed: _matchLines.isEmpty ? null : () => _jumpMatch(-1),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    color: Colors.white70,
                    icon: const Icon(Icons.keyboard_arrow_down_rounded),
                    onPressed: _matchLines.isEmpty ? null : () => _jumpMatch(1),
                  ),
                ],
              ),
            ),
          if (res.truncated)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              color: Colors.amber.withValues(alpha: 0.14),
              child: Row(
                children: [
                  const Icon(
                    Icons.info_outline_rounded,
                    color: Colors.amberAccent,
                    size: 18,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Large file (${FormatUtils.formatBytes(res.totalFileBytes)}) — '
                      'showing first ${FormatUtils.formatBytes(res.previewBytes)}'
                      '${res.truncatedLines ? ' (${res.lines.length} lines)' : ''}.',
                      style: const TextStyle(
                        color: Colors.amberAccent,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: widget.onDownload,
                    child: const Text('Save full file'),
                  ),
                ],
              ),
            ),
          Expanded(
            child: SelectionArea(
              child: _wrapLines
                  ? _buildLineList(gutterWidth)
                  : SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: SizedBox(
                        width: 1600,
                        child: _buildLineList(gutterWidth),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLineList(double gutterWidth) {
    final lines = widget.result.lines;
    return ListView.builder(
      controller: _verticalCtrl,
      padding: const EdgeInsets.symmetric(vertical: 10),
      itemCount: lines.length,
      itemBuilder: (_, index) {
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 0.5),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: gutterWidth,
                child: Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Text(
                    '${index + 1}',
                    textAlign: TextAlign.right,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12.5,
                      height: 1.65,
                      color: Color(0xFF566374),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Text.rich(
                  TextSpan(children: _highlightLine(lines[index], index)),
                  softWrap: _wrapLines,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
