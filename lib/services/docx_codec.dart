import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import 'office_file_utils.dart';

class DocxTooLargeException implements Exception {
  const DocxTooLargeException(this.message);
  final String message;

  @override
  String toString() => message;
}

enum DocxBlockType {
  paragraph,
  heading1,
  heading2,
  heading3,
  bulletList,
  numberedList,
  quote,
}

enum DocxAlign { left, center, right, justify }

class DocxRunStyle {
  const DocxRunStyle({
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.strikethrough = false,
    this.colorArgb,
  });

  static const DocxRunStyle normal = DocxRunStyle();

  final bool bold;
  final bool italic;
  final bool underline;
  final bool strikethrough;
  final int? colorArgb;

  DocxRunStyle copyWith({
    bool? bold,
    bool? italic,
    bool? underline,
    bool? strikethrough,
    int? colorArgb,
    bool clearColor = false,
  }) {
    return DocxRunStyle(
      bold: bold ?? this.bold,
      italic: italic ?? this.italic,
      underline: underline ?? this.underline,
      strikethrough: strikethrough ?? this.strikethrough,
      colorArgb: clearColor ? null : (colorArgb ?? this.colorArgb),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is DocxRunStyle &&
        other.bold == bold &&
        other.italic == italic &&
        other.underline == underline &&
        other.strikethrough == strikethrough &&
        other.colorArgb == colorArgb;
  }

  @override
  int get hashCode =>
      Object.hash(bold, italic, underline, strikethrough, colorArgb);
}

class DocxRun {
  const DocxRun({
    required this.text,
    this.style = DocxRunStyle.normal,
  });

  final String text;
  final DocxRunStyle style;

  DocxRun copyWith({String? text, DocxRunStyle? style}) => DocxRun(
        text: text ?? this.text,
        style: style ?? this.style,
      );

  /// Merges adjacent runs sharing the exact same [DocxRunStyle] and drops empty
  /// runs (returning an empty list when no text remains).
  static List<DocxRun> normalize(Iterable<DocxRun> input) {
    final result = <DocxRun>[];
    for (final run in input) {
      if (run.text.isEmpty) continue;
      if (result.isNotEmpty && result.last.style == run.style) {
        final prev = result.removeLast();
        result.add(DocxRun(text: '${prev.text}${run.text}', style: prev.style));
      } else {
        result.add(run);
      }
    }
    return result;
  }
}

class DocxParagraph {
  const DocxParagraph({
    this.type = DocxBlockType.paragraph,
    this.align = DocxAlign.left,
    this.runs = const [],
  });

  final DocxBlockType type;
  final DocxAlign align;
  final List<DocxRun> runs;

  String get plainText => runs.map((r) => r.text).join();

  DocxParagraph copyWith({
    DocxBlockType? type,
    DocxAlign? align,
    List<DocxRun>? runs,
  }) {
    return DocxParagraph(
      type: type ?? this.type,
      align: align ?? this.align,
      runs: runs ?? this.runs,
    );
  }
}

class DocxDocument {
  const DocxDocument({
    required this.paragraphs,
    this.title,
  });

  final List<DocxParagraph> paragraphs;
  final String? title;

  factory DocxDocument.empty({String? title}) => DocxDocument(
        paragraphs: const [DocxParagraph()],
        title: title,
      );

  factory DocxDocument.fromPlainText(String text, {String? title}) {
    final lines = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
    return DocxDocument(
      title: title,
      paragraphs: lines
          .map(
            (line) => DocxParagraph(
              runs: line.isEmpty ? const [] : [DocxRun(text: line)],
            ),
          )
          .toList(),
    );
  }

  int get wordCount {
    var count = 0;
    for (final p in paragraphs) {
      final text = p.plainText.trim();
      if (text.isEmpty) continue;
      count += text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    }
    return count;
  }

  int get charCount {
    var count = 0;
    for (final p in paragraphs) {
      count += p.plainText.length;
    }
    return count;
  }

  String toPlainText() => paragraphs.map((p) => p.plainText).join('\n');
}

/// Pure-Dart OOXML (`.docx`) reader and writer built on `archive` and `xml`.
/// Supports headings, paragraphs, bold/italic/underline/strikethrough, text
/// colors, bullet & numbered lists, quotes, alignment, tabs, and line breaks.
class DocxCodec {
  static const String docxMimeType =
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document';

