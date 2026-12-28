import 'package:ferrogram/models/drive_item.dart';
import 'package:ferrogram/services/database_service.dart';
import 'package:ferrogram/services/index_merge_service.dart';
import 'package:ferrogram/widgets/drive_item_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('DriveItem normalizes tags and round-trips tags + colorHex', () {
    final now = DateTime.now().toUtc();
    final tags = DriveItem.normalizeTags([
      ' Work ',
      'work',
      '',
      '  tax   2026  ',
      'Finance',
    ]);
    expect(tags, ['Work', 'tax 2026', 'Finance']);

    final item = DriveItem(
      id: 'folder-1',
      name: 'Projects',
      type: DriveItemType.folder,
      tags: tags,
      colorHex: '#3FB950',
      createdAt: now,
      updatedAt: now,
    );
    final json = item.toJson();
    final fromJson = DriveItem.fromJson(json);
    expect(fromJson.tags, ['Work', 'tax 2026', 'Finance']);
    expect(fromJson.colorHex, '#3FB950');
    expect(parseFolderColorHex(fromJson.colorHex), const Color(0xFF3FB950));
    expect(parseFolderColorHex('invalid'), isNull);
  });

  test('DatabaseService persists, lists, and searches by tags and folder color',
      () async {
    final db = DatabaseService();
    await db.openInMemory();
    addTearDown(db.close);

    final now = DateTime.now().toUtc();
    await db.upsert(
      DriveItem(
        id: 'f1',
        name: 'Taxes',
        type: DriveItemType.folder,
        tags: const ['Finance', '2026'],
        colorHex: '#F5B301',
        createdAt: now,
        updatedAt: now,
      ),
    );
    await db.upsert(
      DriveItem(
        id: 'doc1',
        name: 'Receipt.pdf',
        type: DriveItemType.file,
        size: 1024,
        tags: const ['finance', 'Receipts'],
        createdAt: now,
        updatedAt: now,
      ),
    );

    final allTags = await db.listAllTags();
    expect(allTags, ['2026', 'Finance', 'Receipts']);

    final financeItems = await db.listByTag('FINANCE');
    expect(financeItems.map((e) => e.id).toSet(), {'f1', 'doc1'});

    final searchByTag = await db.search('receipts');
    expect(searchByTag.map((e) => e.id), ['doc1']);

    final storedFolder = await db.getById('f1');
    expect(storedFolder?.colorHex, '#F5B301');
  });

  test('IndexMergeService keeps newer tags and folder color updates', () {
    final t1 = DateTime.utc(2026, 12, 1, 10);
    final t2 = DateTime.utc(2026, 12, 1, 11);
    final local = DriveItem(
      id: 'f1',
      name: 'Work',
      type: DriveItemType.folder,
      tags: const ['old'],
      colorHex: '#58A6FF',
      createdAt: t1,
      updatedAt: t1,
    );
    final remote = local.copyWith(
      tags: const ['priority', 'q4'],
      colorHex: '#F85149',
      updatedAt: t2,
    );

    final merged = IndexMergeService.merge(
      localItems: [local],
      remoteItems: [remote],
      nowUtc: t2,
    );
    expect(merged.items.single.tags, ['priority', 'q4']);
    expect(merged.items.single.colorHex, '#F85149');
  });
}
