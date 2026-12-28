import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:ferrogram/services/zip_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('identifies zip archives and excludes office containers', () {
    expect(ZipService.isZipFile(fileName: 'backup.zip'), isTrue);
    expect(
      ZipService.isZipFile(
        fileName: 'archive.bin',
        mimeType: 'application/zip',
      ),
      isTrue,
    );
    expect(ZipService.isZipFile(fileName: 'report.docx'), isFalse);
    expect(ZipService.isZipFile(fileName: 'sheet.xlsx'), isFalse);
    expect(ZipService.isZipFile(fileName: 'deck.pptx'), isFalse);
  });

  test('rejects path-traversal archive entries', () {
    expect(ZipService.sanitizeEntryPath('../evil.sh'), isNull);
    expect(ZipService.sanitizeEntryPath('a/../../evil.sh'), isNull);
    expect(ZipService.sanitizeEntryPath('/etc/passwd'), isNull);
    expect(ZipService.sanitizeEntryPath(r'C:\Windows\System32\cmd.exe'), isNull);
    expect(ZipService.sanitizeEntryPath('good\x00bad.txt'), isNull);
    expect(
      ZipService.sanitizeEntryPath('docs/notes/hello.txt'),
      'docs/notes/hello.txt',
    );
    expect(
      ZipService.sanitizeEntryPath(r'docs\notes\hello.txt'),
      'docs/notes/hello.txt',
    );
  });

  test('enforces preview size cap before opening oversized archives', () {
    expect(
      () => ZipService.checkPreviewSizeLimit(
        ZipService.maxZipPreviewBytes + 1,
      ),
      throwsA(isA<ZipTooLargeException>()),
    );
  });

  test('lists and safely extracts single entry and full archive', () async {
    final tmp = await Directory.systemTemp.createTemp('fg_zip_service_test');
    addTearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    final zipFile = File('${tmp.path}/sample.zip');
    final archive = Archive()
      ..addFile(ArchiveFile('docs/readme.txt', 11, utf8.encode('hello world')))
      ..addFile(ArchiveFile('src/app.dart', 13, utf8.encode('void main(){}')))
      ..addFile(ArchiveFile('../escape.txt', 4, utf8.encode('nope')));
    await zipFile.writeAsBytes(ZipEncoder().encode(archive), flush: true);

    final listing = await ZipService.listEntries(zipFile);
    expect(listing.totalEntries, 2);
    expect(listing.entries.map((e) => e.name), containsAll([
      'docs/readme.txt',
      'src/app.dart',
    ]));

    final singleDest = '${tmp.path}/readme.txt';
    await ZipService.extractSingleEntry(
      zipFile: zipFile,
      entryName: 'docs/readme.txt',
      destPath: singleDest,
    );
    expect(await File(singleDest).readAsString(), 'hello world');

    final outDir = '${tmp.path}/extracted';
    final res = await ZipService.extractAll(
      zipFile: zipFile,
      outputDir: outDir,
    );
    expect(res.extracted, 2);
    expect(res.skipped, 1);
    expect(
      await File('$outDir/src/app.dart').readAsString(),
      'void main(){}',
    );
    expect(await File('${tmp.path}/escape.txt').exists(), isFalse);
  });
}
