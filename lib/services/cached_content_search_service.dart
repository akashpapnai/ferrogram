import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/drive_item.dart';
import 'database_service.dart';
import 'text_preview_service.dart';

class CachedContentSearchService {
  static const int maxFileBytes = TextPreviewService.maxFullDownloadBytes;

  Future<void> refresh({
    required DatabaseService database,
    required List<DriveItem> items,
  }) async {
    final itemsById = {
      for (final item in items)
        if (item.isFile && item.deletedAt == null && _isSearchable(item))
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
      if (stat.size > maxFileBytes) continue;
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

      final bytes = await file.readAsBytes();
      if (TextPreviewService.looksBinary(bytes)) continue;
      final String content;
      try {
        content = utf8.decode(bytes);
      } on FormatException {
        continue;
      }
      final stored = await database.upsertCachedContentIndex(
        itemId: item.id,
        updatedAt: updatedAt,
        modifiedAt: modifiedAt,
        cachePath: file.path,
        content: content,
      );
      if (stored) retainedIds.add(item.id);
    }
    await database.pruneCachedContentIndex(retainedIds);
  }

  static bool _isSearchable(DriveItem item) {
    if (TextPreviewService.isTextOrCode(
      mimeType: item.mimeType,
      fileName: item.name,
    )) {
      return true;
    }
    final lowerName = item.name.toLowerCase();
    final lowerMime = (item.mimeType ?? '').toLowerCase();
    return lowerName.endsWith('.md') ||
        lowerName.endsWith('.markdown') ||
        lowerName.endsWith('.mdown') ||
        lowerName.endsWith('.csv') ||
        lowerName.endsWith('.tsv') ||
        lowerMime == 'text/markdown' ||
        lowerMime == 'text/csv' ||
        lowerMime == 'text/tab-separated-values';
  }
}
