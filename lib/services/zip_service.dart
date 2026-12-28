import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

class ZipTooLargeException implements Exception {
  const ZipTooLargeException(this.message);
  final String message;

  @override
  String toString() => message;
}

class ZipSafetyException implements Exception {
  const ZipSafetyException(this.message);
  final String message;

  @override
  String toString() => message;
}

class ZipEntryInfo {
  const ZipEntryInfo({
    required this.name,
    required this.isDirectory,
    required this.uncompressedSize,
    required this.compressedSize,
    required this.modifiedAt,
    required this.encrypted,
  });

  final String name;
  final bool isDirectory;
  final int uncompressedSize;
  final int compressedSize;
  final DateTime? modifiedAt;
  final bool encrypted;

  String get baseName {
    final normalized = name.endsWith('/') ? name.substring(0, name.length - 1) : name;
    final idx = normalized.lastIndexOf('/');
    return idx == -1 ? normalized : normalized.substring(idx + 1);
  }
}

class ZipListing {
  const ZipListing({
    required this.entries,
    required this.totalEntries,
    required this.totalCompressedBytes,
    required this.totalUncompressedBytes,
    required this.truncated,
  });

  final List<ZipEntryInfo> entries;
  final int totalEntries;
  final int totalCompressedBytes;
  final int totalUncompressedBytes;
  final bool truncated;
}

class _BoundedOutputStream extends OutputFileStream {
  _BoundedOutputStream(String path, {required this.maxBytes})
      : super.withFileHandle(FileHandle(path, mode: FileAccess.write));

  final int maxBytes;
  int _written = 0;

  @override
  void writeByte(int value) {
    _written++;
    if (_written > maxBytes) {
      throw ZipSafetyException(
        'Extracted data exceeded the safety limit (${(maxBytes / (1024 * 1024)).toStringAsFixed(0)} MB).',
      );
    }
    super.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    final add = length ?? bytes.length;
    _written += add;
    if (_written > maxBytes) {
      throw ZipSafetyException(
        'Extracted data exceeded the safety limit (${(maxBytes / (1024 * 1024)).toStringAsFixed(0)} MB).',
      );
    }
    super.writeBytes(bytes, length: length);
  }

  @override
  void writeStream(InputStream stream) {
    _written += stream.length;
    if (_written > maxBytes) {
      throw ZipSafetyException(
        'Extracted data exceeded the safety limit (${(maxBytes / (1024 * 1024)).toStringAsFixed(0)} MB).',
      );
    }
    super.writeStream(stream);
  }
}

/// Pure-Dart ZIP inspector, safe extractor, and streaming folder zipper built on
/// `package:archive`, with strict large-file, ZIP-bomb, and path-traversal guards.
class ZipService {
  static const int maxZipPreviewBytes = 100 * 1024 * 1024; // 100 MB
  static const int maxPreviewEntries = 5000;
  static const int maxSingleExtractBytes = 50 * 1024 * 1024; // 50 MB
  static const int maxExtractAllBytes = 500 * 1024 * 1024; // 500 MB
  static const int warnFolderZipBytes = 500 * 1024 * 1024; // 500 MB

  static bool isZipFile({String? mimeType, required String fileName}) {
    final lower = fileName.toLowerCase();
    final mime = (mimeType ?? '').toLowerCase();
    // Office formats are ZIP containers internally but have dedicated editors.
    if (lower.endsWith('.docx') ||
        lower.endsWith('.xlsx') ||
        lower.endsWith('.xlsm') ||
        lower.endsWith('.pptx') ||
        lower.endsWith('.odt') ||
        lower.endsWith('.ods') ||
        lower.endsWith('.odp')) {
      return false;
    }
    return lower.endsWith('.zip') ||
        mime == 'application/zip' ||
        mime == 'application/x-zip-compressed';
  }

