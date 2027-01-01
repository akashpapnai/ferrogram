import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Persists per-video resume timestamps locally so users can continue watching
/// long videos/lectures right where they left off.
///
/// This local fallback copy is capped at [maxEntries] videos. Cross-device
/// resume state lives in the drive-item metadata sent in the Telegram index.
class PlaybackPositionService {
  PlaybackPositionService({File? storageFileOverride})
      : _fileOverride = storageFileOverride;

  static const int maxEntries = 200;
  static const Duration minResumePosition = Duration(seconds: 5);
  static const Duration endClearThreshold = Duration(seconds: 8);

  final File? _fileOverride;
  Map<String, ({int positionMs, int updatedAtMs})>? _cache;

  Future<File> _file() async {
    final override = _fileOverride;
    if (override != null) return override;
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return File(p.join(dir.path, 'ferrogram_playback_positions.json'));
  }

  Future<Map<String, ({int positionMs, int updatedAtMs})>> _load() async {
    final existing = _cache;
    if (existing != null) return existing;
    final map = <String, ({int positionMs, int updatedAtMs})>{};
    try {
      final f = await _file();
      if (await f.exists()) {
        final raw = jsonDecode(await f.readAsString());
        if (raw is Map<String, dynamic>) {
          for (final entry in raw.entries) {
            final v = entry.value;
            if (v is Map<String, dynamic>) {
              final pos = (v['pos'] as num?)?.toInt() ?? 0;
              final ts = (v['ts'] as num?)?.toInt() ?? 0;
              if (pos > 0) {
                map[entry.key] = (positionMs: pos, updatedAtMs: ts);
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

  Future<void> _save(
    Map<String, ({int positionMs, int updatedAtMs})> map,
  ) async {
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
          e.key: {'pos': e.value.positionMs, 'ts': e.value.updatedAtMs},
      };
      await f.writeAsString(jsonEncode(encoded), flush: true);
    } catch (_) {}
  }

  Future<Duration?> getPosition(String itemId) async {
    final map = await _load();
    final entry = map[itemId];
    if (entry == null) return null;
    final d = Duration(milliseconds: entry.positionMs);
    return d >= minResumePosition ? d : null;
  }

  Future<void> savePosition({
    required String itemId,
    required Duration position,
    required Duration duration,
  }) async {
    final map = await _load();
    if (duration > Duration.zero && position >= duration - endClearThreshold) {
      if (map.remove(itemId) != null) {
        await _save(map);
      }
      return;
    }
    if (position < minResumePosition) return;
    map[itemId] = (
      positionMs: position.inMilliseconds,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    await _save(map);
  }

  Future<void> clearPosition(String itemId) async {
    final map = await _load();
    if (map.remove(itemId) != null) {
      await _save(map);
    }
  }
}