  /// Hard file-size guard so oversized documents fail fast with a clear message.
  static const int maxFileBytes = 10 * 1024 * 1024; // 10 MB
  static const int maxEntryUncompressedBytes = 24 * 1024 * 1024; // 24 MB

  static bool isDocxFileName(String fileName) =>
      fileName.toLowerCase().endsWith('.docx');

  static bool isDocxMimeOrName({String? mimeType, required String fileName}) {
    final lowerName = fileName.toLowerCase();
    final lowerMime = (mimeType ?? '').toLowerCase();
    return lowerName.endsWith('.docx') ||
        lowerMime == docxMimeType ||
        lowerMime.contains('wordprocessingml.document');
  }

  static String ensureDocxExtension(String rawName) =>
      OfficeFileUtils.sanitizeFileName(
        rawName,
        defaultStem: 'Untitled document',
        extension: '.docx',
      );

  static String stripDocxExtension(String fileName) =>
      OfficeFileUtils.stripExtension(fileName, '.docx');

  static void checkSizeLimit(String fileName, int sizeBytes) {
    if (sizeBytes > maxFileBytes) {
      final sizeMb = (sizeBytes / (1024 * 1024)).toStringAsFixed(1);
      final limitMb = (maxFileBytes / (1024 * 1024)).toStringAsFixed(0);
      throw DocxTooLargeException(
        'This Word document ($sizeMb MB) is too large to edit in-app. '
        'The editor supports files up to $limitMb MB. '
        'Save it to your device to open it in Microsoft Word or LibreOffice.',
      );
    }
  }

  static Future<DocxDocument> parseFile(File file) async {
    final path = file.path;
    final length = await file.length();
    checkSizeLimit(path, length);
    return Isolate.run(() {
      final bytes = File(path).readAsBytesSync();
      checkSizeLimit(path, bytes.length);
      return parseBytes(bytes, fileName: path);
    });
  }

  static DocxDocument parseBytes(List<int> bytes, {String fileName = 'document.docx'}) {
    checkSizeLimit(fileName, bytes.length);
    if (bytes.isEmpty) {
      return DocxDocument.empty();
    }
    if (OfficeFileUtils.isLegacyOle2Binary(bytes)) {
      throw const FormatException(
        'Legacy binary .doc format is not supported in-app. Convert it to .docx or save it to your device.',
      );
    }
    if (!OfficeFileUtils.looksLikeZip(bytes)) {
      throw const FormatException(
        'This file is not a valid Word (.docx) archive. It may be corrupted or in a different format.',
      );
    }
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (e) {
      if (e is ArchiveException ||
          e is RangeError ||
          e is StateError ||
          e is FormatException) {
        throw const FormatException(
          'Could not decompress this Word (.docx) file. The archive may be corrupted or truncated.',
        );
      }
      rethrow;
    }
    OfficeFileUtils.checkArchiveSafety(archive, formatLabel: 'Word (.docx)');
    final entries = <String, ArchiveFile>{};
    for (final file in archive) {
      if (file.isFile) {
        entries[file.name.replaceAll('\\', '/')] = file;
      }
    }

    final docFile = entries['word/document.xml'];
    if (docFile == null) {
      throw const FormatException('Invalid .docx file: missing word/document.xml.');
    }

    // 1. Optional core title.
    String? title;
    final coreFile = entries['docProps/core.xml'];
    if (coreFile != null) {
      try {
        final coreDoc = XmlDocument.parse(_readEntryText(coreFile, 'docProps/core.xml'));
        for (final el in coreDoc.descendants.whereType<XmlElement>()) {
          if (el.localName == 'title') {
            final t = el.innerText.trim();
            if (t.isNotEmpty) title = t;
            break;
          }
        }
      } catch (_) {}
    }

    // 2. Optional numbering map: numId -> bullet vs numbered.
    final numIdToListType = _parseNumbering(entries['word/numbering.xml']);

    // 3. Optional style map: styleId -> DocxBlockType.
    final styleIdToBlock = _parseStyles(entries['word/styles.xml']);

    // 4. Parse word/document.xml body paragraphs.
    final XmlDocument docXml;
    try {
      docXml = XmlDocument.parse(_readEntryText(docFile, 'word/document.xml'));
    } on XmlException {
      throw const FormatException(
        'This Word (.docx) document contains malformed XML and could not be opened safely.',
      );
    }
    final body = _findFirstChild(docXml.rootElement, 'body');
    if (body == null) {
      return DocxDocument.empty(title: title);
    }

    final paragraphs = <DocxParagraph>[];
    for (final child in body.childElements) {
      if (child.localName == 'p') {
        paragraphs.add(_parseParagraph(child, numIdToListType, styleIdToBlock));
      } else if (child.localName == 'tbl') {
        // Gracefully flatten table rows into readable paragraphs so content isn't lost.
        for (final row in child.childElements.where((e) => e.localName == 'tr')) {
          final cellTexts = <String>[];
          for (final cell in row.childElements.where((e) => e.localName == 'tc')) {
            final cellParts = <String>[];
            for (final cp in cell.childElements.where((e) => e.localName == 'p')) {
              final parsed = _parseParagraph(cp, numIdToListType, styleIdToBlock);
              cellParts.add(parsed.plainText);
            }
            cellTexts.add(cellParts.join(' '));
          }
          final joined = cellTexts.join('\t');
          paragraphs.add(
            DocxParagraph(runs: joined.isEmpty ? const [] : [DocxRun(text: joined)]),
          );
        }
      }
    }

    if (paragraphs.isEmpty) {
      paragraphs.add(const DocxParagraph());
    }

    return DocxDocument(paragraphs: paragraphs, title: title);
  }

