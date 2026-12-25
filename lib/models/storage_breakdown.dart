import 'package:flutter/material.dart';

import 'drive_item.dart';

enum StorageCategory {
  images,
  videos,
  audio,
  documents,
  archives,
  other;

  String get label => switch (this) {
        StorageCategory.images => 'Images',
        StorageCategory.videos => 'Videos',
        StorageCategory.audio => 'Audio',
        StorageCategory.documents => 'Documents',
        StorageCategory.archives => 'Archives',
        StorageCategory.other => 'Other',
      };

  IconData get icon => switch (this) {
        StorageCategory.images => Icons.image_rounded,
        StorageCategory.videos => Icons.movie_rounded,
        StorageCategory.audio => Icons.audio_file_rounded,
        StorageCategory.documents => Icons.description_rounded,
        StorageCategory.archives => Icons.folder_zip_rounded,
        StorageCategory.other => Icons.insert_drive_file_rounded,
      };

  Color get color => switch (this) {
        StorageCategory.images => const Color(0xFF3FB950),
        StorageCategory.videos => const Color(0xFFA371F7),
        StorageCategory.audio => const Color(0xFF58A6FF),
        StorageCategory.documents => const Color(0xFFE07A3F),
        StorageCategory.archives => const Color(0xFFD29922),
        StorageCategory.other => const Color(0xFF2AA198),
      };

  static StorageCategory classify({String? mimeType, String? fileName}) {
    final mime = (mimeType ?? '').toLowerCase();
    final name = (fileName ?? '').toLowerCase();

    if (mime.startsWith('image/')) return StorageCategory.images;
    if (mime.startsWith('video/')) return StorageCategory.videos;
    if (mime.startsWith('audio/')) return StorageCategory.audio;

    if (mime.contains('zip') ||
        mime.contains('tar') ||
        mime.contains('gzip') ||
        mime.contains('bzip') ||
        mime.contains('7z') ||
        mime.contains('rar') ||
        mime.contains('compressed') ||
        name.endsWith('.zip') ||
        name.endsWith('.tar') ||
        name.endsWith('.gz') ||
        name.endsWith('.7z') ||
        name.endsWith('.rar')) {
      return StorageCategory.archives;
    }

    if (mime == 'application/pdf' ||
        mime.startsWith('text/') ||
        mime.contains('word') ||
        mime.contains('document') ||
        mime.contains('spreadsheet') ||
        mime.contains('excel') ||
        mime.contains('presentation') ||
        mime.contains('powerpoint') ||
        mime.contains('json') ||
        mime.contains('xml') ||
        mime.contains('csv') ||
        name.endsWith('.pdf') ||
        name.endsWith('.doc') ||
        name.endsWith('.docx') ||
        name.endsWith('.xls') ||
        name.endsWith('.xlsx') ||
        name.endsWith('.ppt') ||
        name.endsWith('.pptx') ||
        name.endsWith('.txt') ||
        name.endsWith('.md')) {
      return StorageCategory.documents;
    }

    if (name.endsWith('.jpg') ||
        name.endsWith('.jpeg') ||
        name.endsWith('.png') ||
        name.endsWith('.gif') ||
        name.endsWith('.webp') ||
        name.endsWith('.svg') ||
        name.endsWith('.heic')) {
      return StorageCategory.images;
    }
    if (name.endsWith('.mp4') ||
        name.endsWith('.mkv') ||
        name.endsWith('.mov') ||
        name.endsWith('.avi') ||
        name.endsWith('.webm')) {
      return StorageCategory.videos;
    }
    if (name.endsWith('.mp3') ||
        name.endsWith('.wav') ||
        name.endsWith('.flac') ||
        name.endsWith('.aac') ||
        name.endsWith('.ogg') ||
        name.endsWith('.m4a')) {
      return StorageCategory.audio;
    }

    return StorageCategory.other;
  }
}

class CategoryUsage {
  const CategoryUsage({
    required this.category,
    required this.bytes,
    required this.fileCount,
  });

  final StorageCategory category;
  final int bytes;
  final int fileCount;

  double fractionOf(int totalBytes) =>
      totalBytes <= 0 ? 0.0 : (bytes / totalBytes).clamp(0.0, 1.0);
}

class StorageBreakdown {
  const StorageBreakdown({
    required this.totalBytes,
    required this.totalFiles,
    required this.categories,
    required this.largestFiles,
  });

  static const StorageBreakdown empty = StorageBreakdown(
    totalBytes: 0,
    totalFiles: 0,
    categories: [],
    largestFiles: [],
  );

  final int totalBytes;
  final int totalFiles;
  final List<CategoryUsage> categories;
  final List<DriveItem> largestFiles;

  factory StorageBreakdown.fromFiles(List<DriveItem> activeFiles) {
    final byteTotals = <StorageCategory, int>{};
    final countTotals = <StorageCategory, int>{};
    var totalBytes = 0;

    for (final file in activeFiles) {
      if (!file.isFile || file.isTrashed) continue;
      final cat = StorageCategory.classify(
        mimeType: file.mimeType,
        fileName: file.name,
      );
      byteTotals[cat] = (byteTotals[cat] ?? 0) + file.size;
      countTotals[cat] = (countTotals[cat] ?? 0) + 1;
      totalBytes += file.size;
    }

    final categories = byteTotals.entries
        .map(
          (e) => CategoryUsage(
            category: e.key,
            bytes: e.value,
            fileCount: countTotals[e.key] ?? 0,
          ),
        )
        .toList()
      ..sort((a, b) => b.bytes.compareTo(a.bytes));

    final sortedFiles = activeFiles
        .where((f) => f.isFile && !f.isTrashed)
        .toList()
      ..sort((a, b) => b.size.compareTo(a.size));

    return StorageBreakdown(
      totalBytes: totalBytes,
      totalFiles: sortedFiles.length,
      categories: categories,
      largestFiles: sortedFiles.take(5).toList(),
    );
  }
}
