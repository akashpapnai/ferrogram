import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import 'office_file_utils.dart';

class ExcelTooLargeException implements Exception {
  const ExcelTooLargeException(this.message);
  final String message;

  @override
  String toString() => message;
}

class ExcelSheetData {
  ExcelSheetData({
    required this.name,
    required this.rows,
    this.totalRows = 0,
    this.totalCols = 0,
    this.truncated = false,
  }) {
    if (totalRows < rows.length) totalRows = rows.length;
    for (final r in rows) {
      if (r.length > totalCols) totalCols = r.length;
    }
  }

  String name;
  List<List<String>> rows;
  int totalRows;
  int totalCols;
  bool truncated;

  final Map<int, String> _displayCache = {};
  final Map<int, bool> _numericCache = {};

  void invalidateCache() {
    _displayCache.clear();
    _numericCache.clear();
  }

  ExcelSheetData deepCopy() => ExcelSheetData(
        name: name,
        rows: rows.map((r) => List<String>.from(r)).toList(),
        totalRows: totalRows,
        totalCols: totalCols,
        truncated: truncated,
      );

  int get colCount => rows.isEmpty ? 0 : rows.first.length;

  void ensureDimensions(int minRows, int minCols) {
    final targetCols = colCount > minCols ? colCount : minCols;
    for (final r in rows) {
      while (r.length < targetCols) {
        r.add('');
      }
    }
    while (rows.length < minRows) {
      rows.add(List<String>.filled(targetCols, '', growable: true));
    }
    if (rows.length > totalRows) totalRows = rows.length;
    if (targetCols > totalCols) totalCols = targetCols;
  }

  String cellAt(int row, int col) {
    if (row < 0 || row >= rows.length) return '';
    final r = rows[row];
    if (col < 0 || col >= r.length) return '';
    return r[col];
  }

  void setCell(int row, int col, String value) {
    if (row < 0 || col < 0) return;
    ensureDimensions(row + 1, col + 1);
    if (rows[row][col] == value) return;
    rows[row][col] = value;
    invalidateCache();
  }

  void addRow({int? at}) {
    final cols = colCount < 1 ? XlsxCodec.defaultCols : colCount;
    final newRow = List<String>.filled(cols, '', growable: true);
    if (at == null || at >= rows.length) {
      rows.add(newRow);
    } else {
      rows.insert(at.clamp(0, rows.length), newRow);
    }
    totalRows = rows.length;
    invalidateCache();
  }

  bool deleteRow(int index) {
    if (rows.length <= 1 || index < 0 || index >= rows.length) return false;
    rows.removeAt(index);
    totalRows = rows.length;
    invalidateCache();
    return true;
  }

  void addColumn({int? at}) {
    ensureDimensions(rows.isEmpty ? XlsxCodec.defaultRows : rows.length, colCount);
    final insertIdx = at == null ? colCount : at.clamp(0, colCount);
    for (final r in rows) {
      r.insert(insertIdx, '');
    }
    totalCols = colCount;
    invalidateCache();
  }

  bool deleteColumn(int index) {
    if (colCount <= 1 || index < 0 || index >= colCount) return false;
    for (final r in rows) {
      if (index < r.length) r.removeAt(index);
    }
    totalCols = colCount;
    invalidateCache();
    return true;
  }

  /// Trims completely trailing empty rows/cols when serializing to keep files clean.
  List<List<String>> trimmedRows() {
    var lastNonEmptyRow = -1;
    var maxNonEmptyCol = -1;
    for (var r = 0; r < rows.length; r++) {
      final row = rows[r];
      for (var c = 0; c < row.length; c++) {
        if (row[c].isNotEmpty) {
          lastNonEmptyRow = r;
          if (c > maxNonEmptyCol) maxNonEmptyCol = c;
        }
      }
    }
    if (lastNonEmptyRow == -1) return const [];
    final cols = maxNonEmptyCol + 1;
    final out = <List<String>>[];
    for (var r = 0; r <= lastNonEmptyRow; r++) {
      final row = rows[r];
      final copy = List<String>.filled(cols, '', growable: false);
      for (var c = 0; c < cols && c < row.length; c++) {
        copy[c] = row[c];
      }
      out.add(copy);
    }
    return out;
  }

  /// Computes and caches display text for cell `(row, col)`, evaluating common
  /// Excel formulas safely with cycle detection. Non-formula cells are O(1).
  String displayValue(int row, int col) {
    final raw = cellAt(row, col);
    if (raw.isEmpty || !raw.startsWith('=')) return raw;
    final key = row * 10000 + col;
    final cached = _displayCache[key];
    if (cached != null) return cached;
    final val = evaluateFormula(raw, visited: {'$row:$col'});
    final computed = val == null ? raw : _formatNumber(val);
    _displayCache[key] = computed;
    return computed;
  }

  /// Cached numeric alignment check so scrolling/painting avoids repeated `num.tryParse`.
  bool isNumericCell(int row, int col) {
    final raw = cellAt(row, col);
    if (raw.isEmpty) return false;
    final key = row * 10000 + col;
    final cached = _numericCache[key];
    if (cached != null) return cached;
    final display = raw.startsWith('=') ? displayValue(row, col) : raw;
    final isNum = !raw.startsWith('=')
        ? num.tryParse(raw) != null
        : (display != raw && num.tryParse(display) != null);
    _numericCache[key] = isNum;
    return isNum;
  }

  static const int _maxFormulaDepth = 32;
  static const int _maxFormulaEvaluations = 2000;

