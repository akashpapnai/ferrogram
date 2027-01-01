import 'package:ferrogram/models/drive_item.dart';
import 'package:ferrogram/services/crypto_service.dart';
import 'package:ferrogram/services/database_service.dart';
import 'package:ferrogram/services/index_merge_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Sync, Safety & Security: IndexMergeService', () {
    final t1 = DateTime.utc(2026, 12, 1);
    final t2 = DateTime.utc(2026, 12, 10);
    final t3 = DateTime.utc(2026, 12, 20);
    final now = DateTime.utc(2026, 12, 28);

    test(
      'merges offline additions, newer edits, revisions, and tombstones',
      () {
        final localOnly = DriveItem(
          id: 'local-new',
          name: 'local.txt',
          type: DriveItemType.file,
          size: 10,
          createdAt: t2,
          updatedAt: t2,
        );
        final remoteOnly = DriveItem(
          id: 'remote-new',
          name: 'remote.txt',
          type: DriveItemType.file,
          size: 20,
          createdAt: t2,
          updatedAt: t2,
        );
        final sharedLocal = DriveItem(
          id: 'shared',
          name: 'doc.docx',
          type: DriveItemType.file,
          size: 100,
          pinnedOffline: true,
          revisions: [
            FileRevision(
              id: 'rev-local',
              name: 'doc.docx',
              size: 80,
              chunks: const [FileChunk(index: 0, messageId: 1, size: 80)],
              savedAt: t1,
            ),
          ],
          createdAt: t1,
          updatedAt: t2,
        );
        final sharedRemote = DriveItem(
          id: 'shared',
          name: 'doc-renamed.docx',
          type: DriveItemType.file,
          size: 150,
          pinnedOffline: false,
          revisions: [
            FileRevision(
              id: 'rev-remote',
              name: 'doc.docx',
              size: 100,
              chunks: const [FileChunk(index: 0, messageId: 2, size: 100)],
              savedAt: t2,
            ),
          ],
          createdAt: t1,
          updatedAt: t3,
        );
        final deletedRemotely = DriveItem(
          id: 'gone',
          name: 'old.pdf',
          type: DriveItemType.file,
          size: 50,
          createdAt: t1,
          updatedAt: t1,
        );

        final result = IndexMergeService.merge(
          localItems: [localOnly, sharedLocal, deletedRemotely],
          remoteItems: [remoteOnly, sharedRemote],
          remoteTombstones: [
            IndexTombstone(id: 'gone', deletedAt: t2),
            IndexTombstone(
              id: 'ancient',
              deletedAt: now.subtract(const Duration(days: 120)),
            ),
          ],
          nowUtc: now,
        );

        final ids = result.items.map((e) => e.id).toSet();
        expect(ids, {'local-new', 'remote-new', 'shared'});
        expect(result.addedFromRemote, 1);
        expect(result.updatedFromRemote, 1);
        expect(result.deletedByTombstone, 1);
        expect(result.localHasNewerChanges, isTrue);

        final mergedShared = result.items.firstWhere((e) => e.id == 'shared');
        expect(mergedShared.name, 'doc-renamed.docx');
        expect(mergedShared.pinnedOffline, isTrue);
        expect(mergedShared.revisions.map((r) => r.id).toList(), [
          'rev-remote',
          'rev-local',
        ]);

        // Expired tombstone (> 90 days) is pruned.
        expect(result.tombstones.map((t) => t.id).toList(), ['gone']);
      },
    );

    test('newer edit after tombstone resurrects item', () {
      final editedAfterDelete = DriveItem(
        id: 'x',
        name: 'revived.md',
        type: DriveItemType.file,
        size: 30,
        createdAt: t1,
        updatedAt: t3,
      );
      final result = IndexMergeService.merge(
        localItems: [editedAfterDelete],
        remoteItems: const [],
        remoteTombstones: [IndexTombstone(id: 'x', deletedAt: t2)],
        nowUtc: now,
      );
      expect(result.items.map((e) => e.id).toList(), ['x']);
    });

    test('preserves both divergent file versions as a review conflict', () {
      final local = DriveItem(
        id: 'shared',
        name: 'notes.txt',
        type: DriveItemType.file,
        sha256: 'local-hash',
        createdAt: t1,
        updatedAt: t2,
      );
      final remote = DriveItem(
        id: 'shared',
        name: 'notes.txt',
        type: DriveItemType.file,
        sha256: 'remote-hash',
        createdAt: t1,
        updatedAt: t3,
      );

      final result = IndexMergeService.merge(
        localItems: [local],
        remoteItems: [remote],
        nowUtc: now,
      );

      expect(result.conflicts, hasLength(1));
      expect(result.conflicts.single.localItem.sha256, 'local-hash');
      expect(result.conflicts.single.remoteItem.sha256, 'remote-hash');
      expect(result.items.single.sha256, 'local-hash');
    });

    test(
      'does not flag an edit when one side retains the ancestor revision',
      () {
        final local = DriveItem(
          id: 'shared',
          name: 'notes.txt',
          type: DriveItemType.file,
          sha256: 'new-hash',
          revisions: [
            FileRevision(
              id: 'ancestor',
              name: 'notes.txt',
              size: 10,
              sha256: 'old-hash',
              chunks: const [],
              savedAt: t2,
            ),
          ],
          createdAt: t1,
          updatedAt: t3,
        );
        final remote = DriveItem(
          id: 'shared',
          name: 'notes.txt',
          type: DriveItemType.file,
          sha256: 'old-hash',
          createdAt: t1,
          updatedAt: t2,
        );

        final result = IndexMergeService.merge(
          localItems: [local],
          remoteItems: [remote],
          nowUtc: now,
        );

        expect(result.conflicts, isEmpty);
        expect(result.items.single.sha256, 'new-hash');
      },
    );
  });

  group('Sync, Safety & Security: DatabaseService v4', () {
    late DatabaseService db;

    setUp(() async {
      db = DatabaseService();
      await db.openInMemory();
    });

    tearDown(() async {
      await db.close();
    });

    test(
      'persists revisions and protects revision chunks from deletion',
      () async {
        final now = DateTime.utc(2026, 12, 28);
        final item = DriveItem(
          id: 'doc1',
          name: 'plan.docx',
          type: DriveItemType.file,
          size: 200,
          chunks: const [FileChunk(index: 0, messageId: 200, size: 200)],
          revisions: [
            FileRevision(
              id: 'r1',
              name: 'plan.docx',
              size: 100,
              chunks: const [FileChunk(index: 0, messageId: 100, size: 100)],
              savedAt: now.subtract(const Duration(hours: 2)),
            ),
          ],
          createdAt: now,
          updatedAt: now,
        );
        await db.upsert(item);

        final loaded = await db.getById('doc1');
        expect(loaded?.revisions.length, 1);
        expect(loaded?.revisions.first.chunks.single.messageId, 100);

        final referenced = await db.collectReferencedMessageIds();
        expect(referenced, containsAll([100, 200]));
      },
    );

    test('tracks tombstones and identifies expired trashed items', () async {
      final oldTrash = DriveItem(
        id: 'old-t',
        name: 'old.tmp',
        type: DriveItemType.file,
        size: 10,
        createdAt: DateTime.utc(2026, 10, 1),
        updatedAt: DateTime.utc(2026, 10, 1),
        deletedAt: DateTime.utc(2026, 10, 2),
      );
      final freshTrash = DriveItem(
        id: 'new-t',
        name: 'new.tmp',
        type: DriveItemType.file,
        size: 10,
        createdAt: DateTime.utc(2026, 12, 20),
        updatedAt: DateTime.utc(2026, 12, 20),
        deletedAt: DateTime.utc(2026, 12, 25),
      );
      await db.upsert(oldTrash);
      await db.upsert(freshTrash);

      final expired = await db.listExpiredTrashed(DateTime.utc(2026, 11, 28));
      expect(expired.map((e) => e.id).toList(), ['old-t']);

      await db.recordTombstones([
        'old-t',
      ], deletedAt: DateTime.utc(2026, 12, 28));
      expect((await db.listTombstones()).map((t) => t.id).toList(), ['old-t']);

      await db.clearTombstones(['old-t']);
      expect(await db.listTombstones(), isEmpty);
    });

    test('persists and removes sync conflicts', () async {
      final createdAt = DateTime.utc(2026, 12, 1);
      final localUpdatedAt = DateTime.utc(2026, 12, 10);
      final remoteUpdatedAt = DateTime.utc(2026, 12, 20);
      final local = DriveItem(
        id: 'conflicted',
        name: 'notes.txt',
        type: DriveItemType.file,
        sha256: 'local',
        createdAt: createdAt,
        updatedAt: localUpdatedAt,
      );
      final remote = local.copyWith(
        sha256: 'remote',
        updatedAt: remoteUpdatedAt,
      );
      final conflict = SyncConflict(
        localItem: local,
        remoteItem: remote,
        detectedAt: remoteUpdatedAt,
      );

      await db.replaceSyncConflicts([conflict]);

      final restored = await db.listSyncConflicts();
      expect(restored, hasLength(1));
      expect(restored.single.remoteItem.sha256, 'remote');

      await db.removeSyncConflict('conflicted');
      expect(await db.listSyncConflicts(), isEmpty);
    });

    test(
      'cached content search requires every term and ignores stale entries',
      () async {
        final createdAt = DateTime.utc(2026, 12, 1);
        final updatedAt = DateTime.utc(2026, 12, 20);
        final matching = DriveItem(
          id: 'matching',
          name: 'guide.md',
          type: DriveItemType.file,
          createdAt: createdAt,
          updatedAt: updatedAt,
        );
        final stale = DriveItem(
          id: 'stale',
          name: 'old-guide.md',
          type: DriveItemType.file,
          createdAt: createdAt,
          updatedAt: updatedAt,
        );
        final deleted = DriveItem(
          id: 'deleted',
          name: 'deleted.md',
          type: DriveItemType.file,
          createdAt: createdAt,
          updatedAt: updatedAt,
          deletedAt: updatedAt,
        );
        await db.upsert(matching);
        await db.upsert(stale);
        await db.upsert(deleted);

        for (final item in [matching, stale, deleted]) {
          await db.upsertCachedContentIndex(
            itemId: item.id,
            updatedAt: item.updatedAt.millisecondsSinceEpoch,
            modifiedAt: 1,
            cachePath: '/cached/${item.id}',
            content: 'alpha beta gamma',
          );
        }
        await db.upsert(
          stale.copyWith(updatedAt: updatedAt.add(const Duration(seconds: 1))),
        );

        final matches = await db.searchCachedContent('ALPHA gamma');
        expect(matches.map((item) => item.id), ['matching']);
        expect(await db.searchCachedContent('missing'), isEmpty);
        expect(await db.searchCachedContent('   '), isEmpty);
      },
    );

    test(
      'gallery query includes image and video files but excludes trash',
      () async {
        final createdAt = DateTime.utc(2026, 12, 1);
        for (final item in [
          DriveItem(
            id: 'photo',
            name: 'photo.png',
            type: DriveItemType.file,
            createdAt: createdAt,
            updatedAt: createdAt,
          ),
          DriveItem(
            id: 'video',
            name: 'clip.bin',
            type: DriveItemType.file,
            mimeType: 'video/mp4',
            createdAt: createdAt,
            updatedAt: createdAt,
          ),
          DriveItem(
            id: 'trash',
            name: 'deleted.jpg',
            type: DriveItemType.file,
            createdAt: createdAt,
            updatedAt: createdAt,
            deletedAt: createdAt,
          ),
          DriveItem(
            id: 'document',
            name: 'notes.txt',
            type: DriveItemType.file,
            createdAt: createdAt,
            updatedAt: createdAt,
          ),
        ]) {
          await db.upsert(item);
        }

        final items = await db.listGalleryMedia();
        expect(items.map((item) => item.id).toSet(), {'photo', 'video'});
      },
    );
  });

  group('Sync, Safety & Security: CryptoService helpers', () {
    final crypto = CryptoService();

    test(
      'passphrase verification blob confirms match and rejects typo',
      () async {
        final check = await crypto.createPassphraseCheck('my-secret-pass');
        expect(
          await crypto.verifyPassphraseCheck(check, 'my-secret-pass'),
          isTrue,
        );
        expect(
          await crypto.verifyPassphraseCheck(check, 'my-secret-pazz'),
          isFalse,
        );
      },
    );

    test('PIN hashing uses random salt and verifies accurately', () async {
      final h1 = await crypto.hashPin('2468');
      final h2 = await crypto.hashPin('2468');
      expect(h1, isNot(equals(h2)));
      expect(await crypto.verifyPin('2468', h1), isTrue);
      expect(await crypto.verifyPin('1357', h1), isFalse);
    });
  });
}
