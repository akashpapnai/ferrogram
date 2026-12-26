import 'package:flutter/material.dart';

import '../services/docx_codec.dart';

/// A [TextEditingController] that maintains per-character inline rich-text
/// formatting (`bold`, `italic`, `underline`, `strikethrough`, `color`) as a
/// normalized list of [DocxRun]s and renders them via [buildTextSpan].
class StyledParagraphController extends TextEditingController {
  StyledParagraphController({
    List<DocxRun> runs = const [],
    this.defaultTextColor,
  }) : super(text: runs.map((r) => r.text).join()) {
    _runs = DocxRun.normalize(runs);
    _lastText = text;
  }

  Color? defaultTextColor;
  late List<DocxRun> _runs;
  late String _lastText;
  DocxRunStyle? _pendingStyle;
  int? _pendingOffset;
  bool _syncingInternally = false;

  List<DocxRun> get runs => List.unmodifiable(_runs);

  /// Replaces text and runs atomically (e.g. for undo/redo or merging blocks).
  void replaceContent(List<DocxRun> newRuns, {TextSelection? selection}) {
    final normalized = DocxRun.normalize(newRuns);
    final newText = normalized.map((r) => r.text).join();
    _syncingInternally = true;
    try {
      _runs = normalized;
      _lastText = newText;
      _pendingStyle = null;
      _pendingOffset = null;
      value = TextEditingValue(
        text: newText,
        selection: selection ?? TextSelection.collapsed(offset: newText.length),
      );
    } finally {
      _syncingInternally = false;
    }
  }

  @override
  set value(TextEditingValue newValue) {
    if (!_syncingInternally) {
      final oldText = _lastText;
      final newText = newValue.text;
      if (oldText != newText) {
        _applyTextDiff(oldText, newText);
        _lastText = newText;
        _pendingStyle = null;
        _pendingOffset = null;
      } else if (_pendingOffset != null &&
          newValue.selection.isValid &&
          newValue.selection.isCollapsed &&
          newValue.selection.baseOffset != _pendingOffset) {
        _pendingStyle = null;
        _pendingOffset = null;
      }
    }
    super.value = newValue;
  }

  void _applyTextDiff(String oldText, String newText) {
    final oldLen = oldText.length;
    final newLen = newText.length;
    final minLen = oldLen < newLen ? oldLen : newLen;

    var prefix = 0;
    while (prefix < minLen && oldText.codeUnitAt(prefix) == newText.codeUnitAt(prefix)) {
      prefix++;
    }
    // Avoid splitting a UTF-16 surrogate pair at the prefix boundary.
    if (prefix > 0 && prefix < oldLen) {
      final cu = oldText.codeUnitAt(prefix - 1);
      if (cu >= 0xD800 && cu <= 0xDBFF) {
        prefix--;
      }
    }

    var suffix = 0;
    while (suffix < (minLen - prefix) &&
        oldText.codeUnitAt(oldLen - 1 - suffix) ==
            newText.codeUnitAt(newLen - 1 - suffix)) {
      suffix++;
    }
    // Avoid splitting a UTF-16 surrogate pair at the suffix boundary.
    if (suffix > 0 && oldLen - suffix < oldLen) {
      final cu = oldText.codeUnitAt(oldLen - suffix);
      if (cu >= 0xDC00 && cu <= 0xDFFF) {
        suffix--;
      }
    }

    final removeStart = prefix;
    final removeEnd = oldLen - suffix;
    final inserted = newText.substring(prefix, newLen - suffix);

    final insertStyle = _pendingStyle ??
        (prefix > 0
            ? styleAtOffset(prefix - 1)
            : (removeStart < oldLen
                ? styleAtOffset(removeStart)
                : DocxRunStyle.normal));

    final before = _sliceRuns(_runs, 0, removeStart);
    final after = _sliceRuns(_runs, removeEnd, oldLen);
    _runs = DocxRun.normalize([
      ...before,
      if (inserted.isNotEmpty) DocxRun(text: inserted, style: insertStyle),
      ...after,
    ]);
  }