  double? evaluateFormula(
    String raw, {
    Set<String>? visited,
    Map<String, double?>? memo,
    int depth = 0,
  }) {
    if (depth > _maxFormulaDepth) return null;
    final expr = raw.startsWith('=') ? raw.substring(1).trim() : raw.trim();
    if (expr.isEmpty) return null;
    final seen = visited ?? <String>{};
    final cache = memo ?? <String, double?>{};
    if (cache.length > _maxFormulaEvaluations) return null;

    // 1. Function call: FUNC(arg1, arg2, ...)
    final fnMatch = RegExp(r'^([A-Za-z]+)\((.*)\)$').firstMatch(expr);
    if (fnMatch != null) {
      final fn = fnMatch.group(1)!.toUpperCase();
      final argsText = fnMatch.group(2)!.trim();
      final values = _collectRangeValues(argsText, seen, cache, depth + 1);
      if (values.isEmpty && fn != 'COUNT') return null;
      return switch (fn) {
        'SUM' => values.fold<double>(0, (a, b) => a + b),
        'AVERAGE' || 'AVG' =>
          values.fold<double>(0, (a, b) => a + b) / values.length,
        'MIN' => values.reduce((a, b) => a < b ? a : b),
        'MAX' => values.reduce((a, b) => a > b ? a : b),
        'COUNT' => values.length.toDouble(),
        _ => null,
      };
    }

    // 2. Simple arithmetic expression with numbers & cell refs (+, -, *, /, parentheses).
    return _ArithmeticEvaluator(expr, this, seen).evaluate();
  }

  List<double> _collectRangeValues(
    String argsText,
    Set<String> seen,
    Map<String, double?> memo,
    int depth,
  ) {
    if (argsText.isEmpty || depth > _maxFormulaDepth) return const [];
    final out = <double>[];
    for (final token in argsText.split(',')) {
      final part = token.trim();
      if (part.isEmpty) continue;
      if (part.contains(':')) {
        final bounds = part.split(':');
        if (bounds.length != 2) continue;
        final start = XlsxCodec.parseCellRef(bounds[0].trim());
        final end = XlsxCodec.parseCellRef(bounds[1].trim());
        if (start == null || end == null) continue;
        final r1 = start.row < end.row ? start.row : end.row;
        final r2 = start.row > end.row ? start.row : end.row;
        final c1 = start.col < end.col ? start.col : end.col;
        final c2 = start.col > end.col ? start.col : end.col;
        final rowSpan = r2 - r1;
        final colSpan = c2 - c1;
        // Guard each axis before multiplying to avoid int64 overflow bypassing cap.
        if (rowSpan < 0 ||
            colSpan < 0 ||
            rowSpan >= 10000 ||
            colSpan >= 10000 ||
            (rowSpan + 1) * (colSpan + 1) > 10000) {
          continue;
        }
        for (var r = r1; r <= r2; r++) {
          for (var c = c1; c <= c2; c++) {
            final numVal = _numericCellValue(r, c, seen, memo: memo, depth: depth);
            if (numVal != null) out.add(numVal);
          }
        }
      } else {
        final ref = XlsxCodec.parseCellRef(part);
        if (ref != null) {
          final numVal = _numericCellValue(ref.row, ref.col, seen, memo: memo, depth: depth);
          if (numVal != null) out.add(numVal);
        } else {
          final literal = double.tryParse(part);
          if (literal != null && literal.isFinite) out.add(literal);
        }
      }
    }
    return out;
  }

  double? _numericCellValue(
    int r,
    int c,
    Set<String> seen, {
    Map<String, double?>? memo,
    int depth = 0,
  }) {
    if (depth > _maxFormulaDepth) return null;
    final key = '$r:$c';
    if (seen.contains(key)) return null;
    if (memo != null && memo.containsKey(key)) return memo[key];
    final raw = cellAt(r, c).trim();
    if (raw.isEmpty) return null;
    final double? val;
    if (raw.startsWith('=')) {
      val = evaluateFormula(
        raw,
        visited: {...seen, key},
        memo: memo,
        depth: depth + 1,
      );
    } else {
      final cleaned = raw.replaceAll(',', '');
      final parsed = double.tryParse(cleaned);
      val = (parsed != null && parsed.isFinite) ? parsed : null;
    }
    if (memo != null && memo.length <= _maxFormulaEvaluations) {
      memo[key] = val;
    }
    return val;
  }

  static String _formatNumber(double val) {
    if (!val.isFinite) return '#ERR';
    if (val == val.roundToDouble() && val.abs() < 1e15) {
      return val.toInt().toString();
    }
    return val
        .toStringAsFixed(6)
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }
}

class _ArithmeticEvaluator {
  _ArithmeticEvaluator(this.input, this.sheet, this.seen);

  final String input;
  final ExcelSheetData sheet;
  final Set<String> seen;
  int _pos = 0;

  double? evaluate() {
    try {
      final result = _parseAddSub();
      _skipWhitespace();
      if (_pos != input.length || result == null || !result.isFinite) {
        return null;
      }
      return result;
    } catch (_) {
      return null;
    }
  }

  void _skipWhitespace() {
    while (_pos < input.length &&
        (input.codeUnitAt(_pos) == 32 || input.codeUnitAt(_pos) == 9)) {
      _pos++;
    }
  }

  double? _parseAddSub() {
    var left = _parseMulDiv();
    if (left == null) return null;
    while (true) {
      _skipWhitespace();
      if (_pos >= input.length) break;
      final ch = input[_pos];
      if (ch == '+' || ch == '-') {
        _pos++;
        final right = _parseMulDiv();
        if (right == null) return null;
        left = ch == '+' ? left! + right : left! - right;
      } else {
        break;
      }
    }
    return left;
  }

