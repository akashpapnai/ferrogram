import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:ferrogram/screens/pptx_editor_screen.dart';
import 'package:ferrogram/screens/xlsx_editor_screen.dart';
import 'package:ferrogram/services/docx_codec.dart';
import 'package:ferrogram/services/office_file_utils.dart';
import 'package:ferrogram/services/pptx_codec.dart';
import 'package:ferrogram/services/xlsx_codec.dart';
import 'package:ferrogram/state/drive_controller.dart';
import 'package:ferrogram/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

void main() {
  final fakeOle2 = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, 0, 0];

  group('OfficeFileUtils', () {
    test('sanitizes illegal characters, trailing dots, and length limits', () {
      expect(
        OfficeFileUtils.sanitizeFileName(
          'Q4/Report:2026*?.',
          defaultStem: 'Doc',
          extension: '.docx',
        ),
        'Q4 Report 2026.docx',
      );
      expect(
        OfficeFileUtils.sanitizeFileName(
          '   /\\:*?   ',
          defaultStem: 'Fallback',
          extension: '.xlsx',
        ),
        'Fallback.xlsx',
      );
      final veryLong = OfficeFileUtils.sanitizeFileName(
        'a' * 200,
        defaultStem: 'Doc',
        extension: '.pptx',
      );
      expect(veryLong.length, lessThanOrEqualTo(OfficeFileUtils.maxFileNameLength));
      expect(veryLong.endsWith('.pptx'), isTrue);
    });

    test('detects legacy OLE2 binary and ZIP signatures', () {
      expect(OfficeFileUtils.isLegacyOle2Binary(fakeOle2), isTrue);
      expect(OfficeFileUtils.isLegacyOle2Binary([0x50, 0x4B, 0x03, 0x04]), isFalse);
      expect(OfficeFileUtils.looksLikeZip([0x50, 0x4B, 0x03, 0x04]), isTrue);
      expect(OfficeFileUtils.looksLikeZip(utf8.encode('<html>oops</html>')), isFalse);
    });

    test('converts raw archive/xml exceptions into friendly messages', () {
      expect(
        OfficeFileUtils.friendlyError(
          ArchiveException('bad zip'),
          formatLabel: 'Excel (.xlsx)',
        ),
        contains('corrupted'),
      );
      expect(
        OfficeFileUtils.friendlyError(
          const FormatException('Custom message'),
          formatLabel: 'Word (.docx)',
        ),
        'Custom message',
      );
    });
  });

  group('DocxCodec error resilience', () {
    test('handles empty, legacy .doc, non-zip, and malformed XML safely', () {
      expect(DocxCodec.parseBytes([]).paragraphs, isNotEmpty);
      expect(
        () => DocxCodec.parseBytes(fakeOle2, fileName: 'old.docx'),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => DocxCodec.parseBytes(utf8.encode('not a zip')),
        throwsA(isA<FormatException>()),
      );

      final badArchive = Archive();
      final badXml = utf8.encode('<w:document><unclosed>');
      badArchive.addFile(ArchiveFile('word/document.xml', badXml.length, badXml));
      expect(
        () => DocxCodec.parseBytes(ZipEncoder().encode(badArchive)),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('XlsxCodec', () {
    test('round-trips multi-sheet XLSX with numbers, booleans, formulas, and leading-zero IDs',
        () {
      final wb = ExcelWorkbook(
        title: 'Budget 2026',
        sheets: [
          ExcelSheetData(
            name: 'Q1/Sales:Test*?',
            rows: [
              ['Item', 'Price', 'Active', 'Code', 'Total'],
              ['Widget', '12.5', 'TRUE', '00123', '=SUM(B2:B3)'],
              ['Gadget', '0.5', 'FALSE', '0', '=B2+B3'],
            ],
          ),
          ExcelSheetData(
            name: 'Q1 Sales Test',
            rows: [
              ['Note'],
              ['Second sheet <xml> & "quotes"'],
            ],
          ),
        ],
      );

      final encoded = XlsxCodec.encodeXlsx(wb);
      final parsed = XlsxCodec.parseBytes(encoded, fileName: 'budget.xlsx');

      expect(parsed.title, 'Budget 2026');
      expect(parsed.sheets.length, 2);
      // Duplicate sanitized names get disambiguated automatically.
      expect(parsed.sheets[0].name, isNot(equals(parsed.sheets[1].name)));

      final s1 = parsed.sheets[0];
      expect(s1.cellAt(0, 0), 'Item');
      expect(s1.cellAt(1, 1), '12.5');
      expect(s1.cellAt(1, 2), 'TRUE');
      expect(s1.cellAt(1, 3), '00123');
      expect(s1.cellAt(2, 1), '0.5');
      expect(s1.cellAt(2, 3), '0');
      expect(s1.cellAt(1, 4), '=SUM(B2:B3)');
      expect(s1.displayValue(1, 4), '13');
      expect(s1.displayValue(2, 4), '13');

      final s2 = parsed.sheets[1];
      expect(s2.cellAt(1, 0), 'Second sheet <xml> & "quotes"');
    });

    test('evaluates formulas safely including division by zero and cycles', () {
      final sheet = ExcelSheetData(
        name: 'Calc',
        rows: [
          ['10', '20', '30'],
          ['=AVERAGE(A1:C1)', '=MIN(A1:C1)', '=MAX(A1:C1)'],
          ['=COUNT(A1:C1)', '=A1/0', '=C3'],
        ],
      );
      expect(sheet.displayValue(1, 0), '20');
      expect(sheet.displayValue(1, 1), '10');
      expect(sheet.displayValue(1, 2), '30');
      expect(sheet.displayValue(2, 0), '3');
      // Division by zero and self-reference should fail softly, never crash.
      expect(sheet.displayValue(2, 1), '=A1/0');
      expect(sheet.displayValue(2, 2), '=C3');
    });

    test('round-trips CSV with quotes, commas, and newlines', () {
      final sheet = ExcelSheetData(
        name: 'Sheet1',
        rows: [
          ['Name', 'Comment'],
          ['Doe, Jane', 'Said "hi"\nSecond line'],
        ],
      );
      final csv = XlsxCodec.encodeDelimited(sheet, delimiter: ',');
      final parsed = XlsxCodec.parseBytes(
        utf8.encode(csv),
        fileName: 'data.csv',
      );
      expect(parsed.sheets.first.cellAt(1, 0), 'Doe, Jane');
      expect(parsed.sheets.first.cellAt(1, 1), 'Said "hi"\nSecond line');
    });

    test('handles empty, legacy .xls, non-zip, malformed XML, and size limits', () {
      expect(XlsxCodec.parseBytes([]).sheets, isNotEmpty);
      expect(
        () => XlsxCodec.parseBytes(fakeOle2, fileName: 'legacy.xlsx'),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => XlsxCodec.parseBytes(utf8.encode('corrupt')),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => XlsxCodec.checkSizeLimit(
          'huge.xlsx',
          XlsxCodec.maxXlsxFileBytes + 1,
        ),
        throwsA(isA<ExcelTooLargeException>()),
      );

      final badArchive = Archive();
      final badXml = utf8.encode('<workbook><broken');
      badArchive.addFile(ArchiveFile('xl/workbook.xml', badXml.length, badXml));
      expect(
        () => XlsxCodec.parseBytes(ZipEncoder().encode(badArchive)),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('PptxCodec', () {
    test('round-trips multi-slide PPTX with layouts, colors, alignment, and notes',
        () {
      final pres = PptxPresentation(
        title: 'Launch Deck',
        slides: [
          PptxSlide(
            title: 'FerroGram Launch',
            body: 'Cloud Drive on Telegram',
            layout: PptxSlideLayout.title,
            titleAlign: PptxAlign.center,
            backgroundArgb: 0xFF0F2942,
            titleColorArgb: 0xFFFFFFFF,
            bodyColorArgb: 0xFFBFDBFE,
            notes: 'Welcome everyone!',
          ),
          PptxSlide(
            title: 'Agenda',
            body: 'Overview\nLive Demo',
            layout: PptxSlideLayout.titleAndContent,
            titleAlign: PptxAlign.left,
            backgroundArgb: 0xFFFFFFFF,
          ),
          PptxSlide(
            title: 'Comparison',
            body: 'Left Column',
            secondaryBody: 'Right Column',
            layout: PptxSlideLayout.twoColumn,
          ),
          PptxSlide(layout: PptxSlideLayout.blank),
        ],
      );

      final encoded = PptxCodec.encode(pres);
      final parsed = PptxCodec.parseBytes(encoded, fileName: 'launch.pptx');

      expect(parsed.title, 'Launch Deck');
      expect(parsed.slides.length, 4);

      expect(parsed.slides[0].title, 'FerroGram Launch');
      expect(parsed.slides[0].body, 'Cloud Drive on Telegram');
      expect(parsed.slides[0].layout, PptxSlideLayout.title);
      expect(parsed.slides[0].titleAlign, PptxAlign.center);
      expect(parsed.slides[0].backgroundArgb, 0xFF0F2942);
      expect(parsed.slides[0].notes, 'Welcome everyone!');

      expect(parsed.slides[1].title, 'Agenda');
      expect(parsed.slides[1].body, 'Overview\nLive Demo');

      expect(parsed.slides[2].layout, PptxSlideLayout.twoColumn);
      expect(parsed.slides[2].body, 'Left Column');
      expect(parsed.slides[2].secondaryBody, 'Right Column');

      expect(parsed.slides[3].layout, PptxSlideLayout.blank);
    });

    test('handles empty, legacy .ppt, non-zip, malformed XML, and size limits', () {
      expect(PptxCodec.parseBytes([]).slides, isNotEmpty);
      expect(
        () => PptxCodec.parseBytes(fakeOle2, fileName: 'legacy.pptx'),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => PptxCodec.parseBytes(utf8.encode('not a pptx')),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => PptxCodec.checkSizeLimit(
          'huge.pptx',
          PptxCodec.maxFileBytes + 1,
        ),
        throwsA(isA<PptxTooLargeException>()),
      );

      final badArchive = Archive();
      final badXml = utf8.encode('<p:sld><broken');
      badArchive.addFile(ArchiveFile('ppt/slides/slide1.xml', badXml.length, badXml));
      expect(
        () => PptxCodec.parseBytes(ZipEncoder().encode(badArchive)),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('Editor widget smoke tests', () {
    testWidgets('XlsxEditorScreen renders and edits cells cleanly', (tester) async {
      final controller = DriveController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: controller,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const XlsxEditorScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('A1'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, 'Hello Excel');
      await tester.pumpAndSettle();

      expect(find.text('Hello Excel'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('XlsxEditorScreen lets user type directly after selecting a cell',
        (tester) async {
      final controller = DriveController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: controller,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const XlsxEditorScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Type directly while A1 is selected without clicking the formula bar.
      await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
      await tester.pumpAndSettle();

      // An inline cell TextField is now active containing 'h' (or 'H').
      expect(find.byKey(const ValueKey('inline_0_0')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('XlsxCodec ignores empty formatted rows beyond maxEditRows', () {
      final archive = Archive();
      void addXml(String path, String xml) {
        final b = utf8.encode(xml);
        archive.addFile(ArchiveFile(path, b.length, b));
      }

      addXml(
        'xl/workbook.xml',
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
            'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
            '<sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>',
      );
      addXml(
        'xl/_rels/workbook.xml.rels',
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            '<Relationship Id="rId1" Target="worksheets/sheet1.xml"/></Relationships>',
      );
      addXml(
        'xl/worksheets/sheet1.xml',
        '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
            '<sheetData>'
            '<row r="1"><c r="A1" t="inlineStr"><is><t>Hello</t></is></c></row>'
            '<row r="2500"><c r="A2500" s="1"/></row>'
            '</sheetData></worksheet>',
      );

      final parsed = XlsxCodec.parseBytes(ZipEncoder().encode(archive));
      expect(parsed.anyTruncated, isFalse);
      expect(parsed.sheets.first.cellAt(0, 0), 'Hello');
    });

    testWidgets('PptxEditorScreen renders, adds slide, and enters slideshow cleanly',
        (tester) async {
      final controller = DriveController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: controller,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const PptxEditorScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Slide'), findsOneWidget);
      await tester.tap(find.text('Slide'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Slide 2 / 2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
