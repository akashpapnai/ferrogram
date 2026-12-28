import 'dart:convert';
import 'dart:io';

import 'package:ferrogram/models/drive_item.dart';
import 'package:ferrogram/models/storage_breakdown.dart';
import 'package:ferrogram/services/crypto_service.dart';
import 'package:ferrogram/services/database_service.dart';
import 'package:ferrogram/state/drive_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Everyday UX: DriveItem flags & serialization', () {
    test('starred syncs via JSON while pinnedOffline stays device-local', () {
      final now = DateTime.utc(2026, 12, 28, 12, 0);
      final item = DriveItem(
        id: 'i1',
        name: 'notes.md',
        type: DriveItemType.file,
        size: 120,
        starred: true,
        pinnedOffline: true,
        sha256: 'abc123',
        createdAt: now,
        updatedAt: now,
      );

      final json = item.toJson();
      expect(json['starred'], isTrue);
      expect(json.containsKey('pinnedOffline'), isFalse);

      final restored = DriveItem.fromJson(json);
      expect(restored.starred, isTrue);
      expect(restored.pinnedOffline, isFalse);

      final dbMap = item.toDbMap();
      expect(dbMap['starred'], 1);
      expect(dbMap['pinned_offline'], 1);
      final fromDb = DriveItem.fromDbMap(dbMap);
      expect(fromDb.starred, isTrue);
      expect(fromDb.pinnedOffline, isTrue);
    });
  });

  group('Everyday UX: DatabaseService v3 queries', () {
    late DatabaseService db;

    setUp(() async {
      db = DatabaseService();
      await db.openInMemory();
    });

    tearDown(() async {
      await db.close();
    });

    test('supports starred, recent, offline pins, and preserving pins on sync',
        () async {
      final t1 = DateTime.utc(2026, 12, 1);
      final t2 = DateTime.utc(2026, 12, 2);
      final t3 = DateTime.utc(2026, 12, 3);

      final a = DriveItem(
        id: 'a',
        name: 'alpha.pdf',
        type: DriveItemType.file,
        size: 1000,
        mimeType: 'application/pdf',
        sha256: 'hash-1',
        chunks: const [FileChunk(index: 0, messageId: 10, size: 1000)],
        createdAt: t1,
        updatedAt: t1,
      );
      final b = DriveItem(
        id: 'b',
        name: 'beta.png',
        type: DriveItemType.file,
        size: 2000,
        mimeType: 'image/png',
        sha256: 'hash-2',
        chunks: const [FileChunk(index: 0, messageId: 20, size: 2000)],
        createdAt: t2,
        updatedAt: t3,
      );
      final folder = DriveItem(
        id: 'f',
        name: 'Docs',
        type: DriveItemType.folder,
        createdAt: t2,
        updatedAt: t2,
      );

      await db.upsert(a);
      await db.upsert(b);
      await db.upsert(folder);

      await db.setStarred('a', true);
      await db.setStarred('f', true);
      await db.setPinnedOffline('b', true);

      final starred = await db.listStarred();
      expect(starred.map((e) => e.id).toList(), ['f', 'a']);

      final recent = await db.listRecent(limit: 10);
      expect(recent.map((e) => e.id).toList(), ['b', 'a']);

      final offline = await db.listPinnedOffline();
      expect(offline.map((e) => e.id).toList(), ['b']);

      // Simulate remote snapshot pull without pinnedOffline.
      final remoteB = b.copyWith(pinnedOffline: false);
      await db.replaceAll([a, remoteB, folder], preserveOfflinePins: true);
      final reloadedB = await db.getById('b');
      expect(reloadedB?.pinnedOffline, isTrue);

      await db.clearAllOfflinePins();
      expect(await db.listPinnedOffline(), isEmpty);
    });

    test('finds SHA-256 duplicates and protects shared chunk message IDs',
        () async {
      final t1 = DateTime.utc(2026, 12, 1);
      final t2 = DateTime.utc(2026, 12, 2);

      final original = DriveItem(
        id: 'orig',
        name: 'report.pdf',
        type: DriveItemType.file,
        size: 5000,
        sha256: 'same-hash',
        chunks: const [FileChunk(index: 0, messageId: 777, size: 5000)],
        createdAt: t1,
        updatedAt: t1,
      );
      final copy = DriveItem(
        id: 'copy',
        name: 'report-copy.pdf',
        type: DriveItemType.file,
        size: 5000,
        sha256: 'same-hash',
        chunks: const [FileChunk(index: 0, messageId: 777, size: 5000)],
        createdAt: t2,
        updatedAt: t2,
      );
      final unique = DriveItem(
        id: 'uniq',
        name: 'notes.txt',
        type: DriveItemType.file,
        size: 100,
        sha256: 'other-hash',
        chunks: const [FileChunk(index: 0, messageId: 888, size: 100)],
        createdAt: t2,
        updatedAt: t2,
      );

      await db.upsert(original);
      await db.upsert(copy);
      await db.upsert(unique);

      final match = await db.findActiveBySha256(
        'same-hash',
        encrypted: false,
        size: 5000,
      );
      expect(match?.id, 'orig');

      final referencedExcludingCopy =
          await db.collectReferencedMessageIds(excludeItemIds: {'copy'});
      expect(referencedExcludingCopy, contains(777));
      expect(referencedExcludingCopy, contains(888));

      final referencedExcludingBoth = await db.collectReferencedMessageIds(
        excludeItemIds: {'orig', 'copy'},
      );
      expect(referencedExcludingBoth.contains(777), isFalse);
      expect(referencedExcludingBoth, contains(888));
    });
  });

  group('Everyday UX: Sorting, filtering, and duplicate breakdown', () {
    final t1 = DateTime.utc(2026, 1, 1);
    final t2 = DateTime.utc(2026, 6, 1);
    final t3 = DateTime.utc(2026, 12, 1);

    final items = [
      DriveItem(
        id: 'folder',
        name: 'Zebra Folder',
        type: DriveItemType.folder,
        createdAt: t1,
        updatedAt: t1,
      ),
      DriveItem(
        id: 'img',
        name: 'b_photo.jpg',
        type: DriveItemType.file,
        size: 300,
        mimeType: 'image/jpeg',
        sha256: 'dup',
        pinnedOffline: true,
        createdAt: t1,
        updatedAt: t2,
      ),
      DriveItem(
        id: 'img2',
        name: 'a_photo_copy.jpg',
        type: DriveItemType.file,
        size: 300,
        mimeType: 'image/jpeg',
        sha256: 'dup',
        encrypted: true,
        createdAt: t3,
        updatedAt: t3,
      ),
      DriveItem(
        id: 'song',
        name: 'track.mp3',
        type: DriveItemType.file,
        size: 1000,
        mimeType: 'audio/mpeg',
        createdAt: t2,
        updatedAt: t1,
      ),
    ];

    test('keeps folders first for All and sorts by name, size, date, and type',
        () {
      final byNameAsc = DriveController.applyFilterAndSort(
        items,
        filter: DriveFilter.all,
        sortField: DriveSortField.name,
        sortAscending: true,
      );
      expect(byNameAsc.map((e) => e.id).toList(), ['folder', 'img2', 'img', 'song']);

      final bySizeDesc = DriveController.applyFilterAndSort(
        items,
        filter: DriveFilter.all,
        sortField: DriveSortField.size,
        sortAscending: false,
      );
      expect(bySizeDesc.first.id, 'folder');
      expect(bySizeDesc[1].id, 'song');

      final byDateDesc = DriveController.applyFilterAndSort(
        items,
        filter: DriveFilter.all,
        sortField: DriveSortField.updatedAt,
        sortAscending: false,
      );
      expect(byDateDesc.map((e) => e.id).toList(), ['folder', 'img2', 'img', 'song']);

      final byTypeAsc = DriveController.applyFilterAndSort(
        items,
        filter: DriveFilter.all,
        sortField: DriveSortField.type,
        sortAscending: true,
      );
      expect(byTypeAsc.map((e) => e.id).toList(), ['folder', 'img2', 'img', 'song']);
    });

    test('filters categories, encrypted, and offline files', () {
      expect(
        DriveController.applyFilterAndSort(
          items,
          filter: DriveFilter.images,
          sortField: DriveSortField.name,
          sortAscending: true,
        ).map((e) => e.id).toList(),
        ['img2', 'img'],
      );
      expect(
        DriveController.applyFilterAndSort(
          items,
          filter: DriveFilter.audio,
          sortField: DriveSortField.name,
          sortAscending: true,
        ).map((e) => e.id).toList(),
        ['song'],
      );
      expect(
        DriveController.applyFilterAndSort(
          items,
          filter: DriveFilter.encrypted,
          sortField: DriveSortField.name,
          sortAscending: true,
        ).map((e) => e.id).toList(),
        ['img2'],
      );
      expect(
        DriveController.applyFilterAndSort(
          items,
          filter: DriveFilter.offline,
          sortField: DriveSortField.name,
          sortAscending: true,
        ).map((e) => e.id).toList(),
        ['img'],
      );
    });

    test('computes duplicate groups ordered oldest first', () {
      final breakdown = StorageBreakdown.fromFiles(items);
      expect(breakdown.duplicateGroups.length, 1);
      expect(breakdown.duplicateFileCount, 1);
      expect(breakdown.reclaimableDuplicateBytes, 300);
      expect(breakdown.duplicateGroups.first.files.first.id, 'img');
      expect(breakdown.duplicateGroups.first.extras.single.id, 'img2');
    });

    test('CryptoService.sha256File matches sha256Hex', () async {
      final dir = await Directory.systemTemp.createTemp('fg_sha_test_');
      try {
        final file = File('${dir.path}/sample.bin');
        final bytes = utf8.encode('ferrogram deduplication test payload');
        await file.writeAsBytes(bytes);

        final fileHash = await CryptoService.sha256File(file.path);
        expect(fileHash, equals(CryptoService.sha256Hex(bytes)));
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });
}