  static Future<Uint8List> encodeAsync(DocxDocument doc) async {
    return Isolate.run(() => encode(doc));
  }

  static Uint8List encode(DocxDocument doc) {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final archive = Archive();

    void addUtf8(String path, String content) {
      final bytes = utf8.encode(content);
      archive.addFile(ArchiveFile(path, bytes.length, bytes));
    }

    addUtf8('[Content_Types].xml', _buildContentTypesXml());
    addUtf8('_rels/.rels', _buildRootRelsXml());
    addUtf8('word/_rels/document.xml.rels', _buildDocumentRelsXml());
    addUtf8('word/styles.xml', _buildStylesXml());
    addUtf8('word/numbering.xml', _buildNumberingXml());
    addUtf8('word/document.xml', _buildDocumentXml(doc));
    addUtf8('docProps/core.xml', _buildCoreXml(doc.title ?? 'Document', nowIso));
    addUtf8('docProps/app.xml', _buildAppXml(doc.paragraphs.length));

    final encoded = ZipEncoder().encode(archive);
    return Uint8List.fromList(encoded);
  }

  static String _readEntryText(ArchiveFile entry, String label) {
    if (entry.size > maxEntryUncompressedBytes) {
      final mb = (entry.size / (1024 * 1024)).toStringAsFixed(1);
      throw DocxTooLargeException(
        'This document contains data too large to open ($label is $mb MB uncompressed).',
      );
    }
    final bytes = entry.readBytes();
    if (bytes == null) return '';
    if (bytes.length > maxEntryUncompressedBytes) {
      final mb = (bytes.length / (1024 * 1024)).toStringAsFixed(1);
      throw DocxTooLargeException(
        'This document contains data too large to open ($label is $mb MB uncompressed).',
      );
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  static XmlElement? _findFirstChild(XmlElement parent, String localName) {
    for (final child in parent.childElements) {
      if (child.localName == localName) return child;
    }
    return null;
  }

  static String? _attr(XmlElement el, String localName) {
    for (final a in el.attributes) {
      if (a.localName == localName) return a.value;
    }
    return null;
  }

  static bool _isTruthyFlag(XmlElement flagEl) {
    final val = _attr(flagEl, 'val')?.toLowerCase();
    if (val == null) return true;
    return val != '0' && val != 'false' && val != 'off' && val != 'none';
  }

  static Map<String, DocxBlockType> _parseNumbering(ArchiveFile? file) {
    final numToType = <String, DocxBlockType>{};
    if (file == null) return numToType;
    try {
      final xml = XmlDocument.parse(_readEntryText(file, 'word/numbering.xml'));
      final abstractTypes = <String, DocxBlockType>{};
      for (final abs in xml.rootElement.childElements
          .where((e) => e.localName == 'abstractNum')) {
        final absId = _attr(abs, 'abstractNumId');
        if (absId == null) continue;
        final lvl0 = abs.childElements
            .where((e) => e.localName == 'lvl' && (_attr(e, 'ilvl') ?? '0') == '0')
            .firstOrNull;
        final numFmt = lvl0 == null ? null : _findFirstChild(lvl0, 'numFmt');
        final fmtVal = numFmt == null ? null : _attr(numFmt, 'val')?.toLowerCase();
        abstractTypes[absId] = fmtVal == 'bullet'
            ? DocxBlockType.bulletList
            : DocxBlockType.numberedList;
      }

      for (final numEl in xml.rootElement.childElements
          .where((e) => e.localName == 'num')) {
        final numId = _attr(numEl, 'numId');
        final absRef = _findFirstChild(numEl, 'abstractNumId');
        final absId = absRef == null ? null : _attr(absRef, 'val');
        if (numId != null && absId != null) {
          numToType[numId] = abstractTypes[absId] ?? DocxBlockType.bulletList;
        }
      }
    } catch (_) {}
    return numToType;
  }

  static Map<String, DocxBlockType> _parseStyles(ArchiveFile? file) {
    final map = <String, DocxBlockType>{};
    if (file == null) return map;
    try {
      final xml = XmlDocument.parse(_readEntryText(file, 'word/styles.xml'));
      for (final style in xml.rootElement.childElements
          .where((e) => e.localName == 'style')) {
        final id = _attr(style, 'styleId');
        if (id == null) continue;
        final nameEl = _findFirstChild(style, 'name');
        final nameVal = _attr(nameEl ?? style, 'val')?.toLowerCase() ?? id.toLowerCase();
        final resolved = _blockTypeFromStyleName(nameVal) ?? _blockTypeFromStyleName(id);
        if (resolved != null) map[id] = resolved;
      }
    } catch (_) {}
    return map;
  }

  static DocxBlockType? _blockTypeFromStyleName(String raw) {
    final norm = raw.toLowerCase().replaceAll(RegExp(r'[\s_-]+'), '');
    if (norm == 'heading1' || norm == 'title') return DocxBlockType.heading1;
    if (norm == 'heading2' || norm == 'subtitle') return DocxBlockType.heading2;
    if (norm == 'heading3' || norm == 'heading4') return DocxBlockType.heading3;
    if (norm == 'quote' || norm == 'intensequote' || norm == 'blockquote') {
      return DocxBlockType.quote;
    }
    return null;
  }

  static DocxParagraph _parseParagraph(
    XmlElement pEl,
    Map<String, DocxBlockType> numIdToListType,
    Map<String, DocxBlockType> styleIdToBlock,
  ) {
    var type = DocxBlockType.paragraph;
    var align = DocxAlign.left;

    final pPr = _findFirstChild(pEl, 'pPr');
    if (pPr != null) {
      final pStyle = _findFirstChild(pPr, 'pStyle');
      final styleId = pStyle == null ? null : _attr(pStyle, 'val');
      if (styleId != null) {
        type = styleIdToBlock[styleId] ??
            _blockTypeFromStyleName(styleId) ??
            DocxBlockType.paragraph;
      }

      final numPr = _findFirstChild(pPr, 'numPr');
      if (numPr != null) {
        final numIdEl = _findFirstChild(numPr, 'numId');
        final numId = numIdEl == null ? null : _attr(numIdEl, 'val');
        if (numId != null && numId != '0') {
          type = numIdToListType[numId] ?? DocxBlockType.bulletList;
        }
      }

      final jc = _findFirstChild(pPr, 'jc');
      final jcVal = jc == null ? null : _attr(jc, 'val')?.toLowerCase();
      align = switch (jcVal) {
        'center' => DocxAlign.center,
        'right' || 'end' => DocxAlign.right,
        'both' || 'distribute' => DocxAlign.justify,
        _ => DocxAlign.left,
      };
    }

    final runs = <DocxRun>[];
    void collectRunsFrom(XmlElement container, int depth) {
      if (depth > 32) return;
      for (final child in container.childElements) {
        if (child.localName == 'r') {
          final run = _parseRun(child);
          if (run != null) runs.add(run);
        } else if (child.localName == 'hyperlink' ||
            child.localName == 'smartTag' ||
            child.localName == 'ins') {
          collectRunsFrom(child, depth + 1);
        }
      }
    }

    collectRunsFrom(pEl, 0);

    return DocxParagraph(
      type: type,
      align: align,
      runs: DocxRun.normalize(runs),
    );
  }

  static DocxRun? _parseRun(XmlElement rEl) {
    var bold = false;
    var italic = false;
    var underline = false;
    var strikethrough = false;
    int? colorArgb;

    final rPr = _findFirstChild(rEl, 'rPr');
    if (rPr != null) {
      final bEl = _findFirstChild(rPr, 'b');
      if (bEl != null) bold = _isTruthyFlag(bEl);

      final iEl = _findFirstChild(rPr, 'i');
      if (iEl != null) italic = _isTruthyFlag(iEl);

      final uEl = _findFirstChild(rPr, 'u');
      if (uEl != null) underline = _isTruthyFlag(uEl);

      final sEl = _findFirstChild(rPr, 'strike') ?? _findFirstChild(rPr, 'dstrike');
      if (sEl != null) strikethrough = _isTruthyFlag(sEl);

      final colorEl = _findFirstChild(rPr, 'color');
      final hex = colorEl == null ? null : _attr(colorEl, 'val')?.trim();
      if (hex != null &&
          hex.toLowerCase() != 'auto' &&
          RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(hex)) {
        final parsed = int.tryParse('FF$hex', radix: 16);
        if (parsed != null) {
          // Treat default near-black as null so dark paper mode stays readable.
          if (hex.toUpperCase() != '000000' && hex.toUpperCase() != '18202C') {
            colorArgb = parsed;
          }
        }
      }
    }

    final buffer = StringBuffer();
    for (final child in rEl.childElements) {
      switch (child.localName) {
        case 't':
          buffer.write(child.innerText);
        case 'tab':
          buffer.write('\t');
        case 'br':
        case 'cr':
          buffer.write('\n');
      }
    }

    final text = buffer.toString();
    if (text.isEmpty) return null;

    return DocxRun(
      text: text,
      style: DocxRunStyle(
        bold: bold,
        italic: italic,
        underline: underline,
        strikethrough: strikethrough,
        colorArgb: colorArgb,
      ),
    );
  }

  static String _buildContentTypesXml() {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'Types',
      attributes: {
        'xmlns': 'http://schemas.openxmlformats.org/package/2006/content-types',
      },
      nest: () {
        b.element('Default', attributes: {
          'Extension': 'rels',
          'ContentType': 'application/vnd.openxmlformats-package.relationships+xml',
        });
        b.element('Default', attributes: {
          'Extension': 'xml',
          'ContentType': 'application/xml',
        });
        b.element('Override', attributes: {
          'PartName': '/word/document.xml',
          'ContentType':
              'application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml',
        });
        b.element('Override', attributes: {
          'PartName': '/word/styles.xml',
          'ContentType':
              'application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml',
        });
        b.element('Override', attributes: {
          'PartName': '/word/numbering.xml',
          'ContentType':
              'application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml',
        });
        b.element('Override', attributes: {
          'PartName': '/docProps/core.xml',
          'ContentType': 'application/vnd.openxmlformats-package.core-properties+xml',
        });
        b.element('Override', attributes: {
          'PartName': '/docProps/app.xml',
          'ContentType':
              'application/vnd.openxmlformats-officedocument.extended-properties+xml',
        });
      },
    );
    return b.buildDocument().toXmlString();
  }

  static String _buildRootRelsXml() {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'Relationships',
      attributes: {
        'xmlns': 'http://schemas.openxmlformats.org/package/2006/relationships',
      },
      nest: () {
        b.element('Relationship', attributes: {
          'Id': 'rId1',
          'Type':
              'http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument',
          'Target': 'word/document.xml',
        });
        b.element('Relationship', attributes: {
          'Id': 'rId2',
          'Type':
              'http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties',
          'Target': 'docProps/core.xml',
        });
        b.element('Relationship', attributes: {
          'Id': 'rId3',
          'Type':
              'http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties',
          'Target': 'docProps/app.xml',
        });
      },
    );
    return b.buildDocument().toXmlString();
  }

