import 'package:ferrogram/models/drive_item.dart';
import 'package:ferrogram/services/database_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Scale & Performance (10k+ items)', () {
    late DatabaseService db;

    setUp(() async {
      db = DatabaseService();
      await db.openInMemory();
    });

    tearDown(() async {
      await db.close();
    });

    test('SQL filters, counts, recent, trash, and chunk scan handle 10,000 items accurately',
        () async {
      final base = DateTime.utc(2026, 1, 1);
      final items = List<DriveItem>.generate(10000, (i) {
        final isImage = i % 5 == 0;
        final isEncrypted = i % 10 == 0;
        final isStarred = i % 100 == 0;
        final isOffline = i % 200 == 0;
        final isTrashed = i % 50 == 0;
        final ts = base.add(Duration(minutes: i));
        return DriveItem(
          id: 'item_$i',
          name: isImage ? 'photo_$i.jpg' : 'doc_$i.pdf',
          type: DriveItemType.file,
          size: 1000 + i,
          mimeType: isImage ? 'image/jpeg' : 'application/pdf',
          encrypted: isEncrypted,
          starred: isStarred,
          pinnedOffline: isOffline,
          chunks: [FileChunk(index: 0, messageId: 10000 + i, size: 1000 + i)],
          createdAt: ts,
          updatedAt: ts,
          deletedAt: isTrashed ? ts : null,
        );
      });

      await db.replaceAll(items, preserveOfflinePins: false);

      final recent = await db.listRecent(limit: 100);
      expect(recent.length, 100);
      expect(recent.first.id, 'item_9999');

      final filteredImages = await db.listActiveFilesFiltered(
        filter: DriveFilter.images,
        sortField: DriveSortField.updatedAt,
        sortAscending: false,
        limit: 500,
      );
      expect(filteredImages.length, 500);
      expect(
        filteredImages.every((f) => f.mimeType == 'image/jpeg' && !f.isTrashed),
        isTrue,
      );

      final filteredEncrypted = await db.listActiveFilesFiltered(
        filter: DriveFilter.encrypted,
        sortField: DriveSortField.size,
        sortAscending: false,
        limit: 100,
      );
      expect(filteredEncrypted.length, 100);
      expect(filteredEncrypted.every((f) => f.encrypted), isTrue);

      final starredCount = await db.starredCount();
      final offlineCount = await db.offlineCount();
      final trashedTop = await db.listTrashedTopLevel();
      // Every multiple of 100 is also a multiple of 50 (trashed), so active starred = 0.
      expect(starredCount, 0);
      expect(offlineCount, 0);
      expect(trashedTop.length, 200);

      final referenced = await db.collectReferencedMessageIds(
        excludeItemIds: {'item_0'},
      );
      expect(referenced.length, 9999);
      expect(referenced.contains(10000), isFalse);
      expect(referenced.contains(19999), isTrue);
    });

    test('compact toJson omits empty/default fields and round-trips cleanly', () {
      final now = DateTime.utc(2026, 12, 28);
      final minimal = DriveItem(
        id: 'm1',
        name: 'simple.txt',
        type: DriveItemType.file,
        createdAt: now,
        updatedAt: now,
      );
      final json = minimal.toJson();
      expect(json.containsKey('parentId'), isFalse);
      expect(json.containsKey('revisions'), isFalse);
      expect(json.containsKey('starred'), isFalse);
      expect(json.containsKey('encrypted'), isFalse);
      expect(json.containsKey('deletedAt'), isFalse);

      final roundTrip = DriveItem.fromJson(json);
      expect(roundTrip.id, 'm1');
      expect(roundTrip.name, 'simple.txt');
      expect(roundTrip.starred, isFalse);
      expect(roundTrip.revisions, isEmpty);
    });
  });
}
