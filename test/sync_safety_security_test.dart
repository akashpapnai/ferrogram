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

    test('merges offline additions, newer edits, revisions, and tombstones', () {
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
      expect(
        mergedShared.revisions.map((r) => r.id).toList(),
        ['rev-remote', 'rev-local'],
      );

      // Expired tombstone (> 90 days) is pruned.
      expect(result.tombstones.map((t) => t.id).toList(), ['gone']);
    });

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

    test('persists revisions and protects revision chunks from deletion',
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
    });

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

      await db.recordTombstones(['old-t'], deletedAt: DateTime.utc(2026, 12, 28));
      expect((await db.listTombstones()).map((t) => t.id).toList(), ['old-t']);

      await db.clearTombstones(['old-t']);
      expect(await db.listTombstones(), isEmpty);
    });
  });

  group('Sync, Safety & Security: CryptoService helpers', () {
    final crypto = CryptoService();

    test('passphrase verification blob confirms match and rejects typo', () async {
      final check = await crypto.createPassphraseCheck('my-secret-pass');
      expect(await crypto.verifyPassphraseCheck(check, 'my-secret-pass'), isTrue);
      expect(await crypto.verifyPassphraseCheck(check, 'my-secret-pazz'), isFalse);
    });

    test('PIN hashing uses random salt and verifies accurately', () async {
      final h1 = await crypto.hashPin('2468');
      final h2 = await crypto.hashPin('2468');
      expect(h1, isNot(equals(h2)));
      expect(await crypto.verifyPin('2468', h1), isTrue);
      expect(await crypto.verifyPin('1357', h1), isFalse);
    });
  });
}