  static String _buildDocumentRelsXml() {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'Relationships',
      attributes: {
        'xmlns': 'http://schemas.openxmlformats.org/package/2006/relationships',
      },
      nest: () {
        b.element('Relationship', attributes: {
          'Id': 'rId1',
          'Type':
              'http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles',
          'Target': 'styles.xml',
        });
        b.element('Relationship', attributes: {
          'Id': 'rId2',
          'Type':
              'http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering',
          'Target': 'numbering.xml',
        });
      },
    );
    return b.buildDocument().toXmlString();
  }

  static String _buildStylesXml() {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'w:styles',
      attributes: {
        'xmlns:w': 'http://schemas.openxmlformats.org/wordprocessingml/2006/main',
      },
      nest: () {
        b.element('w:docDefaults', nest: () {
          b.element('w:rPrDefault', nest: () {
            b.element('w:rPr', nest: () {
              b.element('w:rFonts', attributes: {
                'w:ascii': 'Calibri',
                'w:hAnsi': 'Calibri',
                'w:cs': 'Calibri',
              });
              b.element('w:sz', attributes: {'w:val': '22'});
              b.element('w:szCs', attributes: {'w:val': '22'});
            });
          });
          b.element('w:pPrDefault', nest: () {
            b.element('w:pPr', nest: () {
              b.element('w:spacing', attributes: {'w:after': '120', 'w:line': '276', 'w:lineRule': 'auto'});
            });
          });
        });

        void addParagraphStyle({
          required String id,
          required String name,
          bool isDefault = false,
          String? basedOn,
          String? sz,
          bool bold = false,
          bool italic = false,
          String? color,
          String? spaceBefore,
          String? spaceAfter,
          String? indentLeft,
          bool leftBorder = false,
        }) {
          final attrs = <String, String>{
            'w:type': 'paragraph',
            'w:styleId': id,
          };
          if (isDefault) attrs['w:default'] = '1';
          b.element('w:style', attributes: attrs, nest: () {
            b.element('w:name', attributes: {'w:val': name});
            if (basedOn != null) {
              b.element('w:basedOn', attributes: {'w:val': basedOn});
            }
            if (spaceBefore != null || spaceAfter != null || indentLeft != null || leftBorder) {
              b.element('w:pPr', nest: () {
                if (spaceBefore != null || spaceAfter != null) {
                  final sp = <String, String>{};
                  if (spaceBefore != null) sp['w:before'] = spaceBefore;
                  if (spaceAfter != null) sp['w:after'] = spaceAfter;
                  b.element('w:spacing', attributes: sp);
                }
                if (indentLeft != null) {
                  b.element('w:ind', attributes: {'w:left': indentLeft});
                }
                if (leftBorder) {
                  b.element('w:pBdr', nest: () {
                    b.element('w:left', attributes: {
                      'w:val': 'single',
                      'w:sz': '18',
                      'w:space': '12',
                      'w:color': '2B7CD3',
                    });
                  });
                }
              });
            }
            if (sz != null || bold || italic || color != null) {
              b.element('w:rPr', nest: () {
                if (bold) b.element('w:b');
                if (italic) b.element('w:i');
                if (color != null) b.element('w:color', attributes: {'w:val': color});
                if (sz != null) {
                  b.element('w:sz', attributes: {'w:val': sz});
                  b.element('w:szCs', attributes: {'w:val': sz});
                }
              });
            }
          });
        }

        addParagraphStyle(id: 'Normal', name: 'Normal', isDefault: true, sz: '22');
        addParagraphStyle(
          id: 'Heading1',
          name: 'heading 1',
          basedOn: 'Normal',
          sz: '40',
          bold: true,
          color: '18202C',
          spaceBefore: '280',
          spaceAfter: '120',
        );
        addParagraphStyle(
          id: 'Heading2',
          name: 'heading 2',
          basedOn: 'Normal',
          sz: '32',
          bold: true,
          color: '1E293B',
          spaceBefore: '240',
          spaceAfter: '100',
        );
        addParagraphStyle(
          id: 'Heading3',
          name: 'heading 3',
          basedOn: 'Normal',
          sz: '26',
          bold: true,
          color: '334155',
          spaceBefore: '200',
          spaceAfter: '80',
        );
        addParagraphStyle(
          id: 'Quote',
          name: 'Quote',
          basedOn: 'Normal',
          italic: true,
          color: '475569',
          spaceBefore: '120',
          spaceAfter: '120',
          indentLeft: '360',
          leftBorder: true,
        );
        addParagraphStyle(
          id: 'ListParagraph',
          name: 'List Paragraph',
          basedOn: 'Normal',
          spaceAfter: '60',
          indentLeft: '720',
        );
      },
    );
    return b.buildDocument().toXmlString();
  }

  static String _buildNumberingXml() {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'w:numbering',
      attributes: {
        'xmlns:w': 'http://schemas.openxmlformats.org/wordprocessingml/2006/main',
      },
      nest: () {
        // Abstract 0: bullet list
        b.element('w:abstractNum', attributes: {'w:abstractNumId': '0'}, nest: () {
          b.element('w:lvl', attributes: {'w:ilvl': '0'}, nest: () {
            b.element('w:start', attributes: {'w:val': '1'});
            b.element('w:numFmt', attributes: {'w:val': 'bullet'});
            b.element('w:lvlText', attributes: {'w:val': '\u2022'});
            b.element('w:lvlJc', attributes: {'w:val': 'left'});
            b.element('w:pPr', nest: () {
              b.element('w:ind', attributes: {'w:left': '720', 'w:hanging': '360'});
            });
          });
        });

        // Abstract 1: decimal numbered list
        b.element('w:abstractNum', attributes: {'w:abstractNumId': '1'}, nest: () {
          b.element('w:lvl', attributes: {'w:ilvl': '0'}, nest: () {
            b.element('w:start', attributes: {'w:val': '1'});
            b.element('w:numFmt', attributes: {'w:val': 'decimal'});
            b.element('w:lvlText', attributes: {'w:val': '%1.'});
            b.element('w:lvlJc', attributes: {'w:val': 'left'});
            b.element('w:pPr', nest: () {
              b.element('w:ind', attributes: {'w:left': '720', 'w:hanging': '360'});
            });
          });
        });

        b.element('w:num', attributes: {'w:numId': '1'}, nest: () {
          b.element('w:abstractNumId', attributes: {'w:val': '0'});
        });
        b.element('w:num', attributes: {'w:numId': '2'}, nest: () {
          b.element('w:abstractNumId', attributes: {'w:val': '1'});
        });
      },
    );
    return b.buildDocument().toXmlString();
  }

  static String _buildDocumentXml(DocxDocument doc) {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'w:document',
      attributes: {
        'xmlns:w': 'http://schemas.openxmlformats.org/wordprocessingml/2006/main',
        'xmlns:r': 'http://schemas.openxmlformats.org/officeDocument/2006/relationships',
      },
      nest: () {
        b.element('w:body', nest: () {
          final paragraphs = doc.paragraphs.isEmpty
              ? const [DocxParagraph()]
              : doc.paragraphs;
          for (final para in paragraphs) {
            _writeParagraph(b, para);
          }

          // Standard US Letter page size with 1-inch margins.
          b.element('w:sectPr', nest: () {
            b.element('w:pgSz', attributes: {'w:w': '12240', 'w:h': '15840'});
            b.element('w:pgMar', attributes: {
              'w:top': '1440',
              'w:right': '1440',
              'w:bottom': '1440',
              'w:left': '1440',
              'w:header': '720',
              'w:footer': '720',
              'w:gutter': '0',
            });
          });
        });
      },
    );
    return b.buildDocument().toXmlString();
  }

  static void _writeParagraph(XmlBuilder b, DocxParagraph para) {
    b.element('w:p', nest: () {
      final needsPPr = para.type != DocxBlockType.paragraph || para.align != DocxAlign.left;
      if (needsPPr) {
        b.element('w:pPr', nest: () {
          switch (para.type) {
            case DocxBlockType.heading1:
              b.element('w:pStyle', attributes: {'w:val': 'Heading1'});
            case DocxBlockType.heading2:
              b.element('w:pStyle', attributes: {'w:val': 'Heading2'});
            case DocxBlockType.heading3:
              b.element('w:pStyle', attributes: {'w:val': 'Heading3'});
            case DocxBlockType.quote:
              b.element('w:pStyle', attributes: {'w:val': 'Quote'});
            case DocxBlockType.bulletList:
              b.element('w:pStyle', attributes: {'w:val': 'ListParagraph'});
              b.element('w:numPr', nest: () {
                b.element('w:ilvl', attributes: {'w:val': '0'});
                b.element('w:numId', attributes: {'w:val': '1'});
              });
            case DocxBlockType.numberedList:
              b.element('w:pStyle', attributes: {'w:val': 'ListParagraph'});
              b.element('w:numPr', nest: () {
                b.element('w:ilvl', attributes: {'w:val': '0'});
                b.element('w:numId', attributes: {'w:val': '2'});
              });
            case DocxBlockType.paragraph:
              break;
          }

          if (para.align != DocxAlign.left) {
            final jcVal = switch (para.align) {
              DocxAlign.center => 'center',
              DocxAlign.right => 'right',
              DocxAlign.justify => 'both',
              DocxAlign.left => 'left',
            };
            b.element('w:jc', attributes: {'w:val': jcVal});
          }
        });
      }

      final normalizedRuns = DocxRun.normalize(para.runs);
      for (final run in normalizedRuns) {
        _writeRun(b, run);
      }
    });
  }

  static void _writeRun(XmlBuilder b, DocxRun run) {
    final s = run.style;
    final hasProps = s.bold || s.italic || s.underline || s.strikethrough || s.colorArgb != null;

    b.element('w:r', nest: () {
      if (hasProps) {
        b.element('w:rPr', nest: () {
          if (s.bold) b.element('w:b');
          if (s.italic) b.element('w:i');
          if (s.underline) b.element('w:u', attributes: {'w:val': 'single'});
          if (s.strikethrough) b.element('w:strike');
          if (s.colorArgb != null) {
            final rgb = (s.colorArgb! & 0xFFFFFF)
                .toRadixString(16)
                .padLeft(6, '0')
                .toUpperCase();
            b.element('w:color', attributes: {'w:val': rgb});
          }
        });
      }

      // Split text on \n and \t so Word preserves line breaks & tabs natively.
      final text = run.text;
      final buf = StringBuffer();
      void flushText() {
        if (buf.isEmpty) return;
        b.element(
          'w:t',
          attributes: {'xml:space': 'preserve'},
          nest: buf.toString(),
        );
        buf.clear();
      }

      for (var i = 0; i < text.length; i++) {
        final ch = text[i];
        if (ch == '\n') {
          flushText();
          b.element('w:br');
        } else if (ch == '\t') {
          flushText();
          b.element('w:tab');
        } else {
          buf.write(ch);
        }
      }
      flushText();
    });
  }

  static String _buildCoreXml(String title, String isoTime) {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'cp:coreProperties',
      attributes: {
        'xmlns:cp':
            'http://schemas.openxmlformats.org/package/2006/metadata/core-properties',
        'xmlns:dc': 'http://purl.org/dc/elements/1.1/',
        'xmlns:dcterms': 'http://purl.org/dc/terms/',
        'xmlns:xsi': 'http://www.w3.org/2001/XMLSchema-instance',
      },
      nest: () {
        b.element('dc:title', nest: title);
        b.element('dc:creator', nest: 'FerroGram');
        b.element('cp:lastModifiedBy', nest: 'FerroGram');
        b.element('dcterms:created', attributes: {'xsi:type': 'dcterms:W3CDTF'}, nest: isoTime);
        b.element('dcterms:modified', attributes: {'xsi:type': 'dcterms:W3CDTF'}, nest: isoTime);
      },
    );
    return b.buildDocument().toXmlString();
  }

  static String _buildAppXml(int paragraphCount) {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'Properties',
      attributes: {
        'xmlns':
            'http://schemas.openxmlformats.org/officeDocument/2006/extended-properties',
      },
      nest: () {
        b.element('Application', nest: 'FerroGram');
        b.element('Paragraphs', nest: '$paragraphCount');
      },
    );
    return b.buildDocument().toXmlString();
  }
}