  double? _parseMulDiv() {
    var left = _parsePrimary();
    if (left == null) return null;
    while (true) {
      _skipWhitespace();
      if (_pos >= input.length) break;
      final ch = input[_pos];
      if (ch == '*' || ch == '/') {
        _pos++;
        final right = _parsePrimary();
        if (right == null) return null;
        if (ch == '/') {
          if (right == 0) return null;
          left = left! / right;
        } else {
          left = left! * right;
        }
      } else {
        break;
      }
    }
    return left;
  }

  double? _parsePrimary() {
    _skipWhitespace();
    if (_pos >= input.length) return null;
    final ch = input[_pos];
    if (ch == '-') {
      _pos++;
      final v = _parsePrimary();
      return v == null ? null : -v;
    }
    if (ch == '+') {
      _pos++;
      return _parsePrimary();
    }
    if (ch == '(') {
      _pos++;
      final v = _parseAddSub();
      _skipWhitespace();
      if (_pos >= input.length || input[_pos] != ')') return null;
      _pos++;
      return v;
    }

    final start = _pos;
    while (_pos < input.length &&
        RegExp(r'[A-Za-z0-9.$]').hasMatch(input[_pos])) {
      _pos++;
    }
    if (_pos == start) return null;
    final token = input.substring(start, _pos).replaceAll('\$', '');
    final ref = XlsxCodec.parseCellRef(token);
    if (ref != null) {
      final refKey = '${ref.row}:${ref.col}';
      if (seen.contains(refKey)) return null;
      final raw = sheet.cellAt(ref.row, ref.col).trim();
      if (raw.isEmpty) return 0;
      return sheet._numericCellValue(ref.row, ref.col, seen);
    }
    return double.tryParse(token);
  }
}

class ExcelWorkbook {
  ExcelWorkbook({required this.sheets, this.title});

  final List<ExcelSheetData> sheets;
  final String? title;

  factory ExcelWorkbook.empty({String? title}) {
    final sheet = ExcelSheetData(
      name: 'Sheet1',
      rows: List.generate(
        XlsxCodec.defaultRows,
        (_) => List<String>.filled(XlsxCodec.defaultCols, '', growable: true),
      ),
    );
    return ExcelWorkbook(sheets: [sheet], title: title);
  }

  ExcelWorkbook deepCopy() => ExcelWorkbook(
        title: title,
        sheets: sheets.map((s) => s.deepCopy()).toList(),
      );

  bool get anyTruncated => sheets.any((s) => s.truncated);
}

/// Pure-Dart OOXML (`.xlsx` / `.xlsm`) and delimited (`.csv` / `.tsv`) codec
/// built on `archive` and `xml` with strict validation and error handling.
class XlsxCodec {
  static const String xlsxMimeType =
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
  static const String csvMimeType = 'text/csv';
  static const String tsvMimeType = 'text/tab-separated-values';

  static const int defaultRows = 25;
  static const int defaultCols = 10;
  static const int maxEditRows = 500;
  static const int maxEditCols = 50;
  static const int maxXlsxFileBytes = 10 * 1024 * 1024; // 10 MB
  static const int maxDelimitedFileBytes = 5 * 1024 * 1024; // 5 MB

  static bool isDelimitedExtension(String fileName) {
    final lower = fileName.toLowerCase();
    return lower.endsWith('.csv') || lower.endsWith('.tsv');
  }

  static bool isTsvExtension(String fileName) =>
      fileName.toLowerCase().endsWith('.tsv');

  static bool isSpreadsheetMimeOrName({
    String? mimeType,
    required String fileName,
  }) {
    final lowerName = fileName.toLowerCase();
    final lowerMime = (mimeType ?? '').toLowerCase();
    return lowerName.endsWith('.xlsx') ||
        lowerName.endsWith('.xlsm') ||
        lowerName.endsWith('.csv') ||
        lowerName.endsWith('.tsv') ||
        lowerMime == xlsxMimeType ||
        lowerMime == csvMimeType ||
        lowerMime == tsvMimeType ||
        lowerMime.contains('spreadsheetml.sheet');
  }

  static String mimeTypeForFileName(String fileName) {
    final lower = fileName.toLowerCase();
    if (lower.endsWith('.csv')) return csvMimeType;
    if (lower.endsWith('.tsv')) return tsvMimeType;
    return xlsxMimeType;
  }

  static String extensionForFileName(String fileName) {
    final lower = fileName.toLowerCase();
    if (lower.endsWith('.csv')) return '.csv';
    if (lower.endsWith('.tsv')) return '.tsv';
    return '.xlsx';
  }

  static String ensureSpreadsheetExtension(
    String rawName, {
    String extension = '.xlsx',
  }) =>
      OfficeFileUtils.sanitizeFileName(
        rawName,
        defaultStem: 'Untitled spreadsheet',
        extension: extension,
      );

  static String stripSpreadsheetExtension(String fileName) {
    for (final ext in const ['.xlsx', '.xlsm', '.csv', '.tsv']) {
      if (fileName.toLowerCase().endsWith(ext)) {
        return fileName.substring(0, fileName.length - ext.length);
      }
    }
    return fileName;
  }

