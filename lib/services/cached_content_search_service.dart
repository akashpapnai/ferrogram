import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

import '../models/drive_item.dart';
import 'database_service.dart';
import 'docx_codec.dart';
import 'pptx_codec.dart';
import 'spreadsheet_parser.dart';
import 'text_preview_service.dart';

class CachedContentSearchService {
  static const int maxFileBytes = TextPreviewService.maxFullDownloadBytes;
  static const int maxRichFileBytes = 25 * 1024 * 1024;
  static const int maxExtractedTextChars = 500 * 1024;
  static const int maxPdfPages = 120;

  Future<void> refresh({
    required DatabaseService database,
    required List<DriveItem> items,
  }) async {
    final itemsById = {
      for (final item in items)
        if (item.isFile && item.deletedAt == null && isSearchable(item))
          item.id: item,
    };
    final supportDir = await getApplicationSupportDirectory();
    final tempDir = await getTemporaryDirectory();
    final cacheDirs = [
      Directory(p.join(supportDir.path, 'ferrogram_offline_cache')),
      Directory(p.join(tempDir.path, 'ferrogram_media_cache')),
    ];
    final cachedFiles = <String, File>{};

    for (final directory in cacheDirs) {
      if (!await directory.exists()) continue;
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        final separator = name.indexOf('_');
        if (separator <= 0) continue;
        final itemId = name.substring(0, separator);
        if (itemsById.containsKey(itemId)) {
          cachedFiles.putIfAbsent(itemId, () => entity);
        }
      }
    }

