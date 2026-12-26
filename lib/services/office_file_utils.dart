import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:xml/xml.dart';

/// Shared safety, validation, and filename helpers for in-app Office codecs
/// (`.docx`, `.xlsx`/`.csv`/`.tsv`, and `.pptx`).
class OfficeFileUtils {
  static const int maxTotalUncompressedBytes = 48 * 1024 * 1024; // 48 MB
  static const int maxEntryUncompressedBytes = 24 * 1024 * 1024; // 24 MB
  static const int maxArchiveEntries = 2000;
  static const int maxFileNameLength = 120;

  static const List<int> _ole2Magic = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];

  /// Returns `true` when [bytes] starts with the legacy binary OLE2 header
  /// used by old `.doc`, `.xls`, and `.ppt` files.
  static bool isLegacyOle2Binary(List<int> bytes) {
    if (bytes.length < _ole2Magic.length) return false;
    for (var i = 0; i < _ole2Magic.length; i++) {
      if (bytes[i] != _ole2Magic[i]) return false;
    }
    return true;
  }

  /// Returns `true` when [bytes] starts with a ZIP local/empty archive header (`PK`).
  static bool looksLikeZip(List<int> bytes) {
    if (bytes.length < 4) return false;
    return bytes[0] == 0x50 && bytes[1] == 0x4B;
  }

  /// Guards against ZIP bombs (excessive entry count or aggregate decompressed size).
  static void checkArchiveSafety(
    Archive archive, {
    required String formatLabel,
  }) {
    if (archive.length > maxArchiveEntries) {
      throw FormatException(
        'This $formatLabel archive contains too many entries (${archive.length}) to open safely.',
      );
    }
    var totalSize = 0;
    for (final entry in archive) {
      if (!entry.isFile) continue;
      if (entry.size < 0) {
        throw FormatException(
          'This $formatLabel file has an invalid archive entry size.',
        );
      }
      if (entry.size > maxEntryUncompressedBytes) {
        final mb = (entry.size / (1024 * 1024)).toStringAsFixed(1);
        throw FormatException(
          'This $formatLabel file contains an entry that is too large ($mb MB uncompressed).',
        );
      }
      totalSize += entry.size;
      if (totalSize > maxTotalUncompressedBytes) {
        final mb = (totalSize / (1024 * 1024)).toStringAsFixed(1);
        throw FormatException(
          'This $formatLabel file expands beyond safe in-app limits ($mb MB uncompressed).',
        );
      }
    }
  }

  /// Removes path separators, reserved filesystem characters, and control
  /// characters, trims trailing dots/spaces, and guarantees [extension].
  static String sanitizeFileName(
    String raw, {
    required String defaultStem,
    required String extension,
  }) {
    final normalizedExt =
        extension.startsWith('.') ? extension.toLowerCase() : '.$extension'.toLowerCase();
    var cleaned = raw
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F\x7F]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    if (cleaned.toLowerCase().endsWith(normalizedExt)) {
      cleaned = cleaned.substring(0, cleaned.length - normalizedExt.length).trim();
    }
    cleaned = cleaned.replaceAll(RegExp(r'[. ]+$'), '');
    if (cleaned.isEmpty) {
      cleaned = defaultStem;
    }

    final maxStemLen = maxFileNameLength - normalizedExt.length;
    if (cleaned.length > maxStemLen) {
      cleaned = cleaned.substring(0, maxStemLen).trimRight();
      if (cleaned.isEmpty) cleaned = defaultStem;
    }
    return '$cleaned$normalizedExt';
  }

  /// Strips [extension] (case-insensitive) for displaying editable document titles.
  static String stripExtension(String fileName, String extension) {
    final normalizedExt =
        extension.startsWith('.') ? extension.toLowerCase() : '.$extension'.toLowerCase();
    if (fileName.toLowerCase().endsWith(normalizedExt)) {
      return fileName.substring(0, fileName.length - normalizedExt.length);
    }
    return fileName;
  }

  /// Converts low-level archive/XML/IO exceptions into clear user-facing text.
  static String friendlyError(Object error, {required String formatLabel}) {
    if (error is ArchiveException) {
      return 'This $formatLabel file appears corrupted or is not a valid archive. Save it to your device to inspect it externally.';
    }
    if (error is XmlException) {
      return 'This $formatLabel file contains malformed XML data and could not be parsed safely.';
    }
    if (error is FileSystemException) {
      return 'Could not access the file on storage: ${error.message}.';
    }
    if (error is FormatException) return error.message;
    final raw = error.toString();
    if (raw.startsWith('Exception: ')) return raw.substring('Exception: '.length);
    return raw;
  }

  /// Resolves a writable fallback directory for exporting documents to device.
  static Future<String> resolveExportDirectory() async {
    if (!Platform.isAndroid && !Platform.isIOS) {
      try {
        final dl = await getDownloadsDirectory();
        if (dl != null) return dl.path;
      } catch (_) {}
    }
    final docs = await getApplicationDocumentsDirectory();
    return docs.path;
  }

  /// Writes [bytes] to a unique non-overwriting path inside [dirPath].
  static Future<String> writeExportFile(
    String dirPath,
    String fileName,
    List<int> bytes,
  ) async {
    final dir = Directory(dirPath);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final baseName = p
        .basename(fileName)
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F\x7F]'), ' ')
        .trim();
    final safeName = baseName.isEmpty ? 'export' : baseName;
    final dot = safeName.lastIndexOf('.');
    final stem = dot > 0 ? safeName.substring(0, dot) : safeName;
    final ext = dot > 0 ? safeName.substring(dot) : '';

    var target = File(p.join(dirPath, safeName));
    var counter = 2;
    while (await target.exists()) {
      target = File(p.join(dirPath, '$stem ($counter)$ext'));
      counter++;
    }
    await target.writeAsBytes(bytes, flush: true);
    return target.path;
  }
}