  static String sanitizeSheetName(String raw, {required Set<String> taken}) {
    var name = raw
        .replaceAll(RegExp(r'[\\/?*\[\]:\x00-\x1F]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (name.isEmpty) name = 'Sheet';
    if (name.length > 31) name = name.substring(0, 31).trimRight();
    if (name.isEmpty) name = 'Sheet';

    var candidate = name;
    var suffix = 2;
    while (taken.contains(candidate.toLowerCase())) {
      final tag = ' $suffix';
      final baseMax = 31 - tag.length;
      final base = name.length > baseMax ? name.substring(0, baseMax) : name;
      candidate = '$base$tag';
      suffix++;
    }
    taken.add(candidate.toLowerCase());
    return candidate;
  }

  static String columnName(int index) {
    var n = index + 1;
    final chars = <int>[];
    while (n > 0) {
      final rem = (n - 1) % 26;
      chars.add(65 + rem);
      n = (n - 1) ~/ 26;
    }
    return String.fromCharCodes(chars.reversed);
  }

  static ({int row, int col})? parseCellRef(String ref) {
    final m = RegExp(r'^([A-Za-z]+)(\d+)$').firstMatch(ref.trim());
    if (m == null) return null;
    final colStr = m.group(1)!.toUpperCase();
    final rowNum = int.tryParse(m.group(2)!);
    if (rowNum == null || rowNum <= 0) return null;
    if (colStr.length > 6) return null;
    var col = 0;
    for (var i = 0; i < colStr.length; i++) {
      col = col * 26 + (colStr.codeUnitAt(i) - 64);
    }
    if (col <= 0) return null;
    return (row: rowNum - 1, col: col - 1);
  }

  static int maxBytesForFile(String fileName) =>
      isDelimitedExtension(fileName) ? maxDelimitedFileBytes : maxXlsxFileBytes;

  static void checkSizeLimit(String fileName, int sizeBytes) {
    final limit = maxBytesForFile(fileName);
    if (sizeBytes > limit) {
      final sizeMb = (sizeBytes / (1024 * 1024)).toStringAsFixed(1);
      final limitMb = (limit / (1024 * 1024)).toStringAsFixed(0);
      throw ExcelTooLargeException(
        'This spreadsheet ($sizeMb MB) is too large to open in-app. '
        'The editor supports files up to $limitMb MB. '
        'Save it to your device to open it in Excel, Google Sheets, or LibreOffice.',
      );
    }
  }

  static Future<ExcelWorkbook> parseFile(File file) async {
    final path = file.path;
    final length = await file.length();
    checkSizeLimit(path, length);
    return Isolate.run(() {
      final bytes = File(path).readAsBytesSync();
      checkSizeLimit(path, bytes.length);
      return parseBytes(bytes, fileName: path);
    });
  }

  static ExcelWorkbook parseBytes(
    List<int> bytes, {
    String fileName = 'spreadsheet.xlsx',
  }) {
    checkSizeLimit(fileName, bytes.length);
    if (bytes.isEmpty) {
      return ExcelWorkbook.empty();
    }
    final lower = fileName.toLowerCase();
    if (lower.endsWith('.tsv')) {
      return _parseDelimited(
        utf8.decode(bytes, allowMalformed: true),
        delimiter: '\t',
        sheetName: 'Sheet1',
      );
    }
    if (lower.endsWith('.csv')) {
      return _parseDelimited(
        utf8.decode(bytes, allowMalformed: true),
        delimiter: ',',
        sheetName: 'Sheet1',
      );
    }

    if (OfficeFileUtils.isLegacyOle2Binary(bytes)) {
      throw const FormatException(
        'Legacy binary .xls format is not supported in-app. Convert it to .xlsx or save it to your device.',
      );
    }
    if (!OfficeFileUtils.looksLikeZip(bytes)) {
      throw const FormatException(
        'This file is not a valid Excel (.xlsx) archive. It may be corrupted or in a different format.',
      );
    }
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (e) {
      if (e is ArchiveException ||
          e is RangeError ||
          e is StateError ||
          e is FormatException) {
        throw const FormatException(
          'Could not decompress this Excel (.xlsx) file. The archive may be corrupted or truncated.',
        );
      }
      rethrow;
    }
    OfficeFileUtils.checkArchiveSafety(archive, formatLabel: 'Excel (.xlsx)');
    return _parseXlsxArchive(archive);
  }

  static ExcelWorkbook _parseDelimited(
    String text, {
    required String delimiter,
    required String sheetName,
  }) {
    final rows = <List<String>>[];
    var row = <String>[];
    final field = StringBuffer();
    var inQuotes = false;
    var totalRows = 0;
    var totalCols = 0;
    var hitRowCap = false;

    var rowColCount = 0;

    void pushField() {
      if (row.length < maxEditCols) {
        row.add(field.toString());
      }
      rowColCount++;
      field.clear();
    }

    void finishRow() {
      pushField();
      if (rowColCount > totalCols) totalCols = rowColCount;
      final hasData = row.any((c) => c.isNotEmpty);
      if (hasData || totalRows > 0) {
        totalRows++;
        if (rows.length < maxEditRows) {
          rows.add(row);
        } else {
          hitRowCap = true;
        }
      }
      row = <String>[];
      rowColCount = 0;
    }

    final len = text.length;
    var i = 0;
    for (; i < len; i++) {
      final ch = text[i];
      if (inQuotes) {
        if (ch == '"') {
          if (i + 1 < len && text[i + 1] == '"') {
            if (!hitRowCap && row.length < maxEditCols) field.write('"');
            i++;
          } else {
            inQuotes = false;
          }
        } else if (!hitRowCap && row.length < maxEditCols) {
          field.write(ch);
        }
      } else if (ch == '"') {
        inQuotes = true;
      } else if (ch == delimiter) {
        pushField();
      } else if (ch == '\r') {
        if (i + 1 < len && text[i + 1] == '\n') i++;
        finishRow();
        if (hitRowCap) {
          i++;
          break;
        }
      } else if (ch == '\n') {
        finishRow();
        if (hitRowCap) {
          i++;
          break;
        }
      } else if (!hitRowCap && row.length < maxEditCols) {
        field.write(ch);
      }
    }

    if (hitRowCap) {
      var lineHasChars = false;
      for (; i < len; i++) {
        final code = text.codeUnitAt(i);
        if (code == 10) {
          if (lineHasChars) totalRows++;
          lineHasChars = false;
        } else if (code != 13 && code != 32 && code != 9) {
          lineHasChars = true;
        }
      }
      if (lineHasChars) totalRows++;
    } else if (field.isNotEmpty || row.isNotEmpty) {
      finishRow();
    }

    while (rows.isNotEmpty && rows.last.every((c) => c.isEmpty)) {
      rows.removeLast();
      if (!hitRowCap && totalRows > rows.length) totalRows = rows.length;
    }

    final truncated = totalRows > maxEditRows || totalCols > maxEditCols;
    final sheet = ExcelSheetData(
      name: sheetName,
      rows: rows,
      totalRows: totalRows,
      totalCols: totalCols,
      truncated: truncated,
    );
    if (!truncated) {
      sheet.ensureDimensions(
        sheet.rows.length < defaultRows ? defaultRows : sheet.rows.length,
        sheet.colCount < defaultCols ? defaultCols : sheet.colCount,
      );
    } else {
      final clip = totalCols.clamp(0, maxEditCols);
      sheet.ensureDimensions(sheet.rows.length, clip);
    }
    return ExcelWorkbook(sheets: [sheet]);
  }

  static ExcelWorkbook _parseXlsxArchive(Archive archive) {
    final entries = <String, ArchiveFile>{};
    for (final file in archive) {
      if (file.isFile) {
        entries[file.name.replaceAll('\\', '/')] = file;
      }
    }

    String? title;
    final coreFile = entries['docProps/core.xml'];
    if (coreFile != null) {
      try {
        final coreDoc = XmlDocument.parse(_readEntry(coreFile, 'docProps/core.xml'));
        for (final el in coreDoc.descendants.whereType<XmlElement>()) {
          if (el.localName == 'title' && el.innerText.trim().isNotEmpty) {
            title = el.innerText.trim();
            break;
          }
        }
      } catch (_) {}
    }

    final sharedStrings = <String>[];
    final ssFile = entries['xl/sharedStrings.xml'];
    if (ssFile != null) {
      try {
        final ssDoc = XmlDocument.parse(_readEntry(ssFile, 'shared strings'));
        for (final si in ssDoc.descendants.whereType<XmlElement>().where((e) => e.localName == 'si')) {
          final buf = StringBuffer();
          for (final t in si.descendants.whereType<XmlElement>().where((e) => e.localName == 't')) {
            buf.write(t.innerText);
          }
          sharedStrings.add(buf.toString());
        }
      } on XmlException {
        throw const FormatException(
          'This Excel file contains a malformed shared strings table.',
        );
      }
    }

    final relTargets = <String, String>{};
    final relsFile = entries['xl/_rels/workbook.xml.rels'];
    if (relsFile != null) {
      try {
        final relsDoc = XmlDocument.parse(_readEntry(relsFile, 'workbook relationships'));
        for (final rel in relsDoc.descendants.whereType<XmlElement>().where((e) => e.localName == 'Relationship')) {
          final id = rel.getAttribute('Id');
          var target = rel.getAttribute('Target');
          if (id == null || target == null) continue;
          target = target.replaceAll('\\', '/');
          if (target.startsWith('/')) {
            target = target.substring(1);
          } else if (!target.startsWith('xl/')) {
            target = 'xl/$target';
          }
          relTargets[id] = target;
        }
      } catch (_) {}
    }

    final sheetDefs = <({String name, String path})>[];
    final wbFile = entries['xl/workbook.xml'];
    if (wbFile != null) {
      final XmlDocument wbDoc;
      try {
        wbDoc = XmlDocument.parse(_readEntry(wbFile, 'workbook index'));
      } on XmlException {
        throw const FormatException(
          'This Excel file contains malformed workbook XML.',
        );
      }
      for (final sheetEl in wbDoc.descendants.whereType<XmlElement>().where((e) => e.localName == 'sheet')) {
        final name = sheetEl.getAttribute('name') ?? 'Sheet';
        String? rid;
        for (final a in sheetEl.attributes) {
          if (a.localName == 'id') {
            rid = a.value;
            break;
          }
        }
        final path = rid != null ? relTargets[rid] : null;
        if (path != null && entries.containsKey(path)) {
          sheetDefs.add((name: name, path: path));
        }
      }
    }

    if (sheetDefs.isEmpty) {
      final wsKeys = entries.keys
          .where((k) => k.startsWith('xl/worksheets/') && k.endsWith('.xml'))
          .toList()
        ..sort();
      for (var i = 0; i < wsKeys.length; i++) {
        sheetDefs.add((name: 'Sheet${i + 1}', path: wsKeys[i]));
      }
    }

    if (sheetDefs.isEmpty) {
      throw const FormatException('No readable worksheets found in this Excel file.');
    }

    final sheets = <ExcelSheetData>[];
    for (final def in sheetDefs) {
      final wsFile = entries[def.path]!;
      final XmlDocument wsDoc;
      try {
        wsDoc = XmlDocument.parse(_readEntry(wsFile, 'sheet "${def.name}"'));
      } on XmlException {
        throw FormatException(
          'Worksheet "${def.name}" contains malformed XML and could not be opened.',
        );
      }
      sheets.add(_parseWorksheet(def.name, wsDoc, sharedStrings));
    }

    return ExcelWorkbook(sheets: sheets, title: title);
  }

  static ExcelSheetData _parseWorksheet(
    String name,
    XmlDocument doc,
    List<String> sharedStrings,
  ) {
    final rowMap = <int, Map<int, String>>{};
    var maxRow = 0;
    var maxCol = 0;
    var fallbackRow = 0;

    for (final rowEl in doc.descendants.whereType<XmlElement>().where((e) => e.localName == 'row')) {
      final rowAttr = rowEl.getAttribute('r');
      final rIdx = (rowAttr != null ? (int.tryParse(rowAttr) ?? (fallbackRow + 1)) : (fallbackRow + 1)) - 1;
      fallbackRow = rIdx + 1;
      if (rIdx < 0) continue;

      Map<int, String>? cells;
      var rowHasData = false;
      var fallbackCol = 0;

      for (final cEl in rowEl.childElements.where((e) => e.localName == 'c')) {
        final ref = cEl.getAttribute('r');
        final parsedRef = ref != null ? parseCellRef(ref) : null;
        final cIdx = parsedRef != null ? parsedRef.col : fallbackCol;
        fallbackCol = cIdx + 1;
        if (cIdx < 0) continue;

        final fEl = cEl.childElements.where((e) => e.localName == 'f').firstOrNull;
        final formula = fEl?.innerText.trim();
        if (formula != null && formula.isNotEmpty) {
          rowHasData = true;
          if (rIdx + 1 > maxRow) maxRow = rIdx + 1;
          if (cIdx + 1 > maxCol) maxCol = cIdx + 1;
          if (rIdx < maxEditRows && cIdx < maxEditCols) {
            cells ??= rowMap.putIfAbsent(rIdx, () => <int, String>{});
            cells[cIdx] = formula.startsWith('=') ? formula : '=$formula';
          }
          continue;
        }

        final type = cEl.getAttribute('t');
        String value = '';
        if (type == 's') {
          final v = cEl.childElements.where((e) => e.localName == 'v').firstOrNull?.innerText;
          final idx = v == null ? null : int.tryParse(v);
          if (idx != null && idx >= 0 && idx < sharedStrings.length) {
            value = sharedStrings[idx];
          }
        } else if (type == 'inlineStr') {
          final isEl = cEl.childElements.where((e) => e.localName == 'is').firstOrNull;
          if (isEl != null) {
            final buf = StringBuffer();
            for (final t in isEl.descendants.whereType<XmlElement>().where((e) => e.localName == 't')) {
              buf.write(t.innerText);
            }
            value = buf.toString();
          }
        } else if (type == 'b') {
          final v = cEl.childElements.where((e) => e.localName == 'v').firstOrNull?.innerText;
          value = v == '1' ? 'TRUE' : 'FALSE';
        } else {
          value = cEl.childElements.where((e) => e.localName == 'v').firstOrNull?.innerText ?? '';
        }

        // Ignore empty styled cells so Excel's blank formatted trailing rows/cols
        // never falsely lock a small workbook into read-only mode.
        if (value.isNotEmpty) {
          rowHasData = true;
          if (rIdx + 1 > maxRow) maxRow = rIdx + 1;
          if (cIdx + 1 > maxCol) maxCol = cIdx + 1;
          if (rIdx < maxEditRows && cIdx < maxEditCols) {
            cells ??= rowMap.putIfAbsent(rIdx, () => <int, String>{});
            cells[cIdx] = value;
          }
        }
      }
      if (!rowHasData) continue;
    }

    final truncated = maxRow > maxEditRows || maxCol > maxEditCols;
    final clippedRows = maxRow.clamp(0, maxEditRows);
    final clippedCols = maxCol.clamp(0, maxEditCols);
    final gridRows = List.generate(
      clippedRows,
      (r) {
        final cells = rowMap[r];
        return List.generate(
          clippedCols,
          (c) => cells?[c] ?? '',
          growable: true,
        );
      },
      growable: true,
    );

    final sheet = ExcelSheetData(
      name: name,
      rows: gridRows,
      totalRows: maxRow,
      totalCols: maxCol,
      truncated: truncated,
    );
    if (!truncated) {
      sheet.ensureDimensions(
        sheet.rows.length < defaultRows ? defaultRows : sheet.rows.length,
        sheet.colCount < defaultCols ? defaultCols : sheet.colCount,
      );
    }
    return sheet;
  }

  static String _readEntry(ArchiveFile entry, String label) {
    if (entry.size > OfficeFileUtils.maxEntryUncompressedBytes) {
      final mb = (entry.size / (1024 * 1024)).toStringAsFixed(1);
      throw ExcelTooLargeException(
        'This spreadsheet contains data too large to open ($label is $mb MB uncompressed).',
      );
    }
    final bytes = entry.readBytes();
    if (bytes == null) return '';
    if (bytes.length > OfficeFileUtils.maxEntryUncompressedBytes) {
      final mb = (bytes.length / (1024 * 1024)).toStringAsFixed(1);
      throw ExcelTooLargeException(
        'This spreadsheet contains data too large to open ($label is $mb MB uncompressed).',
      );
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  static Future<Uint8List> encodeAsync(
    ExcelWorkbook workbook, {
    required String fileName,
  }) {
    return Isolate.run(() {
      final lower = fileName.toLowerCase();
      if (lower.endsWith('.csv')) {
        if (workbook.sheets.isEmpty) return Uint8List(0);
        return Uint8List.fromList(utf8.encode(encodeDelimited(workbook.sheets.first, delimiter: ',')));
      }
      if (lower.endsWith('.tsv')) {
        if (workbook.sheets.isEmpty) return Uint8List(0);
        return Uint8List.fromList(utf8.encode(encodeDelimited(workbook.sheets.first, delimiter: '\t')));
      }
      return encodeXlsx(workbook);
    });
  }

  static String encodeDelimited(ExcelSheetData sheet, {required String delimiter}) {
    final trimmed = sheet.trimmedRows();
    if (trimmed.isEmpty) return '';
    final buf = StringBuffer();
    for (final row in trimmed) {
      for (var c = 0; c < row.length; c++) {
        if (c > 0) buf.write(delimiter);
        final val = row[c];
        final needsQuote = val.contains(delimiter) ||
            val.contains('"') ||
            val.contains('\n') ||
            val.contains('\r');
        if (needsQuote) {
          buf.write('"${val.replaceAll('"', '""')}"');
        } else {
          buf.write(val);
        }
      }
      buf.write('\n');
    }
    return buf.toString();
  }

  static Uint8List encodeXlsx(ExcelWorkbook workbook) {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final sourceSheets = workbook.sheets.isEmpty
        ? [ExcelWorkbook.empty().sheets.first]
        : workbook.sheets;

    final takenNames = <String>{};
    final safeNames = sourceSheets
        .map((s) => sanitizeSheetName(s.name, taken: takenNames))
        .toList();

    final archive = Archive();
    void addUtf8(String path, String content) {
      final b = utf8.encode(content);
      archive.addFile(ArchiveFile(path, b.length, b));
    }

    addUtf8('[Content_Types].xml', _buildContentTypesXml(sourceSheets.length));
    addUtf8('_rels/.rels', _buildRootRelsXml());
    addUtf8('xl/workbook.xml', _buildWorkbookXml(safeNames));
    addUtf8('xl/_rels/workbook.xml.rels', _buildWorkbookRelsXml(sourceSheets.length));
    addUtf8('xl/styles.xml', _buildStylesXml());
    for (var i = 0; i < sourceSheets.length; i++) {
      addUtf8(
        'xl/worksheets/sheet${i + 1}.xml',
        _buildWorksheetXml(sourceSheets[i]),
      );
    }
    addUtf8('docProps/core.xml', _buildCoreXml(workbook.title ?? 'Workbook', nowIso));
    addUtf8('docProps/app.xml', _buildAppXml(safeNames));

    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  static String _buildContentTypesXml(int sheetCount) {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'Types',
      attributes: {
        'xmlns': 'http://schemas.openxmlformats.org/package/2006/content-types',
      },
      nest: () {
        b.element('Default', attributes: {
          'Extension': 'rels',
          'ContentType': 'application/vnd.openxmlformats-package.relationships+xml',
        });
        b.element('Default', attributes: {
          'Extension': 'xml',
          'ContentType': 'application/xml',
        });
        b.element('Override', attributes: {
          'PartName': '/xl/workbook.xml',
          'ContentType':
              'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml',
        });
        b.element('Override', attributes: {
          'PartName': '/xl/styles.xml',
          'ContentType':
              'application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml',
        });
        for (var i = 1; i <= sheetCount; i++) {
          b.element('Override', attributes: {
            'PartName': '/xl/worksheets/sheet$i.xml',
            'ContentType':
                'application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml',
          });
        }
        b.element('Override', attributes: {
          'PartName': '/docProps/core.xml',
          'ContentType': 'application/vnd.openxmlformats-package.core-properties+xml',
        });
        b.element('Override', attributes: {
          'PartName': '/docProps/app.xml',
          'ContentType':
              'application/vnd.openxmlformats-officedocument.extended-properties+xml',
        });
      },
    );
    return b.buildDocument().toXmlString();
  }

  static String _buildRootRelsXml() {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'Relationships',
      attributes: {
        'xmlns': 'http://schemas.openxmlformats.org/package/2006/relationships',
      },
      nest: () {
        b.element('Relationship', attributes: {
          'Id': 'rId1',
          'Type':
              'http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument',
          'Target': 'xl/workbook.xml',
        });
        b.element('Relationship', attributes: {
          'Id': 'rId2',
          'Type':
              'http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties',
          'Target': 'docProps/core.xml',
        });
        b.element('Relationship', attributes: {
          'Id': 'rId3',
          'Type':
              'http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties',
          'Target': 'docProps/app.xml',
        });
      },
    );
    return b.buildDocument().toXmlString();
  }

  static String _buildWorkbookXml(List<String> sheetNames) {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'workbook',
      attributes: {
        'xmlns': 'http://schemas.openxmlformats.org/spreadsheetml/2006/main',
        'xmlns:r':
            'http://schemas.openxmlformats.org/officeDocument/2006/relationships',
      },
      nest: () {
        b.element('sheets', nest: () {
          for (var i = 0; i < sheetNames.length; i++) {
            b.element('sheet', attributes: {
              'name': sheetNames[i],
              'sheetId': '${i + 1}',
              'r:id': 'rId${i + 1}',
            });
          }
        });
      },
    );
    return b.buildDocument().toXmlString();
  }

  static String _buildWorkbookRelsXml(int sheetCount) {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'Relationships',
      attributes: {
        'xmlns': 'http://schemas.openxmlformats.org/package/2006/relationships',
      },
      nest: () {
        for (var i = 1; i <= sheetCount; i++) {
          b.element('Relationship', attributes: {
            'Id': 'rId$i',
            'Type':
                'http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet',
            'Target': 'worksheets/sheet$i.xml',
          });
        }
        b.element('Relationship', attributes: {
          'Id': 'rId${sheetCount + 1}',
          'Type':
              'http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles',
          'Target': 'styles.xml',
        });
      },
    );
    return b.buildDocument().toXmlString();
  }

  static String _buildStylesXml() {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'styleSheet',
      attributes: {
        'xmlns': 'http://schemas.openxmlformats.org/spreadsheetml/2006/main',
      },
      nest: () {
        b.element('fonts', attributes: {'count': '2'}, nest: () {
          b.element('font', nest: () {
            b.element('sz', attributes: {'val': '11'});
            b.element('name', attributes: {'val': 'Calibri'});
          });
          b.element('font', nest: () {
            b.element('b');
            b.element('sz', attributes: {'val': '11'});
            b.element('name', attributes: {'val': 'Calibri'});
          });
        });
        b.element('fills', attributes: {'count': '2'}, nest: () {
          b.element('fill', nest: () {
            b.element('patternFill', attributes: {'patternType': 'none'});
          });
          b.element('fill', nest: () {
            b.element('patternFill', attributes: {'patternType': 'gray125'});
          });
        });
        b.element('borders', attributes: {'count': '1'}, nest: () {
          b.element('border', nest: () {
            b.element('left');
            b.element('right');
            b.element('top');
            b.element('bottom');
            b.element('diagonal');
          });
        });
        b.element('cellStyleXfs', attributes: {'count': '1'}, nest: () {
          b.element('xf', attributes: {
            'numFmtId': '0',
            'fontId': '0',
            'fillId': '0',
            'borderId': '0',
          });
        });
        b.element('cellXfs', attributes: {'count': '2'}, nest: () {
          b.element('xf', attributes: {
            'numFmtId': '0',
            'fontId': '0',
            'fillId': '0',
            'borderId': '0',
            'xfId': '0',
          });
          b.element('xf', attributes: {
            'numFmtId': '0',
            'fontId': '1',
            'fillId': '0',
            'borderId': '0',
            'xfId': '0',
            'applyFont': '1',
          });
        });
      },
    );
    return b.buildDocument().toXmlString();
  }

  static String _buildWorksheetXml(ExcelSheetData sheet) {
    final trimmed = sheet.trimmedRows();
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'worksheet',
      attributes: {
        'xmlns': 'http://schemas.openxmlformats.org/spreadsheetml/2006/main',
      },
      nest: () {
        b.element('sheetData', nest: () {
          for (var r = 0; r < trimmed.length; r++) {
            final row = trimmed[r];
            if (row.every((c) => c.isEmpty)) continue;
            b.element('row', attributes: {'r': '${r + 1}'}, nest: () {
              for (var c = 0; c < row.length; c++) {
                final raw = row[c];
                if (raw.isEmpty) continue;
                final ref = '${columnName(c)}${r + 1}';

                if (raw.startsWith('=') && raw.length > 1) {
                  final computed = sheet.evaluateFormula(raw, visited: {'$r:$c'});
                  b.element('c', attributes: {'r': ref}, nest: () {
                    b.element('f', nest: raw.substring(1));
                    if (computed != null && computed.isFinite) {
                      b.element('v', nest: computed.toString());
                    }
                  });
                  continue;
                }

                final upper = raw.toUpperCase();
                if (upper == 'TRUE' || upper == 'FALSE') {
                  b.element('c', attributes: {'r': ref, 't': 'b'}, nest: () {
                    b.element('v', nest: upper == 'TRUE' ? '1' : '0');
                  });
                  continue;
                }

                final asNum = num.tryParse(raw);
                final isNumericLiteral = raw == '0' ||
                    (asNum != null &&
                        asNum.isFinite &&
                        raw == raw.trim() &&
                        (!raw.startsWith('0') || raw.startsWith('0.')) &&
                        !raw.startsWith('-00'));
                if (isNumericLiteral) {
                  b.element('c', attributes: {'r': ref}, nest: () {
                    b.element('v', nest: raw);
                  });
                  continue;
                }

                b.element('c', attributes: {'r': ref, 't': 'inlineStr'}, nest: () {
                  b.element('is', nest: () {
                    b.element(
                      't',
                      attributes: {'xml:space': 'preserve'},
                      nest: raw,
                    );
                  });
                });
              }
            });
          }
        });
      },
    );
    return b.buildDocument().toXmlString();
  }

