import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:ferrogram/models/drive_item.dart';
import 'package:ferrogram/models/storage_breakdown.dart';
import 'package:ferrogram/models/telegram_session.dart';
import 'package:ferrogram/models/transfer_task.dart';
import 'package:ferrogram/services/crypto_service.dart';
import 'package:ferrogram/services/database_service.dart';
import 'package:ferrogram/services/format_utils.dart';
import 'package:ferrogram/services/spreadsheet_parser.dart';
import 'package:ferrogram/services/telegram_socket.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CryptoService', () {
    final crypto = CryptoService();

    test('round-trips AES-256-GCM encryption and decryption', () async {
      final plaintext = Uint8List.fromList(utf8.encode('hello FerroGram!'));
      final encrypted = await crypto.encrypt(plaintext, 'correct horse battery');

      expect(crypto.isEncryptedBlob(encrypted), isTrue);
      expect(encrypted, isNot(equals(plaintext)));

      final decrypted = await crypto.decrypt(encrypted, 'correct horse battery');
      expect(decrypted, equals(plaintext));
    });

    test('fails decryption with wrong passphrase', () async {
      final plaintext = Uint8List.fromList(utf8.encode('secret data'));
      final encrypted = await crypto.encrypt(plaintext, 'pass-1');

      expect(
        () => crypto.decrypt(encrypted, 'wrong-pass'),
        throwsA(anything),
      );
    });
  });

  group('DatabaseService', () {
    late DatabaseService db;

    setUp(() async {
      db = DatabaseService();
      await db.openInMemory();
    });

    tearDown(() async {
      await db.close();
    });

    test('supports folders, files, search, subtree collection, and storage sum',
        () async {
      final now = DateTime.now().toUtc();
      final rootFolder = DriveItem(
        id: 'f1',
        name: 'Photos',
        type: DriveItemType.folder,
        createdAt: now,
        updatedAt: now,
      );
      final fileA = DriveItem(
        id: 'a1',
        parentId: 'f1',
        name: 'sunset.jpg',
        type: DriveItemType.file,
        size: 4096,
        mimeType: 'image/jpeg',
        encrypted: true,
        chunks: const [
          FileChunk(index: 0, messageId: 101, size: 4145, encrypted: true),
        ],
        createdAt: now,
        updatedAt: now,
      );

      await db.upsert(rootFolder);
      await db.upsert(fileA);

      final rootItems = await db.listChildren(null);
      expect(rootItems.length, 1);
      expect(rootItems.first.name, 'Photos');

      final folderItems = await db.listChildren('f1');
      expect(folderItems.length, 1);
      expect(folderItems.first.encrypted, isTrue);
      expect(folderItems.first.chunks.first.messageId, 101);

      final searchHit = await db.search('SUN');
      expect(searchHit.map((e) => e.id), ['a1']);

      expect(await db.totalBytesUsed(), 4096);

      final subtree = await db.collectSubtree('f1');
      expect(subtree.map((e) => e.id).toSet(), {'f1', 'a1'});

      await db.deleteByIds(subtree.map((e) => e.id));
      expect(await db.listAll(), isEmpty);
    });
  });

  group('TelegramSessionData', () {
    test('encodes and decodes session JSON with storage channel', () {
      const original = TelegramSessionData(
        apiId: 123456,
        apiHash: 'abcdef0123456789',
        dcId: 2,
        dcIp: '149.154.167.50',
        dcPort: 443,
        authKeyJson: '{"id":1,"salt":2,"key":"00"}',
        userDisplayName: 'Akash',
        userPhone: '+15551234567',
        channel: StorageChannel(
          id: 999,
          accessHash: 888,
          title: 'FerroGram Drive',
        ),
        indexMessageId: 42,
      );

      final restored = TelegramSessionData.decode(original.encode());
      expect(restored.apiId, 123456);
      expect(restored.isAuthorized, isTrue);
      expect(restored.hasChannel, isTrue);
      expect(restored.channel!.title, 'FerroGram Drive');
      expect(restored.indexMessageId, 42);
    });
  });

  test('FormatUtils formats byte sizes', () {
    expect(FormatUtils.formatBytes(512), '512 B');
    expect(FormatUtils.formatBytes(2048), '2.0 KB');
    expect(FormatUtils.formatBytes(5 * 1024 * 1024), '5.0 MB');
    expect(FormatUtils.formatSpeed(2 * 1024 * 1024), '2.0 MB/s');
    expect(FormatUtils.formatEta(10 * 1024 * 1024, 2 * 1024 * 1024), '~5s left');
    expect(FormatUtils.formatEta(125 * 1024, 1024), '~2m 5s left');
  });

  test('TelegramIoSocket allows sequential subscriptions without closing',
      () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    Socket? peer;
    final peerReady = server.first.then((s) => peer = s);

    final clientSocket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      server.port,
    );
    await peerReady;

    final adapter = TelegramIoSocket(clientSocket);

    // First subscription (simulates tg.Client.authorize)
    final first = Completer<Uint8List>();
    final sub1 = adapter.receiver.listen(first.complete);
    peer!.add([1, 2, 3]);
    await peer!.flush();
    expect(await first.future, equals([1, 2, 3]));
    await sub1.cancel();

    // Second subscription (simulates tg.Client encrypted transport)
    final second = Completer<Uint8List>();
    final sub2 = adapter.receiver.listen(second.complete);
    peer!.add([4, 5, 6]);
    await peer!.flush();
    expect(await second.future, equals([4, 5, 6]));

    await sub2.cancel();
    await adapter.close();
    await peer!.close();
    await server.close();
  });

  group('TransferControl', () {
    test('pauses until resumed', () async {
      final control = TransferControl();
      var passed = false;

      control.pause();
      final future = control.checkpoint().then((_) => passed = true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(passed, isFalse);

      control.resume();
      await future;
      expect(passed, isTrue);
    });

    test('cancel unblocks paused checkpoint with TransferCancelledException',
        () async {
      final control = TransferControl();
      control.pause();

      final expectation = expectLater(
        control.checkpoint(),
        throwsA(isA<TransferCancelledException>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      control.cancel();
      await expectation;
    });
  });

  test('DatabaseService detects duplicates and generates unique names',
      () async {
    final db = DatabaseService();
    await db.openInMemory();
    final now = DateTime.now().toUtc();

    await db.upsert(
      DriveItem(
        id: '1',
        name: 'a.jpg',
        type: DriveItemType.file,
        createdAt: now,
        updatedAt: now,
      ),
    );
    await db.upsert(
      DriveItem(
        id: '2',
        name: 'a (1).jpg',
        type: DriveItemType.file,
        createdAt: now,
        updatedAt: now,
      ),
    );
    await db.upsert(
      DriveItem(
        id: '3',
        name: 'Docs',
        type: DriveItemType.folder,
        createdAt: now,
        updatedAt: now,
      ),
    );

    final dup = await db.findChildByName(null, 'A.JPG');
    expect(dup?.id, '1');

    expect(
      await db.generateUniqueName(null, 'a.jpg', isFolder: false),
      'a (2).jpg',
    );
    expect(
      await db.generateUniqueName(null, 'Docs', isFolder: true),
      'Docs (1)',
    );
    expect(
      await db.generateUniqueName(null, 'new.txt', isFolder: false),
      'new.txt',
    );

    await db.close();
  });

  test('DatabaseService moves subtrees to Trash and restores them cleanly',
      () async {
    final db = DatabaseService();
    await db.openInMemory();
    final now = DateTime.now().toUtc();

    await db.upsert(
      DriveItem(
        id: 'folder1',
        name: 'Archive',
        type: DriveItemType.folder,
        createdAt: now,
        updatedAt: now,
      ),
    );
    await db.upsert(
      DriveItem(
        id: 'file1',
        parentId: 'folder1',
        name: 'notes.pdf',
        type: DriveItemType.file,
        size: 2048,
        createdAt: now,
        updatedAt: now,
      ),
    );

    final subtree = await db.collectSubtree('folder1');
    await db.markTrashed(subtree.map((e) => e.id), now);

    expect(await db.listChildren(null), isEmpty);
    expect(await db.search('notes'), isEmpty);
    expect(await db.findChildByName('folder1', 'notes.pdf'), isNull);
    expect(await db.totalBytesUsed(), 0);

    final topTrashed = await db.listTrashedTopLevel();
    expect(topTrashed.map((e) => e.id), ['folder1']);
    expect(await db.trashCount(), 1);

    await db.restoreFromTrash(
      subtree.map((e) => e.id),
      rootId: 'folder1',
    );

    expect((await db.listChildren(null)).map((e) => e.id), ['folder1']);
    expect((await db.listChildren('folder1')).map((e) => e.id), ['file1']);
    expect(await db.totalBytesUsed(), 2048);
    expect(await db.trashCount(), 0);

    await db.close();
  });

  test('StorageBreakdown classifies active files and ranks largest first', () {
    final now = DateTime.now().toUtc();
    final breakdown = StorageBreakdown.fromFiles([
      DriveItem(
        id: '1',
        name: 'clip.mp4',
        type: DriveItemType.file,
        size: 5000,
        mimeType: 'video/mp4',
        createdAt: now,
        updatedAt: now,
      ),
      DriveItem(
        id: '2',
        name: 'photo.png',
        type: DriveItemType.file,
        size: 2000,
        mimeType: 'image/png',
        createdAt: now,
        updatedAt: now,
      ),
      DriveItem(
        id: '3',
        name: 'report.pdf',
        type: DriveItemType.file,
        size: 1000,
        mimeType: 'application/pdf',
        createdAt: now,
        updatedAt: now,
      ),
      DriveItem(
        id: '4',
        name: 'deleted.mp4',
        type: DriveItemType.file,
        size: 99999,
        mimeType: 'video/mp4',
        createdAt: now,
        updatedAt: now,
        deletedAt: now,
      ),
      DriveItem(
        id: '5',
        name: 'Folder',
        type: DriveItemType.folder,
        createdAt: now,
        updatedAt: now,
      ),
    ]);

    expect(breakdown.totalFiles, 3);
    expect(breakdown.totalBytes, 8000);
    expect(
      breakdown.categories.map((c) => c.category).toList(),
      [
        StorageCategory.videos,
        StorageCategory.images,
        StorageCategory.documents,
      ],
    );
    expect(breakdown.largestFiles.first.id, '1');
  });

  group('SpreadsheetParser', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('ferrogram_sheet_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('parses CSV with quoted commas, escaped quotes, and trailing empty row',
        () async {
      final csvFile = File('${tempDir.path}/data.csv');
      await csvFile.writeAsString(
        'Name,Note,Count\r\n'
        '"Doe, Jane","Said ""hi""",3\r\n'
        'Bob,Simple,7\r\n'
        '\r\n',
      );

      final workbook = await SpreadsheetParser.parseFile(csvFile);
      expect(workbook.sheets.length, 1);
      final sheet = workbook.sheets.first;
      expect(sheet.totalRows, 3);
      expect(sheet.totalCols, 3);
      expect(sheet.truncated, isFalse);
      expect(sheet.rows[0], ['Name', 'Note', 'Count']);
      expect(sheet.rows[1], ['Doe, Jane', 'Said "hi"', '3']);
      expect(sheet.rows[2], ['Bob', 'Simple', '7']);
    });

    test('parses TSV files', () async {
      final tsvFile = File('${tempDir.path}/data.tsv');
      await tsvFile.writeAsString('A\tB\n1\t2\n');

      final workbook = await SpreadsheetParser.parseFile(tsvFile);
      final sheet = workbook.sheets.first;
      expect(sheet.rows, [
        ['A', 'B'],
        ['1', '2'],
      ]);
    });

    test('parses minimal XLSX archive with shared strings, inline strings, bools, and numbers',
        () async {
      final archive = Archive();

      void addXml(String path, String xml) {
        final bytes = utf8.encode(xml);
        archive.addFile(ArchiveFile(path, bytes.length, bytes));
      }

      addXml(
        'xl/sharedStrings.xml',
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        '<si><t>Item</t></si>'
        '<si><t>Widget</t></si>'
        '</sst>',
      );
      addXml(
        'xl/workbook.xml',
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<sheets><sheet name="Inventory" sheetId="1" r:id="rId1"/></sheets>'
        '</workbook>',
      );
      addXml(
        'xl/_rels/workbook.xml.rels',
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Target="worksheets/sheet1.xml"/>'
        '</Relationships>',
      );
      addXml(
        'xl/worksheets/sheet1.xml',
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        '<sheetData>'
        '<row r="1">'
        '<c r="A1" t="s"><v>0</v></c>'
        '<c r="B1" t="inlineStr"><is><t>Status</t></is></c>'
        '<c r="C1" t="inlineStr"><is><t>Qty</t></is></c>'
        '<c r="D1" t="inlineStr"><is><t>Active</t></is></c>'
        '</row>'
        '<row r="2">'
        '<c r="A2" t="s"><v>1</v></c>'
        '<c r="C2"><v>42</v></c>'
        '<c r="D2" t="b"><v>1</v></c>'
        '</row>'
        '</sheetData>'
        '</worksheet>',
      );

      final zipBytes = ZipEncoder().encode(archive);
      final xlsxFile = File('${tempDir.path}/sample.xlsx');
      await xlsxFile.writeAsBytes(zipBytes);

      final workbook = await SpreadsheetParser.parseFile(xlsxFile);
      expect(workbook.sheets.length, 1);
      final sheet = workbook.sheets.first;
      expect(sheet.name, 'Inventory');
      expect(sheet.totalRows, 2);
      expect(sheet.totalCols, 4);
      expect(sheet.truncated, isFalse);
      expect(sheet.rows[0], ['Item', 'Status', 'Qty', 'Active']);
      expect(sheet.rows[1], ['Widget', '', '42', 'TRUE']);
    });

    test('rejects oversized spreadsheets before parsing', () {
      expect(
        () => SpreadsheetParser.checkSizeLimit(
          'huge.xlsx',
          SpreadsheetParser.maxXlsxFileBytes + 1,
        ),
        throwsA(isA<SpreadsheetTooLargeException>()),
      );
      expect(
        () => SpreadsheetParser.checkSizeLimit(
          'huge.csv',
          SpreadsheetParser.maxDelimitedFileBytes + 1,
        ),
        throwsA(isA<SpreadsheetTooLargeException>()),
      );
      expect(
        () => SpreadsheetParser.checkSizeLimit(
          'ok.xlsx',
          SpreadsheetParser.maxXlsxFileBytes,
        ),
        returnsNormally,
      );
    });

    test('caps preview rows while accurately counting total rows in CSV',
        () async {
      final buf = StringBuffer('Index,Value\n');
      for (var i = 1; i <= 750; i++) {
        buf.writeln('$i,row_$i');
      }
      final csvFile = File('${tempDir.path}/big.csv');
      await csvFile.writeAsString(buf.toString());

      final workbook = await SpreadsheetParser.parseFile(csvFile);
      final sheet = workbook.sheets.first;
      expect(sheet.truncated, isTrue);
      expect(sheet.rows.length, SpreadsheetParser.maxPreviewRows);
      expect(sheet.totalRows, 751);
      expect(sheet.rows.first, ['Index', 'Value']);
      expect(sheet.rows.last, ['499', 'row_499']);
    });
  });
}