  /// Style of the character at [offset], or [DocxRunStyle.normal] when empty.
  DocxRunStyle styleAtOffset(int offset) {
    if (_runs.isEmpty) return DocxRunStyle.normal;
    var cursor = 0;
    for (final run in _runs) {
      final end = cursor + run.text.length;
      if (offset < end) return run.style;
      cursor = end;
    }
    return _runs.last.style;
  }

  /// Active style used to highlight toolbar buttons for the current selection
  /// or collapsed caret.
  DocxRunStyle activeStyle() {
    if (_pendingStyle != null) return _pendingStyle!;
    final sel = selection;
    if (!sel.isValid || _runs.isEmpty) return DocxRunStyle.normal;
    if (!sel.isCollapsed) {
      final start = sel.start.clamp(0, _lastText.length);
      final end = sel.end.clamp(0, _lastText.length);
      if (end > start) {
        return DocxRunStyle(
          bold: _allHave(start, end, (s) => s.bold),
          italic: _allHave(start, end, (s) => s.italic),
          underline: _allHave(start, end, (s) => s.underline),
          strikethrough: _allHave(start, end, (s) => s.strikethrough),
          colorArgb: _commonColor(start, end),
        );
      }
    }
    final probe = sel.baseOffset > 0 ? sel.baseOffset - 1 : 0;
    return styleAtOffset(probe);
  }

  bool _allHave(int start, int end, bool Function(DocxRunStyle) test) {
    var cursor = 0;
    var seenAny = false;
    for (final run in _runs) {
      final rEnd = cursor + run.text.length;
      if (rEnd > start && cursor < end) {
        seenAny = true;
        if (!test(run.style)) return false;
      }
      cursor = rEnd;
    }
    return seenAny;
  }

  int? _commonColor(int start, int end) {
    int? color;
    var first = true;
    var cursor = 0;
    for (final run in _runs) {
      final rEnd = cursor + run.text.length;
      if (rEnd > start && cursor < end) {
        if (first) {
          color = run.style.colorArgb;
          first = false;
        } else if (run.style.colorArgb != color) {
          return null;
        }
      }
      cursor = rEnd;
    }
    return color;
  }

  /// Toggles bold/italic/underline/strikethrough on the selected range or
  /// pending typing style when the caret is collapsed.
  void toggleAttribute({
    bool bold = false,
    bool italic = false,
    bool underline = false,
    bool strikethrough = false,
  }) {
    final current = activeStyle();
    _applyStyleTransform((s) {
      return s.copyWith(
        bold: bold ? !current.bold : null,
        italic: italic ? !current.italic : null,
        underline: underline ? !current.underline : null,
        strikethrough: strikethrough ? !current.strikethrough : null,
      );
    });
  }

  /// Sets or clears explicit text color (`null` resets to default paper ink).
  void setColor(int? colorArgb) {
    _applyStyleTransform(
      (s) => s.copyWith(colorArgb: colorArgb, clearColor: colorArgb == null),
    );
  }

  void _applyStyleTransform(DocxRunStyle Function(DocxRunStyle) transform) {
    final sel = selection;
    if (sel.isValid && !sel.isCollapsed && _lastText.isNotEmpty) {
      final start = sel.start.clamp(0, _lastText.length);
      final end = sel.end.clamp(0, _lastText.length);
      if (end > start) {
        final before = _sliceRuns(_runs, 0, start);
        final middle = _sliceRuns(_runs, start, end)
            .map((r) => r.copyWith(style: transform(r.style)))
            .toList();
        final after = _sliceRuns(_runs, end, _lastText.length);
        _runs = DocxRun.normalize([...before, ...middle, ...after]);
        notifyListeners();
        return;
      }
    }

    final base = _pendingStyle ??
        (sel.isValid && sel.baseOffset > 0
            ? styleAtOffset(sel.baseOffset - 1)
            : (_runs.isEmpty ? DocxRunStyle.normal : styleAtOffset(0)));
    _pendingStyle = transform(base);
    _pendingOffset = sel.isValid ? sel.baseOffset : _lastText.length;
    notifyListeners();
  }

