import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class PdfReadingProgress {
  const PdfReadingProgress({
    required this.itemId,
    required this.page,
    required this.pageCount,
    required this.updatedAtMs,
  });

  final String itemId;
  final int page;
  final int pageCount;
  final int updatedAtMs;
}

/// Persists per-PDF last-read page numbers locally so users can continue
/// reading books and long documents right where they left off.
class PdfReadingPositionService {
  PdfReadingPositionService({File? storageFileOverride})
      : _fileOverride = storageFileOverride;

  static final PdfReadingPositionService instance = PdfReadingPositionService();
  static const int maxEntries = 300;

  final File? _fileOverride;
  Map<String, PdfReadingProgress>? _cache;

  Future<File> _file() async {
    final override = _fileOverride;
    if (override != null) return override;
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return File(p.join(dir.path, 'ferrogram_pdf_positions.json'));
  }

  Future<Map<String, PdfReadingProgress>> _load() async {
    final existing = _cache;
    if (existing != null) return existing;
    final map = <String, PdfReadingProgress>{};
    try {
      final f = await _file();
      if (await f.exists()) {
        final raw = jsonDecode(await f.readAsString());
        if (raw is Map<String, dynamic>) {
          for (final entry in raw.entries) {
            final v = entry.value;
            if (v is Map<String, dynamic>) {
              final page = (v['page'] as num?)?.toInt() ?? 0;
              final pageCount = (v['count'] as num?)?.toInt() ?? 0;
              final ts = (v['ts'] as num?)?.toInt() ?? 0;
              if (page >= 2) {
                map[entry.key] = PdfReadingProgress(
                  itemId: entry.key,
                  page: page,
                  pageCount: pageCount,
                  updatedAtMs: ts,
                );
              }
            }
          }
        }
      }
    } catch (_) {
      // Corrupt or unreadable file is safely ignored.
    }
    _cache = map;
    return map;
  }

  Future<void> _save(Map<String, PdfReadingProgress> map) async {
    try {
      if (map.length > maxEntries) {
        final sorted = map.entries.toList()
          ..sort((a, b) => b.value.updatedAtMs.compareTo(a.value.updatedAtMs));
        map
          ..clear()
          ..addEntries(sorted.take(maxEntries));
      }
      final f = await _file();
      await f.parent.create(recursive: true);
      final encoded = {
        for (final e in map.entries)
          e.key: {
            'page': e.value.page,
            'count': e.value.pageCount,
            'ts': e.value.updatedAtMs,
          },
      };
      await f.writeAsString(jsonEncode(encoded), flush: true);
    } catch (_) {}
  }

  /// Returns the saved page to resume (always `>= 2` and `<= pageCount`),
  /// or `null` when starting from the beginning.
  Future<int?> getPage(String itemId, {required int pageCount}) async {
    final map = await _load();
    final entry = map[itemId];
    if (entry == null || pageCount < 2) return null;
    if (entry.page < 2 || entry.page >= pageCount) return null;
    return entry.page;
  }

  /// Saves the current reading [page]. Clears the entry on page 1 or once the
  /// user reaches the final page (`page >= pageCount`).
  Future<void> savePage({
    required String itemId,
    required int page,
    required int pageCount,
  }) async {
    final map = await _load();
    if (pageCount < 2 || page <= 1 || page >= pageCount) {
      if (map.remove(itemId) != null) {
        await _save(map);
      }
      return;
    }
    map[itemId] = PdfReadingProgress(
      itemId: itemId,
      page: page,
      pageCount: pageCount,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    await _save(map);
  }

  Future<void> clearPage(String itemId) async {
    final map = await _load();
    if (map.remove(itemId) != null) {
      await _save(map);
    }
  }
}
