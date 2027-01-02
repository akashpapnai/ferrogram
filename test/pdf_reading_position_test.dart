import 'dart:io';

import 'package:ferrogram/services/pdf_reading_position_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('PdfReadingPositionService saves, resumes, and clears at boundaries',
      () async {
    final dir = await Directory.systemTemp.createTemp('fg_pdf_pos_test_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final file = File('${dir.path}/pdf_positions.json');
    final svc = PdfReadingPositionService(storageFileOverride: file);

    // Page 1 is ignored (default start).
    await svc.savePage(itemId: 'book-1', page: 1, pageCount: 20);
    expect(await svc.getPage('book-1', pageCount: 20), isNull);

    // Mid-document page persists across instances.
    await svc.savePage(itemId: 'book-1', page: 9, pageCount: 20);
    final svc2 = PdfReadingPositionService(storageFileOverride: file);
    expect(await svc2.getPage('book-1', pageCount: 20), 9);

    // Reaching final page clears resume state.
    await svc2.savePage(itemId: 'book-1', page: 20, pageCount: 20);
    expect(await svc2.getPage('book-1', pageCount: 20), isNull);

    // Clearing explicitly works.
    await svc2.savePage(itemId: 'book-2', page: 4, pageCount: 10);
    await svc2.clearPage('book-2');
    expect(await svc2.getPage('book-2', pageCount: 10), isNull);
  });
}