  /// Splits the styled runs at [offset] for Enter-key paragraph breaks.
  (List<DocxRun> before, List<DocxRun> after) splitAt(int offset) =>
      splitRunsAt(_runs, offset);

  /// Static helper to split any [runs] list at character [offset].
  static (List<DocxRun> before, List<DocxRun> after) splitRunsAt(
    List<DocxRun> runs,
    int offset,
  ) {
    final totalLen = runs.fold<int>(0, (acc, r) => acc + r.text.length);
    final clamped = offset.clamp(0, totalLen);
    return (
      _sliceRuns(runs, 0, clamped),
      _sliceRuns(runs, clamped, totalLen),
    );
  }

  static List<DocxRun> _sliceRuns(List<DocxRun> runs, int start, int end) {
    if (start >= end || runs.isEmpty) return const [];
    final out = <DocxRun>[];
    var cursor = 0;
    for (final run in runs) {
      final rStart = cursor;
      final rEnd = cursor + run.text.length;
      cursor = rEnd;
      if (rEnd <= start) continue;
      if (rStart >= end) break;
      final s = start > rStart ? start - rStart : 0;
      final e = end < rEnd ? end - rStart : run.text.length;
      if (e > s) {
        out.add(DocxRun(text: run.text.substring(s, e), style: run.style));
      }
    }
    return out;
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final baseStyle = style ?? const TextStyle();
    if (_runs.isEmpty) {
      return TextSpan(style: baseStyle, text: '');
    }

    final composingActive = withComposing && value.isComposingRangeValid;
    final compStart = composingActive ? value.composing.start : -1;
    final compEnd = composingActive ? value.composing.end : -1;

    final children = <TextSpan>[];
    var cursor = 0;
    for (final run in _runs) {
      final rStart = cursor;
      final rEnd = cursor + run.text.length;
      cursor = rEnd;

      final decorations = <TextDecoration>[];
      if (run.style.underline) decorations.add(TextDecoration.underline);
      if (run.style.strikethrough) decorations.add(TextDecoration.lineThrough);

      final runColor = run.style.colorArgb != null
          ? Color(run.style.colorArgb!)
          : (defaultTextColor ?? baseStyle.color);

      final runStyle = baseStyle.copyWith(
        fontWeight: run.style.bold ? FontWeight.w700 : baseStyle.fontWeight,
        fontStyle: run.style.italic ? FontStyle.italic : baseStyle.fontStyle,
        color: runColor,
        decoration: decorations.isEmpty
            ? TextDecoration.none
            : TextDecoration.combine(decorations),
        decorationColor: runColor,
      );

      if (composingActive && rEnd > compStart && rStart < compEnd) {
        final localStart = (compStart - rStart).clamp(0, run.text.length);
        final localEnd = (compEnd - rStart).clamp(0, run.text.length);
        if (localStart > 0) {
          children.add(
            TextSpan(text: run.text.substring(0, localStart), style: runStyle),
          );
        }
        if (localEnd > localStart) {
          children.add(
            TextSpan(
              text: run.text.substring(localStart, localEnd),
              style: runStyle.copyWith(
                decoration: TextDecoration.combine([
                  ...decorations,
                  TextDecoration.underline,
                ]),
              ),
            ),
          );
        }
        if (localEnd < run.text.length) {
          children.add(
            TextSpan(text: run.text.substring(localEnd), style: runStyle),
          );
        }
      } else {
        children.add(TextSpan(text: run.text, style: runStyle));
      }
    }

    return TextSpan(style: baseStyle, children: children);
  }
}
