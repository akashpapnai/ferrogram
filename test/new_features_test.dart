import 'dart:io';

import 'package:ferrogram/models/drive_item.dart';
import 'package:ferrogram/models/pending_upload.dart';
import 'package:ferrogram/services/cached_content_search_service.dart';
import 'package:ferrogram/services/database_service.dart';
import 'package:ferrogram/services/docx_codec.dart';
import 'package:ferrogram/services/markdown_links.dart';
import 'package:ferrogram/services/pptx_codec.dart';
import 'package:ferrogram/services/xlsx_codec.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PendingUpload & resumable checkpoints', () {
    test('buildKey scopes deterministically by sha256, channel, and mode', () {
      final k1 = PendingUpload.buildKey(
        channelId: 100,
        filePath: '/a/video.mp4',
        fileSize: 1024,
        chunkSize: 512,
        encrypted: true,
        sha256: 'abc123',
      );
      final k2 = PendingUpload.buildKey(
        channelId: 100,
        filePath: '/b/renamed.mp4',
        fileSize: 1024,
        chunkSize: 512,
        encrypted: true,
        sha256: 'abc123',
      );
      final k3 = PendingUpload.buildKey(
        channelId: 100,
        filePath: '/a/video.mp4',
        fileSize: 1024,
        chunkSize: 512,
        encrypted: false,
        sha256: 'abc123',
      );
      expect(k1, k2);
      expect(k1, isNot(k3));
    });

    test('round-trips through SQLite pending_uploads table', () async {
      final db = DatabaseService();
      await db.openInMemory();
      addTearDown(db.close);

      final key = PendingUpload.buildKey(
        channelId: 42,
        filePath: '/tmp/movie.mkv',
        fileSize: 100 * 1024 * 1024,
        chunkSize: 32 * 1024 * 1024,
        encrypted: true,
        sha256: 'deadbeef',
      );
      final pending = PendingUpload(
        uploadKey: key,
        filePath: '/tmp/movie.mkv',
        effectiveName: 'movie.mkv',
        parentId: 'folder-1',
        channelId: 42,
        fileSize: 100 * 1024 * 1024,
        chunkSize: 32 * 1024 * 1024,
        totalChunks: 4,
        encrypted: true,
        sha256: 'deadbeef',
        chunks: const [
          FileChunk(index: 0, messageId: 1001, size: 33554496, encrypted: true),
          FileChunk(index: 1, messageId: 1002, size: 33554496, encrypted: true),
        ],
        updatedAt: DateTime.utc(2027, 1, 2),
      );
      await db.upsertPendingUpload(pending);

      final fetched = await db.getPendingUpload(key);
      expect(fetched, isNotNull);
      expect(fetched!.completedChunks, 2);
      expect(fetched.uploadedRawBytes, 64 * 1024 * 1024);
      expect(fetched.chunks.map((c) => c.messageId).toList(), [1001, 1002]);

      final listed = await db.listPendingUploads(channelId: 42);
      expect(listed.length, 1);

      await db.deletePendingUpload(key);
      expect(await db.getPendingUpload(key), isNull);
    });
  });

  group('FTS5 cached content search & rich document extraction', () {
    test('buildFtsQuery supports quoted phrases and prefix terms', () {
      expect(
        DatabaseService.buildFtsQuery('budget "quarterly report"'),
        'budget* AND "quarterly report"',
      );
      expect(DatabaseService.buildFtsQuery('   '), '');
    });

    test('searchCachedContentRanked returns snippets and ranks matches', () async {
      final db = DatabaseService();
      await db.openInMemory();
      addTearDown(db.close);

      final now = DateTime.utc(2027, 1, 2);
      final noteA = DriveItem(
        id: 'n1',
        name: 'architecture.md',
        type: DriveItemType.file,
        mimeType: 'text/markdown',
        createdAt: now,
        updatedAt: now,
      );
      final noteB = DriveItem(
        id: 'n2',
        name: 'notes.txt',
        type: DriveItemType.file,
        mimeType: 'text/plain',
        createdAt: now,
        updatedAt: now,
      );
      await db.upsert(noteA);
      await db.upsert(noteB);
      await db.upsertCachedContentIndex(
        itemId: noteA.id,
        updatedAt: now.millisecondsSinceEpoch,
        modifiedAt: now.millisecondsSinceEpoch,
        cachePath: '/tmp/n1',
        content: 'FerroGram uses encryption and chunked uploads for backup.',
      );
      await db.upsertCachedContentIndex(
        itemId: noteB.id,
        updatedAt: now.millisecondsSinceEpoch,
        modifiedAt: now.millisecondsSinceEpoch,
        cachePath: '/tmp/n2',
        content: 'Unrelated shopping list with apples and bread.',
      );

      final hits = await db.searchCachedContentRanked('chunked uploads');
      expect(hits.length, 1);
      expect(hits.first.item.id, 'n1');
      expect(hits.first.snippet, isNotNull);
      expect(hits.first.snippet!, contains('«'));
    });

    test('extractSearchableText parses DOCX, XLSX, and PPTX files', () async {
      final tmp = await Directory.systemTemp.createTemp('fg_search_test_');
      addTearDown(() => tmp.delete(recursive: true));
      final now = DateTime.utc(2027, 1, 2);

      final docxBytes = DocxCodec.encode(
        DocxDocument.fromPlainText('Quarterly roadmap milestone alpha'),
      );
      final docxFile = File('${tmp.path}/plan.docx')
        ..writeAsBytesSync(docxBytes);
      final docxText = await CachedContentSearchService.extractSearchableText(
        DriveItem(
          id: 'd1',
          name: 'plan.docx',
          type: DriveItemType.file,
          createdAt: now,
          updatedAt: now,
        ),
        docxFile,
      );
      expect(docxText, contains('milestone alpha'));

      final wb = ExcelWorkbook.empty()
        ..sheets.first.setCell(0, 0, 'RevenueForecast')
        ..sheets.first.setCell(0, 1, '42000');
      final xlsxFile = File('${tmp.path}/budget.xlsx')
        ..writeAsBytesSync(XlsxCodec.encodeXlsx(wb));
      final xlsxText = await CachedContentSearchService.extractSearchableText(
        DriveItem(
          id: 'x1',
          name: 'budget.xlsx',
          type: DriveItemType.file,
          createdAt: now,
          updatedAt: now,
        ),
        xlsxFile,
      );
      expect(xlsxText, contains('RevenueForecast'));

      final pres = PptxPresentation(
        slides: [
          PptxSlide(
            title: 'Launch Keynote',
            body: 'Ship faster with FerroGram',
            notes: 'Remind team about backups',
          ),
        ],
      );
      final pptxFile = File('${tmp.path}/deck.pptx')
        ..writeAsBytesSync(PptxCodec.encode(pres));
      final pptxText = await CachedContentSearchService.extractSearchableText(
        DriveItem(
          id: 'p1',
          name: 'deck.pptx',
          type: DriveItemType.file,
          createdAt: now,
          updatedAt: now,
        ),
        pptxFile,
      );
      expect(pptxText, contains('Launch Keynote'));
      expect(pptxText, contains('backups'));
    });
  });

  group('Markdown wikilinks & backlinks helper', () {
    test('parses targets, aliases, and headings', () {
      final link = MarkdownLinks.parseInner('Roadmap#Phase 2|Q2 Plan');
      expect(link, isNotNull);
      expect(link!.target, 'Roadmap');
      expect(link.heading, 'Phase 2');
      expect(link.displayLabel, 'Q2 Plan');
    });

    test('resolves matching note preferring same folder', () {
      final now = DateTime.utc(2027, 1, 2);
      final global = DriveItem(
        id: 'g1',
        parentId: 'other',
        name: 'Index.md',
        type: DriveItemType.file,
        createdAt: now,
        updatedAt: now,
      );
      final local = DriveItem(
        id: 'l1',
        parentId: 'work',
        name: 'Index.md',
        type: DriveItemType.file,
        createdAt: now,
        updatedAt: now,
      );
      expect(
        MarkdownLinks.resolveNote(
          'Index',
          [global, local],
          currentParentId: 'work',
        )?.id,
        'l1',
      );
      expect(MarkdownLinks.normalizeNewNoteName('New Idea'), 'New Idea.md');
    });

    test('extractOutgoingLinks deduplicates and skips embeds', () {
      final links = MarkdownLinks.extractOutgoingLinks(
        'See [[Alpha]], [[alpha|Alias]], ![[shot.png]], and [[Beta#Intro]].',
      );
      expect(links.map((l) => l.target).toList(), ['Alpha', 'Beta']);
    });
  });
}
