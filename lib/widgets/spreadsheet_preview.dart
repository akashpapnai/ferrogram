import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/spreadsheet_parser.dart';

/// Clean, two-axis scrollable spreadsheet table preview with sheet tabs,
/// row numbers, sticky-style header row, and truncation notice.
class SpreadsheetPreview extends StatefulWidget {
  const SpreadsheetPreview({super.key, required this.workbook});

  final SpreadsheetWorkbook workbook;

  @override
  State<SpreadsheetPreview> createState() => _SpreadsheetPreviewState();
}

class _SpreadsheetPreviewState extends State<SpreadsheetPreview> {
  int _sheetIndex = 0;
  final ScrollController _horizontalCtrl = ScrollController();
  final ScrollController _verticalCtrl = ScrollController();

  @override
  void dispose() {
    _horizontalCtrl.dispose();
    _verticalCtrl.dispose();
    super.dispose();
  }

  String _excelColumnName(int index) {
    var n = index + 1;
    final chars = <int>[];
    while (n > 0) {
      final rem = (n - 1) % 26;
      chars.add(65 + rem);
      n = (n - 1) ~/ 26;
    }
    return String.fromCharCodes(chars.reversed);
  }

  @override
  Widget build(BuildContext context) {
    final sheets = widget.workbook.sheets;
    if (sheets.isEmpty) {
      return const Center(
        child: Text(
          'This spreadsheet has no sheets.',
          style: TextStyle(color: Colors.white70),
        ),
      );
    }

    final sheet = sheets[_sheetIndex.clamp(0, sheets.length - 1)];
    final cols = sheet.rows.isEmpty ? 0 : sheet.rows.first.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sheets.length > 1)
          Container(
            color: const Color(0xFF141923),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0; i < sheets.length; i++) ...[
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(sheets[i].name),
                        selected: i == _sheetIndex,
                        onSelected: (_) {
                          setState(() => _sheetIndex = i);
                          if (_verticalCtrl.hasClients) {
                            _verticalCtrl.jumpTo(0);
                          }
                          if (_horizontalCtrl.hasClients) {
                            _horizontalCtrl.jumpTo(0);
                          }
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        Expanded(
          child: sheet.rows.isEmpty
              ? const Center(
                  child: Text(
                    'This sheet is empty.',
                    style: TextStyle(color: Colors.white70),
                  ),
                )
              : Container(
                  color: const Color(0xFF10151E),
                  child: Scrollbar(
                    controller: _horizontalCtrl,
                    thumbVisibility: true,
                    child: SingleChildScrollView(
                      controller: _horizontalCtrl,
                      scrollDirection: Axis.horizontal,
                      child: SizedBox(
                        width: 56.0 + cols * 148.0,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // Column letter header (A, B, C...)
                            Container(
                              height: 36,
                              color: const Color(0xFF1C2330),
                              child: Row(
                                children: [
                                  _headerCell('#', width: 56, center: true),
                                  for (var c = 0; c < cols; c++)
                                    _headerCell(
                                      _excelColumnName(c),
                                      width: 148,
                                      center: true,
                                    ),
                                ],
                              ),
                            ),
                            Expanded(
                              child: Scrollbar(
                                controller: _verticalCtrl,
                                thumbVisibility: true,
                                child: ListView.builder(
                                  controller: _verticalCtrl,
                                  itemExtent: 38,
                                  itemCount: sheet.rows.length,
                                  itemBuilder: (context, rowIndex) {
                                    final row = sheet.rows[rowIndex];
                                    final isFirstRow = rowIndex == 0;
                                    final bg = isFirstRow
                                        ? const Color(0xFF18202D)
                                        : (rowIndex.isEven
                                            ? const Color(0xFF10151E)
                                            : const Color(0xFF131924));
                                    return Container(
                                      color: bg,
                                      child: Row(
                                        children: [
                                          _dataCell(
                                            '${rowIndex + 1}',
                                            width: 56,
                                            center: true,
                                            muted: true,
                                          ),
                                          for (var c = 0; c < cols; c++)
                                            _dataCell(
                                              c < row.length ? row[c] : '',
                                              width: 148,
                                              bold: isFirstRow,
                                            ),
                                        ],
                                      ),
                                    );
                                  },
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
        Container(
          color: const Color(0xFF141923),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(
            sheet.truncated
                ? 'Showing ${sheet.rows.length} of ${sheet.totalRows} rows ($cols of ${sheet.totalCols} columns) · Save file to view all data.'
                : '${sheet.totalRows} rows · ${sheet.totalCols} columns',
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.65),
              fontSize: 12.5,
            ),
          ),
        ),
      ],
    );
  }

  Widget _headerCell(String text, {required double width, bool center = false}) {
    return Container(
      width: width,
      height: 36,
      alignment: center ? Alignment.center : Alignment.centerLeft,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: const BoxDecoration(
        border: Border(
          right: BorderSide(color: Color(0xFF2B3445)),
          bottom: BorderSide(color: Color(0xFF2B3445)),
        ),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: Colors.white.withValues(alpha: 0.72),
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _dataCell(
    String text, {
    required double width,
    bool center = false,
    bool muted = false,
    bool bold = false,
  }) {
    final content = Container(
      width: width,
      height: 38,
      alignment: center ? Alignment.center : Alignment.centerLeft,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: const BoxDecoration(
        border: Border(
          right: BorderSide(color: Color(0xFF1F2735)),
          bottom: BorderSide(color: Color(0xFF1F2735)),
        ),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: muted
              ? Colors.white.withValues(alpha: 0.48)
              : Colors.white.withValues(alpha: 0.92),
          fontSize: 13.5,
          fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
        ),
      ),
    );
    if (muted || text.isEmpty) return content;
    return GestureDetector(
      onLongPress: () {
        Clipboard.setData(ClipboardData(text: text));
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Cell copied to clipboard'),
            duration: Duration(seconds: 1),
          ),
        );
      },
      child: content,
    );
  }
}
