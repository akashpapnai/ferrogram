import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import 'office_file_utils.dart';

class SpreadsheetTooLargeException implements Exception {
  const SpreadsheetTooLargeException(this.message);
  final String message;

  @override
  String toString() => message;
}

class SpreadsheetSheet {
  const SpreadsheetSheet({
    required this.name,
    required this.rows,
    required this.totalRows,
    required this.totalCols,
    required this.truncated,
  });

  final String name;
  final List<List<String>> rows;
  final int totalRows;
  final int totalCols;
  final bool truncated;
}

class SpreadsheetWorkbook {
  const SpreadsheetWorkbook({required this.sheets});
  final List<SpreadsheetSheet> sheets;
}

/// Pure-Dart `.xlsx`, `.xlsm`, `.csv`, and `.tsv` reader built on the already-bundled
/// `archive` and `xml` packages. Parsing runs in a background isolate with strict
/// file-size and uncompressed-entry guards so large workbooks never freeze the UI.
class SpreadsheetParser {
  static const int maxPreviewRows = 500;
  static const int maxPreviewCols = 50;

  /// Hard file-size caps so oversized files fail fast with a friendly message
  /// instead of freezing the UI or exhausting memory.
  static const int maxXlsxFileBytes = 10 * 1024 * 1024; // 10 MB
  static const int maxDelimitedFileBytes = 5 * 1024 * 1024; // 5 MB

  /// Guard against ZIP-bomb / heavily compressed XML sheets (e.g. a 3 MB .xlsx
  /// whose sheet1.xml expands to 200 MB).
  static const int maxEntryUncompressedBytes = 24 * 1024 * 1024; // 24 MB

  /// Returns whether [fileName] is a supported spreadsheet extension.
  static bool isDelimitedExtension(String fileName) {
    final lower = fileName.toLowerCase();
    return lower.endsWith('.csv') || lower.endsWith('.tsv');
  }

  static int maxBytesForFile(String fileName) =>
      isDelimitedExtension(fileName) ? maxDelimitedFileBytes : maxXlsxFileBytes;

  /// Throws [SpreadsheetTooLargeException] before downloading or parsing when
  /// the known file size exceeds preview limits.
  static void checkSizeLimit(String fileName, int sizeBytes) {
    final limit = maxBytesForFile(fileName);
    if (sizeBytes > limit) {
      final sizeMb = (sizeBytes / (1024 * 1024)).toStringAsFixed(1);
      final limitMb = (limit / (1024 * 1024)).toStringAsFixed(0);
      throw SpreadsheetTooLargeException(
        'This spreadsheet ($sizeMb MB) is too large to preview in-app. '
        'Preview supports files up to $limitMb MB. '
        'Save it to your device to open it in Excel, Google Sheets, or LibreOffice.',
      );
    }
  }

  static Future<SpreadsheetWorkbook> parseFile(File file) async {
    final path = file.path;
    final length = await file.length();
    checkSizeLimit(path, length);

    // Run file reading, ZIP decompression, and XML/CSV parsing off the UI thread.
    return Isolate.run(() => _parsePathSync(path));
  }

  static SpreadsheetWorkbook _parsePathSync(String path) {
    final lower = path.toLowerCase();
    final bytes = File(path).readAsBytesSync();
    checkSizeLimit(path, bytes.length);

    if (lower.endsWith('.xlsx') || lower.endsWith('.xlsm')) {
      return _parseXlsx(bytes);
    }
    if (lower.endsWith('.tsv')) {
      final text = utf8.decode(bytes, allowMalformed: true);
      return _parseDelimited(text, delimiter: '\t', sheetName: 'Sheet1');
    }
    if (lower.endsWith('.csv')) {
      final text = utf8.decode(bytes, allowMalformed: true);
      return _parseDelimited(text, delimiter: ',', sheetName: 'Sheet1');
    }
    throw const FormatException('Unsupported spreadsheet format.');
  }