  static void checkPreviewSizeLimit(int sizeBytes) {
    if (sizeBytes > maxZipPreviewBytes) {
      final sizeMb = (sizeBytes / (1024 * 1024)).toStringAsFixed(1);
      final limitMb = (maxZipPreviewBytes / (1024 * 1024)).toStringAsFixed(0);
      throw ZipTooLargeException(
        'This archive ($sizeMb MB) is too large to browse in-app. '
        'ZIP preview supports archives up to $limitMb MB. '
        'Save it to your device to extract it.',
      );
    }
  }

  /// Normalizes and validates an archive entry path, returning `null` if the
  /// entry attempts path traversal (`..`, absolute paths, drive letters, NUL).
  static String? sanitizeEntryPath(String raw) {
    if (raw.isEmpty || raw.contains('\x00')) return null;
    var normalized = raw.replaceAll('\\', '/');
    if (normalized.startsWith('/')) return null;
    if (RegExp(r'^[A-Za-z]:').hasMatch(normalized)) return null;
    final parts = normalized.split('/').where((s) => s.isNotEmpty && s != '.').toList();
    if (parts.isEmpty) return null;
    for (final part in parts) {
      if (part == '..') return null;
    }
    return parts.join('/');
  }

  /// Lists central-directory entries of [file] in a background isolate without
  /// inflating file payloads into memory.
  static Future<ZipListing> listEntries(File file) async {
    final length = await file.length();
    checkPreviewSizeLimit(length);
    final path = file.path;
    return Isolate.run(() => _listEntriesSync(path));
  }

  static Set<String> _encryptedEntryNames(ZipDecoder decoder) {
    final encrypted = <String>{};
    for (final h in decoder.directory.fileHeaders) {
      if ((h.generalPurposeBitFlag & 0x1) != 0) {
        final safe = sanitizeEntryPath(h.filename);
        if (safe != null) encrypted.add(safe);
      }
    }
    return encrypted;
  }

  static ZipListing _listEntriesSync(String path) {
    final input = InputFileStream(path);
    try {
      final decoder = ZipDecoder();
      final archive = decoder.decodeStream(input, verify: false);
      final encryptedNames = _encryptedEntryNames(decoder);
      final entries = <ZipEntryInfo>[];
      var totalCompressed = 0;
      var totalUncompressed = 0;
      var totalCount = 0;

      for (final file in archive.files) {
        final safe = sanitizeEntryPath(file.name);
        if (safe == null) continue;
        totalCount++;
        final isDir = !file.isFile;
        final rawLen = file.size;
        final compressedLen = file.rawContent?.length ?? 0;
        totalCompressed += compressedLen;
        totalUncompressed += rawLen;
        if (entries.length < maxPreviewEntries) {
          entries.add(
            ZipEntryInfo(
              name: isDir ? '$safe/' : safe,
              isDirectory: isDir,
              uncompressedSize: rawLen,
              compressedSize: compressedLen,
              modifiedAt: file.lastModTime > 0
                  ? DateTime.fromMillisecondsSinceEpoch(
                      file.lastModTime * 1000,
                      isUtc: true,
                    )
                  : null,
              encrypted: encryptedNames.contains(safe),
            ),
          );
        }
      }

      entries.sort((a, b) {
        if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });

      return ZipListing(
        entries: entries,
        totalEntries: totalCount,
        totalCompressedBytes: totalCompressed,
        totalUncompressedBytes: totalUncompressed,
        truncated: totalCount > maxPreviewEntries,
      );
    } finally {
      input.closeSync();
    }
  }

  /// Safely extracts a single [entryName] from [zipFile] to [destPath] with
  /// strict path-traversal and decompressed-size guards.
  static Future<void> extractSingleEntry({
    required File zipFile,
    required String entryName,
    required String destPath,
  }) async {
    final safeTarget = sanitizeEntryPath(entryName);
    if (safeTarget == null) {
      throw const ZipSafetyException('Unsafe archive entry path rejected.');
    }
    final zipPath = zipFile.path;
    await Isolate.run(
      () => _extractSingleSync(zipPath, safeTarget, destPath),
    );
  }