    final existing = await database.cachedContentIndexState();
    final retainedIds = <String>{};
    for (final entry in cachedFiles.entries) {
      final item = itemsById[entry.key]!;
      final file = entry.value;
      final stat = await file.stat();
      final isRich = _isRichDocument(item);
      final limit = isRich ? maxRichFileBytes : maxFileBytes;
      if (stat.size > limit) continue;

      final updatedAt = item.updatedAt.millisecondsSinceEpoch;
      final modifiedAt = stat.modified.toUtc().millisecondsSinceEpoch;
      final indexed = existing[item.id];
      if (indexed != null &&
          indexed.updatedAt == updatedAt &&
          indexed.modifiedAt == modifiedAt &&
          indexed.cachePath == file.path) {
        retainedIds.add(item.id);
        continue;
      }

      final content = await extractSearchableText(item, file);
      if (content == null || content.trim().isEmpty) continue;
      final bounded = content.length > maxExtractedTextChars
          ? content.substring(0, maxExtractedTextChars)
          : content;
      final stored = await database.upsertCachedContentIndex(
        itemId: item.id,
        updatedAt: updatedAt,
        modifiedAt: modifiedAt,
        cachePath: file.path,
        content: bounded,
      );
      if (stored) retainedIds.add(item.id);
    }
    await database.pruneCachedContentIndex(retainedIds);
  }

  /// Extracts searchable plain text from a cached file across text/code,
  /// Markdown, CSV/TSV, DOCX, XLSX/XLSM, PPTX, and PDF formats.
  static Future<String?> extractSearchableText(
    DriveItem item,
    File file,
  ) async {
    final lowerName = item.name.toLowerCase();
    final lowerMime = (item.mimeType ?? '').toLowerCase();

    if (_isDocx(lowerName, lowerMime)) {
      try {
        final doc = await DocxCodec.parseFile(file);
        final text = doc.toPlainText().trim();
        return text.isEmpty ? null : text;
      } catch (_) {
        return null;
      }
    }

    if (_isXlsx(lowerName, lowerMime)) {
      try {
        final workbook = await SpreadsheetParser.parseFile(file);
        final buffer = StringBuffer();
        for (final sheet in workbook.sheets) {
          if (sheet.name.trim().isNotEmpty) {
            buffer.writeln(sheet.name);
          }
          for (final row in sheet.rows) {
            final line = row.where((cell) => cell.trim().isNotEmpty).join(' ');
            if (line.isNotEmpty) buffer.writeln(line);
            if (buffer.length >= maxExtractedTextChars) return buffer.toString();
          }
        }
        final text = buffer.toString().trim();
        return text.isEmpty ? null : text;
      } catch (_) {
        return null;
      }
    }

    if (_isPptx(lowerName, lowerMime)) {
      try {
        final pres = await PptxCodec.parseFile(file);
        final buffer = StringBuffer();
        for (final slide in pres.slides) {
          for (final part in [
            slide.title,
            slide.body,
            slide.secondaryBody,
            slide.notes,
          ]) {
            if (part.trim().isNotEmpty) buffer.writeln(part.trim());
          }
          if (buffer.length >= maxExtractedTextChars) return buffer.toString();
        }
        final text = buffer.toString().trim();
        return text.isEmpty ? null : text;
      } catch (_) {
        return null;
      }
    }

    if (_isPdf(lowerName, lowerMime)) {
      return _extractPdfText(file);
    }

    // Plain text / code / Markdown / CSV / TSV.
    try {
      final bytes = await file.readAsBytes();
      if (TextPreviewService.looksBinary(bytes)) return null;
      return utf8.decode(bytes);
    } catch (_) {
      return null;
    }
  }

  static Future<String?> _extractPdfText(File file) async {
    PdfDocument? doc;
    try {
      doc = await PdfDocument.openFile(file.path);
      final buffer = StringBuffer();
      final limit = doc.pages.length < maxPdfPages
          ? doc.pages.length
          : maxPdfPages;
      for (var i = 0; i < limit; i++) {
        final pageText = await doc.pages[i].loadText();
        final full = pageText?.fullText ?? '';
        if (full.trim().isNotEmpty) {
          buffer.writeln(full.trim());
        }
        if (buffer.length >= maxExtractedTextChars) break;
      }
      final result = buffer.toString().trim();
      return result.isEmpty ? null : result;
    } catch (_) {
      return null;
    } finally {
      try {
        await doc?.dispose();
      } catch (_) {}
    }
  }

  static bool isSearchable(DriveItem item) {
    final lowerName = item.name.toLowerCase();
    final lowerMime = (item.mimeType ?? '').toLowerCase();
    if (_isRichDocument(item)) return true;
    if (TextPreviewService.isTextOrCode(
      mimeType: item.mimeType,
      fileName: item.name,
    )) {
      return true;
    }
    return lowerName.endsWith('.md') ||
        lowerName.endsWith('.markdown') ||
        lowerName.endsWith('.mdown') ||
        lowerName.endsWith('.csv') ||
        lowerName.endsWith('.tsv') ||
        lowerMime == 'text/markdown' ||
        lowerMime == 'text/csv' ||
        lowerMime == 'text/tab-separated-values';
  }

  static bool _isRichDocument(DriveItem item) {
    final lowerName = item.name.toLowerCase();
    final lowerMime = (item.mimeType ?? '').toLowerCase();
    return _isDocx(lowerName, lowerMime) ||
        _isXlsx(lowerName, lowerMime) ||
        _isPptx(lowerName, lowerMime) ||
        _isPdf(lowerName, lowerMime);
  }

  static bool _isDocx(String lowerName, String lowerMime) =>
      lowerName.endsWith('.docx') ||
      lowerMime ==
          'application/vnd.openxmlformats-officedocument.wordprocessingml.document';

  static bool _isXlsx(String lowerName, String lowerMime) =>
      lowerName.endsWith('.xlsx') ||
      lowerName.endsWith('.xlsm') ||
      lowerMime ==
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' ||
      lowerMime == 'application/vnd.ms-excel.sheet.macroenabled.12';

  static bool _isPptx(String lowerName, String lowerMime) =>
      lowerName.endsWith('.pptx') ||
      lowerMime ==
          'application/vnd.openxmlformats-officedocument.presentationml.presentation';

  static bool _isPdf(String lowerName, String lowerMime) =>
      lowerName.endsWith('.pdf') || lowerMime == 'application/pdf';
}