  static SpreadsheetWorkbook _parseDelimited(
    String text, {
    required String delimiter,
    required String sheetName,
  }) {
    final previewRows = <List<String>>[];
    var row = <String>[];
    final field = StringBuffer();
    var inQuotes = false;
    var totalRows = 0;
    var totalCols = 0;
    var hitRowCap = false;

    var rowColCount = 0;

    void pushField() {
      if (row.length < maxPreviewCols) {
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
        if (previewRows.length < maxPreviewRows) {
          previewRows.add(row);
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
            if (!hitRowCap && row.length < maxPreviewCols) {
              field.write('"');
            }
            i++;
          } else {
            inQuotes = false;
          }
        } else if (!hitRowCap && row.length < maxPreviewCols) {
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
      } else if (!hitRowCap && row.length < maxPreviewCols) {
        field.write(ch);
      }
    }

    if (hitRowCap) {
      // Fast-count remaining non-empty lines without building cell strings.
      var lineHasChars = false;
      for (; i < len; i++) {
        final code = text.codeUnitAt(i);
        if (code == 10 /* \n */) {
          if (lineHasChars) totalRows++;
          lineHasChars = false;
        } else if (code != 13 /* \r */ && code != 32 && code != 9) {
          lineHasChars = true;
        }
      }
      if (lineHasChars) totalRows++;
    } else if (field.isNotEmpty || row.isNotEmpty) {
      finishRow();
    }

    // Trim trailing completely empty preview rows.
    while (previewRows.isNotEmpty && previewRows.last.every((c) => c.isEmpty)) {
      previewRows.removeLast();
      if (!hitRowCap && totalRows > previewRows.length) {
        totalRows = previewRows.length;
      }
    }

    final clippedCols = totalCols > maxPreviewCols ? maxPreviewCols : totalCols;
    final normalizedRows = previewRows.map((r) {
      final out = r.length > clippedCols ? r.sublist(0, clippedCols) : [...r];
      while (out.length < clippedCols) {
        out.add('');
      }
      return out;
    }).toList();

    return SpreadsheetWorkbook(
      sheets: [
        SpreadsheetSheet(
          name: sheetName,
          rows: normalizedRows,
          totalRows: totalRows,
          totalCols: totalCols,
          truncated: totalRows > maxPreviewRows || totalCols > maxPreviewCols,
        ),
      ],
    );
  }