  static void _extractSingleSync(
    String zipPath,
    String targetName,
    String destPath,
  ) {
    final input = InputFileStream(zipPath);
    try {
      final decoder = ZipDecoder();
      final archive = decoder.decodeStream(input, verify: false);
      final encryptedNames = _encryptedEntryNames(decoder);
      ArchiveFile? match;
      for (final f in archive.files) {
        if (!f.isFile) continue;
        if (sanitizeEntryPath(f.name) == targetName) {
          match = f;
          break;
        }
      }
      if (match == null) {
        throw const ZipSafetyException('Entry not found in archive.');
      }
      if (encryptedNames.contains(targetName)) {
        throw const ZipSafetyException(
          'Password-protected ZIP entries are not supported in-app. Save the archive to extract it.',
        );
      }
      if (match.size > maxSingleExtractBytes) {
        throw const ZipSafetyException(
          'This entry exceeds the 50 MB in-app extraction limit. Save the archive to extract it.',
        );
      }
      final outFile = File(destPath);
      outFile.parent.createSync(recursive: true);
      final out = _BoundedOutputStream(
        destPath,
        maxBytes: maxSingleExtractBytes,
      );
      try {
        match.writeContent(out);
      } catch (e) {
        out.closeSync();
        if (outFile.existsSync()) outFile.deleteSync();
        rethrow;
      }
      out.closeSync();
    } finally {
      input.closeSync();
    }
  }

  /// Safely extracts all non-encrypted entries of [zipFile] into [outputDir],
  /// enforcing both per-file and total uncompressed size caps.
  static Future<({int extracted, int skipped})> extractAll({
    required File zipFile,
    required String outputDir,
  }) async {
    final zipPath = zipFile.path;
    return Isolate.run(() => _extractAllSync(zipPath, outputDir));
  }

  static ({int extracted, int skipped}) _extractAllSync(
    String zipPath,
    String outputDir,
  ) {
    final rootDir = Directory(outputDir)..createSync(recursive: true);
    final canonicalRoot = rootDir.resolveSymbolicLinksSync();
    final input = InputFileStream(zipPath);
    try {
      final decoder = ZipDecoder();
      final archive = decoder.decodeStream(input, verify: false);
      final encryptedNames = _encryptedEntryNames(decoder);
      var extracted = 0;
      var skipped = 0;
      var totalWritten = 0;

      for (final f in archive.files) {
        final safe = sanitizeEntryPath(f.name);
        if (safe == null) {
          skipped++;
          continue;
        }
        final targetPath = p.normalize(p.join(canonicalRoot, safe));
        if (!p.isWithin(canonicalRoot, targetPath) && targetPath != canonicalRoot) {
          skipped++;
          continue;
        }
        if (!f.isFile) {
          Directory(targetPath).createSync(recursive: true);
          continue;
        }
        if (encryptedNames.contains(safe)) {
          skipped++;
          continue;
        }
        final remainingBudget = maxExtractAllBytes - totalWritten;
        if (remainingBudget <= 0 || f.size > remainingBudget) {
          throw const ZipSafetyException(
            'Archive exceeds the 500 MB safe extraction limit. Save the archive to extract it.',
          );
        }
        final perFileLimit =
            remainingBudget < maxSingleExtractBytes * 4
                ? remainingBudget
                : maxSingleExtractBytes * 4;
        final outFile = File(targetPath);
        outFile.parent.createSync(recursive: true);
        final out = _BoundedOutputStream(targetPath, maxBytes: perFileLimit);
        try {
          f.writeContent(out);
          totalWritten += out.length;
        } catch (e) {
          out.closeSync();
          if (outFile.existsSync()) outFile.deleteSync();
          rethrow;
        }
        out.closeSync();
        extracted++;
      }
      return (extracted: extracted, skipped: skipped);
    } finally {
      input.closeSync();
    }
  }
}