  static String _buildCoreXml(String title, String isoTime) {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'cp:coreProperties',
      attributes: {
        'xmlns:cp':
            'http://schemas.openxmlformats.org/package/2006/metadata/core-properties',
        'xmlns:dc': 'http://purl.org/dc/elements/1.1/',
        'xmlns:dcterms': 'http://purl.org/dc/terms/',
        'xmlns:xsi': 'http://www.w3.org/2001/XMLSchema-instance',
      },
      nest: () {
        b.element('dc:title', nest: title);
        b.element('dc:creator', nest: 'FerroGram');
        b.element('cp:lastModifiedBy', nest: 'FerroGram');
        b.element('dcterms:created', attributes: {'xsi:type': 'dcterms:W3CDTF'}, nest: isoTime);
        b.element('dcterms:modified', attributes: {'xsi:type': 'dcterms:W3CDTF'}, nest: isoTime);
      },
    );
    return b.buildDocument().toXmlString();
  }

  static String _buildAppXml(List<String> sheetNames) {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'Properties',
      attributes: {
        'xmlns':
            'http://schemas.openxmlformats.org/officeDocument/2006/extended-properties',
      },
      nest: () {
        b.element('Application', nest: 'FerroGram');
        b.element('HeadingPairs', nest: () {
          b.element('vt:vector', attributes: {
            'xmlns:vt':
                'http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes',
            'size': '2',
            'baseType': 'variant',
          }, nest: () {
            b.element('vt:variant', nest: () => b.element('vt:lpstr', nest: 'Worksheets'));
            b.element('vt:variant', nest: () => b.element('vt:i4', nest: '${sheetNames.length}'));
          });
        });
      },
    );
    return b.buildDocument().toXmlString();
  }
}
