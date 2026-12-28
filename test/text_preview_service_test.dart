import 'dart:convert';
import 'dart:io';

import 'package:ferrogram/services/text_preview_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('classifies text and code files while excluding markdown and csv', () {
    expect(
      TextPreviewService.isTextOrCode(fileName: 'main.dart'),
      isTrue,
    );
    expect(
      TextPreviewService.isTextOrCode(fileName: 'app.log'),
      isTrue,
    );
    expect(
      TextPreviewService.isTextOrCode(
        fileName: 'config',
        mimeType: 'application/json',
      ),
      isTrue,
    );
    expect(
      TextPreviewService.isTextOrCode(fileName: 'Dockerfile'),
      isTrue,
    );
    expect(
      TextPreviewService.isTextOrCode(fileName: 'README.md'),
      isFalse,
    );
    expect(
      TextPreviewService.isTextOrCode(fileName: 'data.csv'),
      isFalse,
    );
    expect(
      TextPreviewService.isTextOrCode(fileName: 'movie.mp4'),
      isFalse,
    );
  });

  test('rejects binary payloads with BinaryPreviewException', () {
    expect(
      () => TextPreviewService.decodePreviewBytes(
        bytes: [0x89, 0x50, 0x4E, 0x47, 0x00, 0x00],
        fileName: 'fake.txt',
        totalFileBytes: 6,
      ),
      throwsA(isA<BinaryPreviewException>()),
    );
  });

  test('truncates oversized files and line counts safely', () async {
    final dir = await Directory.systemTemp.createTemp('fg_text_preview_test');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    final file = File('${dir.path}/huge.log');
    final line = 'INFO 2026-12-28 request completed successfully\n';
    final buf = StringBuffer();
    while (buf.length < TextPreviewService.maxPreviewBytes + 4096) {
      buf.write(line);
    }
    await file.writeAsString(buf.toString(), flush: true);

    final result = await TextPreviewService.loadFromFile(
      file,
      fileName: 'huge.log',
      totalFileBytes: 50 * 1024 * 1024,
    );
    expect(result.truncated, isTrue);
    expect(result.truncatedLines, isTrue);
    expect(result.previewBytes, TextPreviewService.maxPreviewBytes);
    expect(result.lines.length, TextPreviewService.maxPreviewLines);
    expect(result.language, 'log');
  });

  test('streams only preview slice over HTTP Range', () async {
    final payload = utf8.encode('hello world\n' * 100);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));

    String? seenRange;
    server.listen((req) async {
      seenRange = req.headers.value(HttpHeaders.rangeHeader);
      req.response.statusCode = HttpStatus.partialContent;
      req.response.add(payload);
      await req.response.close();
    });

    final uri = Uri.parse('http://127.0.0.1:${server.port}/stream/1/huge.log');
    final result = await TextPreviewService.loadFromStreamUri(
      uri,
      fileName: 'huge.log',
      totalFileBytes: 20 * 1024 * 1024,
    );
    expect(
      seenRange,
      'bytes=0-${TextPreviewService.maxPreviewBytes - 1}',
    );
    expect(result.truncated, isTrue);
    expect(result.content, contains('hello world'));
  });
}
