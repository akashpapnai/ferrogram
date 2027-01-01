import 'package:ferrogram/models/drive_item.dart';
import 'package:ferrogram/services/database_service.dart';
import 'package:ferrogram/services/index_merge_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  final createdAt = DateTime.utc(2027, 1, 1);

  DriveItem video(
    String id, {
    int positionMs = 0,
    int durationMs = 0,
    int watchedAtMs = 0,
    DateTime? updatedAt,
    DateTime? deletedAt,
  }) => DriveItem(
    id: id,
    name: '$id.mp4',
    type: DriveItemType.file,
    mimeType: 'video/mp4',
    createdAt: createdAt,
    updatedAt: updatedAt ?? createdAt,
    deletedAt: deletedAt,
    playbackPositionMs: positionMs,
    playbackDurationMs: durationMs,
    lastWatchedAtMs: watchedAtMs,
  );

  test('playback metadata round-trips through JSON and SQLite maps', () {
    final item = video(
      'video',
      positionMs: 42_000,
      durationMs: 120_000,
      watchedAtMs: 1_798_800_000_000,
    );

    final fromJson = DriveItem.fromJson(item.toJson());
    final fromDb = DriveItem.fromDbMap(item.toDbMap());

    for (final restored in [fromJson, fromDb]) {
      expect(restored.playbackPositionMs, 42_000);
      expect(restored.playbackDurationMs, 120_000);
      expect(restored.lastWatchedAtMs, 1_798_800_000_000);
    }
  });

  test(
    'continue-watching query returns the ten latest active resumes',
    () async {
      final db = DatabaseService();
      await db.openInMemory();
      addTearDown(db.close);

      for (var i = 1; i <= 12; i++) {
        await db.upsert(
          video(
            'video-$i',
            positionMs: 10_000,
            durationMs: 100_000,
            watchedAtMs: i,
          ),
        );
      }
      await db.upsert(video('not-resumed'));
      await db.upsert(
        video(
          'trashed',
          positionMs: 10_000,
          durationMs: 100_000,
          watchedAtMs: 99,
          deletedAt: createdAt,
        ),
      );

      final results = await db.listContinueWatching();
      expect(results, hasLength(10));
      expect(results.first.id, 'video-12');
      expect(results.last.id, 'video-3');
      expect(results.any((item) => item.id == 'trashed'), isFalse);
    },
  );

  test('playback schema migration tolerates columns already present', () async {
    DatabaseService.ensureInitializedForPlatform();
    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE drive_items (
              id TEXT PRIMARY KEY,
              deleted_at INTEGER,
              playback_position_ms INTEGER NOT NULL DEFAULT 0
            )
          ''');
        },
      ),
    );
    addTearDown(db.close);

    await DatabaseService.ensurePlaybackColumns(db);
    await DatabaseService.ensurePlaybackColumns(db);

    final columns = (await db.rawQuery('PRAGMA table_info(drive_items)'))
        .map((row) => row['name'])
        .toSet();
    expect(
      columns,
      containsAll([
        'playback_position_ms',
        'playback_duration_ms',
        'last_watched_at_ms',
      ]),
    );
    final indexes = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'index'",
    );
    expect(
      indexes.map((row) => row['name']),
      contains('idx_drive_items_continue_watching'),
    );
  });

  test('playback progress merges independently from newer file edits', () {
    final local = video(
      'video',
      positionMs: 70_000,
      durationMs: 120_000,
      watchedAtMs: 200,
    );
    final remote = video(
      'video',
      positionMs: 30_000,
      durationMs: 120_000,
      watchedAtMs: 100,
      updatedAt: createdAt.add(const Duration(days: 1)),
    );

    final merged = IndexMergeService.merge(
      localItems: [local],
      remoteItems: [remote],
      nowUtc: createdAt.add(const Duration(days: 2)),
    );

    expect(merged.items.single.updatedAt, remote.updatedAt);
    expect(merged.items.single.playbackPositionMs, 70_000);
    expect(merged.items.single.lastWatchedAtMs, 200);
    expect(merged.localHasNewerChanges, isTrue);
  });

  test('a synced completion beats stale progress from another device', () {
    final completed = video('video', watchedAtMs: 200, updatedAt: createdAt);
    final staleProgress = video(
      'video',
      positionMs: 70_000,
      durationMs: 120_000,
      watchedAtMs: 100,
      updatedAt: createdAt.add(const Duration(days: 1)),
    );

    final merged = IndexMergeService.merge(
      localItems: [completed],
      remoteItems: [staleProgress],
      nowUtc: createdAt.add(const Duration(days: 2)),
    );

    expect(merged.items.single.playbackPositionMs, 0);
    expect(merged.items.single.lastWatchedAtMs, 200);
  });
}