  static String _readZipEntryText(ArchiveFile entry, String label) {
    if (entry.size > maxEntryUncompressedBytes) {
      final mb = (entry.size / (1024 * 1024)).toStringAsFixed(1);
      throw SpreadsheetTooLargeException(
        'This spreadsheet contains data too large to preview ($label is $mb MB uncompressed). '
        'Save it to your device to open it in a dedicated spreadsheet app.',
      );
    }
    final bytes = entry.readBytes();
    if (bytes == null) return '';
    if (bytes.length > maxEntryUncompressedBytes) {
      final mb = (bytes.length / (1024 * 1024)).toStringAsFixed(1);
      throw SpreadsheetTooLargeException(
        'This spreadsheet contains data too large to preview ($label is $mb MB uncompressed). '
        'Save it to your device to open it in a dedicated spreadsheet app.',
      );
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  static SpreadsheetWorkbook _parseXlsx(List<int> bytes) {
    if (OfficeFileUtils.isLegacyOle2Binary(bytes)) {
      throw const FormatException(
        'Legacy binary .xls format is not supported in-app. Convert it to .xlsx or save it to your device.',
      );
    }
    if (!OfficeFileUtils.looksLikeZip(bytes)) {
      throw const FormatException(
        'This file is not a valid spreadsheet archive.',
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
          'Could not decompress this spreadsheet archive. It may be corrupted or truncated.',
        );
      }
      rethrow;
    }
    OfficeFileUtils.checkArchiveSafety(archive, formatLabel: 'spreadsheet');
    final entries = <String, ArchiveFile>{};
    for (final file in archive) {
      if (file.isFile) {
        entries[file.name.replaceAll('\\', '/')] = file;
      }
    }

    // 1. Parse shared strings table (xl/sharedStrings.xml).
    final sharedStrings = <String>[];
    final ssFile = entries['xl/sharedStrings.xml'];
    if (ssFile != null) {
      final ssDoc = XmlDocument.parse(
        _readZipEntryText(ssFile, 'shared strings table'),
      );
      for (final si in ssDoc.findAllElements('si')) {
        final buffer = StringBuffer();
        for (final t in si.findAllElements('t')) {
          buffer.write(t.innerText);
        }
        sharedStrings.add(buffer.toString());
      }
    }

    // 2. Map relationship IDs -> worksheet XML targets (xl/_rels/workbook.xml.rels).
    final relTargets = <String, String>{};
    final relsFile = entries['xl/_rels/workbook.xml.rels'];
    if (relsFile != null) {
      final relsDoc = XmlDocument.parse(
        _readZipEntryText(relsFile, 'workbook relationships'),
      );
      for (final rel in relsDoc.findAllElements('Relationship')) {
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
    }

    // 3. Resolve sheet list from xl/workbook.xml.
    final sheetDefs = <({String name, String path})>[];
    final wbFile = entries['xl/workbook.xml'];
    if (wbFile != null) {
      final wbDoc = XmlDocument.parse(
        _readZipEntryText(wbFile, 'workbook index'),
      );
      for (final sheetEl in wbDoc.findAllElements('sheet')) {
        final name = sheetEl.getAttribute('name') ?? 'Sheet';
        final rid = sheetEl.getAttribute('r:id');
        final path = rid != null ? relTargets[rid] : null;
        if (path != null && entries.containsKey(path)) {
          sheetDefs.add((name: name, path: path));
        }
      }
    }

    // Fallback: scan xl/worksheets/*.xml if workbook.xml lookup yielded none.
    if (sheetDefs.isEmpty) {
      final wsKeys = entries.keys
          .where((k) => k.startsWith('xl/worksheets/') && k.endsWith('.xml'))
          .toList()
        ..sort();
      for (var i = 0; i < wsKeys.length; i++) {
        sheetDefs.add((name: 'Sheet${i + 1}', path: wsKeys[i]));
      }
    }

    final parsedSheets = <SpreadsheetSheet>[];
    for (final def in sheetDefs) {
      final file = entries[def.path]!;
      final doc = XmlDocument.parse(
        _readZipEntryText(file, 'sheet "${def.name}"'),
      );
      parsedSheets.add(_parseWorksheet(def.name, doc, sharedStrings));
    }

    if (parsedSheets.isEmpty) {
      throw const FormatException('No readable sheets found in workbook.');
    }

    return SpreadsheetWorkbook(sheets: parsedSheets);
  }

  static SpreadsheetSheet _parseWorksheet(
    String name,
    XmlDocument doc,
    List<String> sharedStrings,
  ) {
    var totalRows = 0;
    var maxCol = 0;
    final parsedRows = <List<String>>[];

    // Stream lazily over <row> elements instead of allocating a full list.
    for (final rowEl in doc.findAllElements('row')) {
      final rIdx = totalRows;
      totalRows++;

      if (rIdx >= maxPreviewRows) {
        continue;
      }

      final cellMap = <int, String>{};
      var fallbackCol = 0;

      for (final c in rowEl.findAllElements('c')) {
        final ref = c.getAttribute('r');
        final colIndex = ref != null ? _columnIndexFromRef(ref) : fallbackCol;
        if (colIndex < 0) continue;
        fallbackCol = colIndex + 1;
        if (colIndex + 1 > maxCol) maxCol = colIndex + 1;

        if (colIndex >= maxPreviewCols) continue;

        final type = c.getAttribute('t');
        String value = '';
        if (type == 's') {
          final v = c.getElement('v')?.innerText;
          final idx = v == null ? null : int.tryParse(v);
          if (idx != null && idx >= 0 && idx < sharedStrings.length) {
            value = sharedStrings[idx];
          }
        } else if (type == 'inlineStr') {
          final isEl = c.getElement('is');
          if (isEl != null) {
            final buf = StringBuffer();
            for (final t in isEl.findAllElements('t')) {
              buf.write(t.innerText);
            }
            value = buf.toString();
          }
        } else if (type == 'b') {
          final v = c.getElement('v')?.innerText;
          value = v == '1' ? 'TRUE' : 'FALSE';
        } else {
          value = c.getElement('v')?.innerText ?? '';
        }

        cellMap[colIndex] = value;
      }

      final cols = maxCol.clamp(0, maxPreviewCols);
      final list = List<String>.filled(cols, '', growable: true);
      cellMap.forEach((col, val) {
        if (col < list.length) {
          list[col] = val;
        } else if (col < maxPreviewCols) {
          while (list.length < col) {
            list.add('');
          }
          list.add(val);
        }
      });
      parsedRows.add(list);
    }

    final clippedCols = maxCol > maxPreviewCols ? maxPreviewCols : maxCol;
    for (final row in parsedRows) {
      while (row.length < clippedCols) {
        row.add('');
      }
    }

    return SpreadsheetSheet(
      name: name,
      rows: parsedRows,
      totalRows: totalRows,
      totalCols: maxCol,
      truncated: totalRows > maxPreviewRows || maxCol > maxPreviewCols,
    );
  }

  static int _columnIndexFromRef(String ref) {
    var col = 0;
    var letters = 0;
    for (var i = 0; i < ref.length; i++) {
      final code = ref.codeUnitAt(i);
      if (code >= 65 && code <= 90) {
        if (++letters > 6) return maxPreviewCols;
        col = col * 26 + (code - 64);
      } else if (code >= 97 && code <= 122) {
        if (++letters > 6) return maxPreviewCols;
        col = col * 26 + (code - 96);
      } else {
        break;
      }
    }
    return col > 0 ? col - 1 : 0;
  }
}
