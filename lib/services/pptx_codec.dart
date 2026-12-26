import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import 'office_file_utils.dart';

class PptxTooLargeException implements Exception {
  const PptxTooLargeException(this.message);
  final String message;

  @override
  String toString() => message;
}

enum PptxSlideLayout { title, titleAndContent, twoColumn, blank }

enum PptxAlign { left, center, right }

class PptxSlide {
  PptxSlide({
    this.title = '',
    this.body = '',
    this.secondaryBody = '',
    this.notes = '',
    this.layout = PptxSlideLayout.titleAndContent,
    this.titleAlign = PptxAlign.left,
    this.backgroundArgb = 0xFFFFFFFF,
    this.titleColorArgb = 0xFF18202C,
    this.bodyColorArgb = 0xFF334155,
    this.titleBold = true,
  });

  String title;
  String body;
  String secondaryBody;
  String notes;
  PptxSlideLayout layout;
  PptxAlign titleAlign;
  int backgroundArgb;
  int titleColorArgb;
  int bodyColorArgb;
  bool titleBold;

  PptxSlide deepCopy() => PptxSlide(
        title: title,
        body: body,
        secondaryBody: secondaryBody,
        notes: notes,
        layout: layout,
        titleAlign: titleAlign,
        backgroundArgb: backgroundArgb,
        titleColorArgb: titleColorArgb,
        bodyColorArgb: bodyColorArgb,
        titleBold: titleBold,
      );
}

class PptxPresentation {
  PptxPresentation({required this.slides, this.title});

  final List<PptxSlide> slides;
  final String? title;

  factory PptxPresentation.empty({String? title}) => PptxPresentation(
        title: title,
        slides: [
          PptxSlide(
            title: title?.isNotEmpty == true ? title! : 'Presentation Title',
            body: 'Click to add subtitle or presenter name',
            layout: PptxSlideLayout.title,
            titleAlign: PptxAlign.center,
            backgroundArgb: 0xFFFFFFFF,
            titleColorArgb: 0xFF18202C,
            bodyColorArgb: 0xFF475569,
          ),
        ],
      );

  PptxPresentation deepCopy() => PptxPresentation(
        title: title,
        slides: slides.map((s) => s.deepCopy()).toList(),
      );
}

/// Pure-Dart OOXML (`.pptx`) reader and writer built on `archive` and `xml`.
/// Supports 16:9 widescreen slides, layouts (title, content, two-column, blank),
/// slide background colors, alignment, text colors, and speaker notes.
class PptxCodec {
  static const String pptxMimeType =
      'application/vnd.openxmlformats-officedocument.presentationml.presentation';

  static const int maxFileBytes = 10 * 1024 * 1024; // 10 MB

  static bool isPptxMimeOrName({String? mimeType, required String fileName}) {
    final lowerName = fileName.toLowerCase();
    final lowerMime = (mimeType ?? '').toLowerCase();
    return lowerName.endsWith('.pptx') ||
        lowerMime == pptxMimeType ||
        lowerMime.contains('presentationml.presentation');
  }

  static String ensurePptxExtension(String rawName) =>
      OfficeFileUtils.sanitizeFileName(
        rawName,
        defaultStem: 'Untitled presentation',
        extension: '.pptx',
      );

  static String stripPptxExtension(String fileName) =>
      OfficeFileUtils.stripExtension(fileName, '.pptx');

  static void checkSizeLimit(String fileName, int sizeBytes) {
    if (sizeBytes > maxFileBytes) {
      final sizeMb = (sizeBytes / (1024 * 1024)).toStringAsFixed(1);
      final limitMb = (maxFileBytes / (1024 * 1024)).toStringAsFixed(0);
      throw PptxTooLargeException(
        'This presentation ($sizeMb MB) is too large to open in-app. '
        'The editor supports files up to $limitMb MB. '
        'Save it to your device to open it in PowerPoint, Keynote, or LibreOffice.',
      );
    }
  }

  static Future<PptxPresentation> parseFile(File file) async {
    final path = file.path;
    final length = await file.length();
    checkSizeLimit(path, length);
    return Isolate.run(() {
      final bytes = File(path).readAsBytesSync();
      checkSizeLimit(path, bytes.length);
      return parseBytes(bytes, fileName: path);
    });
  }

  static PptxPresentation parseBytes(
    List<int> bytes, {
    String fileName = 'presentation.pptx',
  }) {
    checkSizeLimit(fileName, bytes.length);
    if (bytes.isEmpty) {
      return PptxPresentation.empty();
    }
    if (OfficeFileUtils.isLegacyOle2Binary(bytes)) {
      throw const FormatException(
        'Legacy binary .ppt format is not supported in-app. Convert it to .pptx or save it to your device.',
      );
    }
    if (!OfficeFileUtils.looksLikeZip(bytes)) {
      throw const FormatException(
        'This file is not a valid PowerPoint (.pptx) archive. It may be corrupted or in a different format.',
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
          'Could not decompress this PowerPoint (.pptx) file. The archive may be corrupted or truncated.',
        );
      }
      rethrow;
    }
    OfficeFileUtils.checkArchiveSafety(archive, formatLabel: 'PowerPoint (.pptx)');

    final entries = <String, ArchiveFile>{};
    for (final file in archive) {
      if (file.isFile) {
        entries[file.name.replaceAll('\\', '/')] = file;
      }
    }

    String? title;
    final coreFile = entries['docProps/core.xml'];
    if (coreFile != null) {
      try {
        final coreDoc = XmlDocument.parse(_readEntry(coreFile, 'docProps/core.xml'));
        for (final el in coreDoc.descendants.whereType<XmlElement>()) {
          if (el.localName == 'title' && el.innerText.trim().isNotEmpty) {
            title = el.innerText.trim();
            break;
          }
        }
      } catch (_) {}
    }

    // Resolve ordered slide list via presentation.xml + presentation.xml.rels.
    final relTargets = <String, String>{};
    final presRelsFile = entries['ppt/_rels/presentation.xml.rels'];
    if (presRelsFile != null) {
      try {
        final relsDoc = XmlDocument.parse(_readEntry(presRelsFile, 'presentation rels'));
        for (final rel in relsDoc.descendants.whereType<XmlElement>().where((e) => e.localName == 'Relationship')) {
          final id = rel.getAttribute('Id');
          var target = rel.getAttribute('Target');
          if (id == null || target == null) continue;
          target = target.replaceAll('\\', '/');
          if (target.startsWith('/')) {
            target = target.substring(1);
          } else if (!target.startsWith('ppt/')) {
            target = 'ppt/$target';
          }
          relTargets[id] = target;
        }
      } catch (_) {}
    }

    final slidePaths = <String>[];
    final presFile = entries['ppt/presentation.xml'];
    if (presFile != null) {
      try {
        final presDoc = XmlDocument.parse(_readEntry(presFile, 'presentation.xml'));
        for (final sldId in presDoc.descendants.whereType<XmlElement>().where((e) => e.localName == 'sldId')) {
          String? rid;
          for (final a in sldId.attributes) {
            if (a.localName == 'id') {
              rid = a.value;
              break;
            }
          }
          final target = rid != null ? relTargets[rid] : null;
          if (target != null && entries.containsKey(target)) {
            slidePaths.add(target);
          }
        }
      } on XmlException {
        throw const FormatException(
          'This PowerPoint file contains malformed presentation XML.',
        );
      }
    }

    if (slidePaths.isEmpty) {
      final fallback = entries.keys
          .where((k) => k.startsWith('ppt/slides/') && k.endsWith('.xml'))
          .toList()
        ..sort((a, b) {
          final na = int.tryParse(RegExp(r'(\d+)\.xml$').firstMatch(a)?.group(1) ?? '') ?? 0;
          final nb = int.tryParse(RegExp(r'(\d+)\.xml$').firstMatch(b)?.group(1) ?? '') ?? 0;
          return na.compareTo(nb);
        });
      slidePaths.addAll(fallback);
    }

    if (slidePaths.isEmpty) {
      throw const FormatException('No readable slides found in this PowerPoint file.');
    }

    final slides = <PptxSlide>[];
    for (final slidePath in slidePaths) {
      final slideFile = entries[slidePath]!;
      final XmlDocument slideDoc;
      try {
        slideDoc = XmlDocument.parse(_readEntry(slideFile, slidePath));
      } on XmlException {
        throw FormatException('Slide "$slidePath" contains malformed XML.');
      }
      final notesText = _readNotesForSlide(slidePath, entries);
      slides.add(_parseSlide(slideDoc, notesText));
    }

    return PptxPresentation(slides: slides, title: title);
  }

  static String _readNotesForSlide(
    String slidePath,
    Map<String, ArchiveFile> entries,
  ) {
    final fileName = slidePath.split('/').last;
    final relsPath = 'ppt/slides/_rels/$fileName.rels';
    final relsFile = entries[relsPath];
    if (relsFile == null) return '';

    try {
      final relsDoc = XmlDocument.parse(_readEntry(relsFile, relsPath));
      for (final rel in relsDoc.descendants.whereType<XmlElement>().where((e) => e.localName == 'Relationship')) {
        final type = rel.getAttribute('Type') ?? '';
        var target = rel.getAttribute('Target') ?? '';
        if (!type.contains('notesSlide') && !target.contains('notesSlide')) {
          continue;
        }
        target = target.replaceAll('\\', '/');
        if (target.startsWith('../')) {
          target = 'ppt/${target.substring(3)}';
        } else if (target.startsWith('/')) {
          target = target.substring(1);
        } else if (!target.startsWith('ppt/')) {
          target = 'ppt/slides/$target';
        }
        final notesFile = entries[target];
        if (notesFile == null) continue;
        final notesDoc = XmlDocument.parse(_readEntry(notesFile, target));
        final lines = <String>[];
        for (final sp in notesDoc.descendants.whereType<XmlElement>().where((e) => e.localName == 'sp')) {
          final ph = sp.descendants.whereType<XmlElement>().where((e) => e.localName == 'ph').firstOrNull;
          final phType = ph?.getAttribute('type');
          if (phType != null && phType != 'body') continue;
          final text = _extractShapeText(sp).text.trim();
          if (text.isNotEmpty) lines.add(text);
        }
        return lines.join('\n');
      }
    } catch (_) {}
    return '';
  }

  static PptxSlide _parseSlide(XmlDocument doc, String notesText) {
    var bgArgb = 0xFFFFFFFF;
    final bgEl = doc.descendants.whereType<XmlElement>().where((e) => e.localName == 'bg').firstOrNull;
    if (bgEl != null) {
      final srgb = bgEl.descendants.whereType<XmlElement>().where((e) => e.localName == 'srgbClr').firstOrNull;
      final parsed = _parseHexColor(srgb?.getAttribute('val'));
      if (parsed != null) bgArgb = parsed;
    }

    final isDarkBg = _isDarkColor(bgArgb);
    var titleText = '';
    var titleAlign = PptxAlign.left;
    int? titleColor;
    var hasTitlePh = false;
    var hasCenterTitle = false;

    final bodyShapes = <({String text, int? color})>[];

    for (final sp in doc.descendants.whereType<XmlElement>().where((e) => e.localName == 'sp')) {
      final extracted = _extractShapeText(sp);
      if (extracted.text.trim().isEmpty) continue;

      final ph = sp.descendants.whereType<XmlElement>().where((e) => e.localName == 'ph').firstOrNull;
      final phType = ph?.getAttribute('type') ?? '';
      final shapeName = sp.descendants
              .whereType<XmlElement>()
              .where((e) => e.localName == 'cNvPr')
              .firstOrNull
              ?.getAttribute('name')
              ?.toLowerCase() ??
          '';

      final isTitle = phType == 'title' ||
          phType == 'ctrTitle' ||
          shapeName.startsWith('title');

      if (isTitle && titleText.isEmpty) {
        hasTitlePh = true;
        if (phType == 'ctrTitle') hasCenterTitle = true;
        titleText = extracted.text;
        titleAlign = extracted.align;
        titleColor = extracted.color;
      } else {
        bodyShapes.add((text: extracted.text, color: extracted.color));
      }
    }

    if (!hasTitlePh && bodyShapes.isNotEmpty) {
      titleText = bodyShapes.removeAt(0).text;
    }

    var bodyText = '';
    var secondaryBody = '';
    int? bodyColor;
    PptxSlideLayout layout;

    if (bodyShapes.length >= 2) {
      layout = PptxSlideLayout.twoColumn;
      bodyText = bodyShapes[0].text;
      bodyColor = bodyShapes[0].color;
      secondaryBody = bodyShapes.sublist(1).map((e) => e.text).join('\n\n');
    } else if (bodyShapes.length == 1) {
      bodyText = bodyShapes.first.text;
      bodyColor = bodyShapes.first.color;
      layout = (hasCenterTitle || titleAlign == PptxAlign.center)
          ? PptxSlideLayout.title
          : PptxSlideLayout.titleAndContent;
    } else {
      layout = titleText.isEmpty
          ? PptxSlideLayout.blank
          : PptxSlideLayout.title;
    }

    return PptxSlide(
      title: titleText,
      body: bodyText,
      secondaryBody: secondaryBody,
      notes: notesText,
      layout: layout,
      titleAlign: titleAlign,
      backgroundArgb: bgArgb,
      titleColorArgb: titleColor ?? (isDarkBg ? 0xFFF8FAFC : 0xFF18202C),
      bodyColorArgb: bodyColor ?? (isDarkBg ? 0xFFCBD5E1 : 0xFF334155),
    );
  }

  static ({String text, PptxAlign align, int? color}) _extractShapeText(XmlElement sp) {
    final txBody = sp.childElements.where((e) => e.localName == 'txBody').firstOrNull;
    if (txBody == null) {
      return (text: '', align: PptxAlign.left, color: null);
    }

    final paragraphs = <String>[];
    var align = PptxAlign.left;
    int? firstColor;

    for (final pEl in txBody.childElements.where((e) => e.localName == 'p')) {
      final pPr = pEl.childElements.where((e) => e.localName == 'pPr').firstOrNull;
      final algn = pPr?.getAttribute('algn');
      if (paragraphs.isEmpty && algn != null) {
        align = switch (algn) {
          'ctr' => PptxAlign.center,
          'r' => PptxAlign.right,
          _ => PptxAlign.left,
        };
      }

      final buf = StringBuffer();
      for (final child in pEl.childElements) {
        if (child.localName == 'r') {
          if (firstColor == null) {
            final srgb = child.descendants
                .whereType<XmlElement>()
                .where((e) => e.localName == 'srgbClr')
                .firstOrNull;
            firstColor = _parseHexColor(srgb?.getAttribute('val'));
          }
          for (final t in child.childElements.where((e) => e.localName == 't')) {
            buf.write(t.innerText);
          }
        } else if (child.localName == 'br') {
          buf.write('\n');
        }
      }
      paragraphs.add(buf.toString());
    }

    return (
      text: paragraphs.join('\n'),
      align: align,
      color: firstColor,
    );
  }

  static int? _parseHexColor(String? raw) {
    if (raw == null) return null;
    final clean = raw.trim().replaceFirst('#', '');
    if (!RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(clean)) return null;
    return int.tryParse('FF$clean', radix: 16);
  }

  static bool _isDarkColor(int argb) {
    final r = (argb >> 16) & 0xFF;
    final g = (argb >> 8) & 0xFF;
    final b = argb & 0xFF;
    final lum = 0.299 * r + 0.587 * g + 0.114 * b;
    return lum < 128;
  }

  static String _hexRgb(int argb) =>
      (argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase();

  static String _readEntry(ArchiveFile entry, String label) {
    if (entry.size > OfficeFileUtils.maxEntryUncompressedBytes) {
      final mb = (entry.size / (1024 * 1024)).toStringAsFixed(1);
      throw PptxTooLargeException(
        'This presentation contains data too large to open ($label is $mb MB uncompressed).',
      );
    }
    final bytes = entry.readBytes();
    if (bytes == null) return '';
    if (bytes.length > OfficeFileUtils.maxEntryUncompressedBytes) {
      final mb = (bytes.length / (1024 * 1024)).toStringAsFixed(1);
      throw PptxTooLargeException(
        'This presentation contains data too large to open ($label is $mb MB uncompressed).',
      );
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  static Future<Uint8List> encodeAsync(PptxPresentation presentation) {
    return Isolate.run(() => encode(presentation));
  }

  static Uint8List encode(PptxPresentation presentation) {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final slides = presentation.slides.isEmpty
        ? PptxPresentation.empty().slides
        : presentation.slides;

    final archive = Archive();
    void addUtf8(String path, String content) {
      final b = utf8.encode(content);
      archive.addFile(ArchiveFile(path, b.length, b));
    }

    final noteFlags = slides.map((s) => s.notes.trim().isNotEmpty).toList();

    addUtf8('[Content_Types].xml', _buildContentTypesXml(slides.length, noteFlags));
    addUtf8('_rels/.rels', _buildRootRelsXml());
    addUtf8('ppt/presentation.xml', _buildPresentationXml(slides.length));
    addUtf8('ppt/_rels/presentation.xml.rels', _buildPresentationRelsXml(slides.length));
    addUtf8('ppt/slideMasters/slideMaster1.xml', _buildSlideMasterXml());
    addUtf8('ppt/slideMasters/_rels/slideMaster1.xml.rels', _buildSlideMasterRelsXml());
    addUtf8('ppt/slideLayouts/slideLayout1.xml', _buildSlideLayoutXml());
    addUtf8('ppt/slideLayouts/_rels/slideLayout1.xml.rels', _buildSlideLayoutRelsXml());
    addUtf8('ppt/theme/theme1.xml', _buildThemeXml());

    for (var i = 0; i < slides.length; i++) {
      final n = i + 1;
      addUtf8('ppt/slides/slide$n.xml', _buildSlideXml(slides[i], n));
      addUtf8(
        'ppt/slides/_rels/slide$n.xml.rels',
        _buildSlideRelsXml(n, hasNotes: noteFlags[i]),
      );
      if (noteFlags[i]) {
        addUtf8('ppt/notesSlides/notesSlide$n.xml', _buildNotesSlideXml(slides[i].notes));
        addUtf8('ppt/notesSlides/_rels/notesSlide$n.xml.rels', _buildNotesSlideRelsXml(n));
      }
    }

    addUtf8('docProps/core.xml', _buildCoreXml(presentation.title ?? 'Presentation', nowIso));
    addUtf8('docProps/app.xml', _buildAppXml(slides.length));

    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  static String _buildContentTypesXml(int slideCount, List<bool> noteFlags) {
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
          'PartName': '/ppt/presentation.xml',
          'ContentType':
              'application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml',
        });
        b.element('Override', attributes: {
          'PartName': '/ppt/slideMasters/slideMaster1.xml',
          'ContentType':
              'application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml',
        });
        b.element('Override', attributes: {
          'PartName': '/ppt/slideLayouts/slideLayout1.xml',
          'ContentType':
              'application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml',
        });
        b.element('Override', attributes: {
          'PartName': '/ppt/theme/theme1.xml',
          'ContentType':
              'application/vnd.openxmlformats-officedocument.theme+xml',
        });
        for (var i = 1; i <= slideCount; i++) {
          b.element('Override', attributes: {
            'PartName': '/ppt/slides/slide$i.xml',
            'ContentType':
                'application/vnd.openxmlformats-officedocument.presentationml.slide+xml',
          });
          if (noteFlags[i - 1]) {
            b.element('Override', attributes: {
              'PartName': '/ppt/notesSlides/notesSlide$i.xml',
              'ContentType':
                  'application/vnd.openxmlformats-officedocument.presentationml.notesSlide+xml',
            });
          }
        }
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
          'Target': 'ppt/presentation.xml',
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

  static String _buildPresentationXml(int slideCount) {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'p:presentation',
      attributes: {
        'xmlns:a': 'http://schemas.openxmlformats.org/drawingml/2006/main',
        'xmlns:r':
            'http://schemas.openxmlformats.org/officeDocument/2006/relationships',
        'xmlns:p': 'http://schemas.openxmlformats.org/presentationml/2006/main',
      },
      nest: () {
        b.element('p:sldMasterIdLst', nest: () {
          b.element('p:sldMasterId', attributes: {
            'id': '2147483648',
            'r:id': 'rId1',
          });
        });
        b.element('p:sldIdLst', nest: () {
          for (var i = 1; i <= slideCount; i++) {
            b.element('p:sldId', attributes: {
              'id': '${255 + i}',
              'r:id': 'rId${i + 1}',
            });
          }
        });
        // 16:9 widescreen dimensions in EMUs.
        b.element('p:sldSz', attributes: {
          'cx': '12192000',
          'cy': '6858000',
          'type': 'screen16x9',
        });
        b.element('p:notesSz', attributes: {
          'cx': '6858000',
          'cy': '9144000',
        });
      },
    );
    return b.buildDocument().toXmlString();
  }

  static String _buildPresentationRelsXml(int slideCount) {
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
              'http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster',
          'Target': 'slideMasters/slideMaster1.xml',
        });
        for (var i = 1; i <= slideCount; i++) {
          b.element('Relationship', attributes: {
            'Id': 'rId${i + 1}',
            'Type':
                'http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide',
            'Target': 'slides/slide$i.xml',
          });
        }
        b.element('Relationship', attributes: {
          'Id': 'rId${slideCount + 2}',
          'Type':
              'http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme',
          'Target': 'theme/theme1.xml',
        });
      },
    );
    return b.buildDocument().toXmlString();
  }

  static String _buildSlideMasterXml() {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'p:sldMaster',
      attributes: {
        'xmlns:a': 'http://schemas.openxmlformats.org/drawingml/2006/main',
        'xmlns:r':
            'http://schemas.openxmlformats.org/officeDocument/2006/relationships',
        'xmlns:p': 'http://schemas.openxmlformats.org/presentationml/2006/main',
      },
      nest: () {
        b.element('p:cSld', nest: () {
          b.element('p:bg', nest: () {
            b.element('p:bgRef', attributes: {'idx': '1001'}, nest: () {
              b.element('a:schemeClr', attributes: {'val': 'bg1'});
            });
          });
          b.element('p:spTree', nest: () {
            b.element('p:nvGrpSpPr', nest: () {
              b.element('p:cNvPr', attributes: {'id': '1', 'name': ''});
              b.element('p:cNvGrpSpPr');
              b.element('p:nvPr');
            });
            b.element('p:grpSpPr');
          });
        });
        b.element('p:clrMap', attributes: {
          'bg1': 'lt1',
          'tx1': 'dk1',
          'bg2': 'lt2',
          'tx2': 'dk2',
          'accent1': 'accent1',
          'accent2': 'accent2',
          'accent3': 'accent3',
          'accent4': 'accent4',
          'accent5': 'accent5',
          'accent6': 'accent6',
          'hlink': 'hlink',
          'folHlink': 'folHlink',
        });
        b.element('p:sldLayoutIdLst', nest: () {
          b.element('p:sldLayoutId', attributes: {
            'id': '2147483649',
            'r:id': 'rId1',
          });
        });
      },
    );
    return b.buildDocument().toXmlString();
  }

  static String _buildSlideMasterRelsXml() {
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
              'http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout',
          'Target': '../slideLayouts/slideLayout1.xml',
        });
        b.element('Relationship', attributes: {
          'Id': 'rId2',
          'Type':
              'http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme',
          'Target': '../theme/theme1.xml',
        });
      },
    );
    return b.buildDocument().toXmlString();
  }

  static String _buildSlideLayoutXml() {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'p:sldLayout',
      attributes: {
        'xmlns:a': 'http://schemas.openxmlformats.org/drawingml/2006/main',
        'xmlns:r':
            'http://schemas.openxmlformats.org/officeDocument/2006/relationships',
        'xmlns:p': 'http://schemas.openxmlformats.org/presentationml/2006/main',
        'type': 'blank',
        'preserve': '1',
      },
      nest: () {
        b.element('p:cSld', attributes: {'name': 'Blank'}, nest: () {
          b.element('p:spTree', nest: () {
            b.element('p:nvGrpSpPr', nest: () {
              b.element('p:cNvPr', attributes: {'id': '1', 'name': ''});
              b.element('p:cNvGrpSpPr');
              b.element('p:nvPr');
            });
            b.element('p:grpSpPr');
          });
        });
        b.element('p:clrMapOvr', nest: () {
          b.element('a:masterClrMapping');
        });
      },
    );
    return b.buildDocument().toXmlString();
  }

  static String _buildSlideLayoutRelsXml() {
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
              'http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster',
          'Target': '../slideMasters/slideMaster1.xml',
        });
      },
    );
    return b.buildDocument().toXmlString();
  }

  static String _buildThemeXml() {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'a:theme',
      attributes: {
        'xmlns:a': 'http://schemas.openxmlformats.org/drawingml/2006/main',
        'name': 'FerroGram Theme',
      },
      nest: () {
        b.element('a:themeElements', nest: () {
          b.element('a:clrScheme', attributes: {'name': 'FerroGram'}, nest: () {
            void clr(String name, String hex) => b.element(
                  'a:$name',
                  nest: () => b.element('a:srgbClr', attributes: {'val': hex}),
                );
            clr('dk1', '18202C');
            clr('lt1', 'FFFFFF');
            clr('dk2', '334155');
            clr('lt2', 'F1F5F9');
            clr('accent1', 'D24726');
            clr('accent2', '2B7CD3');
            clr('accent3', '1D6F42');
            clr('accent4', 'D97706');
            clr('accent5', '7C3AED');
            clr('accent6', '0D9488');
            clr('hlink', '2563EB');
            clr('folHlink', '7C3AED');
          });
          b.element('a:fontScheme', attributes: {'name': 'FerroGram'}, nest: () {
            b.element('a:majorFont', nest: () {
              b.element('a:latin', attributes: {'typeface': 'Calibri'});
            });
            b.element('a:minorFont', nest: () {
              b.element('a:latin', attributes: {'typeface': 'Calibri'});
            });
          });
          b.element('a:fmtScheme', attributes: {'name': 'FerroGram'}, nest: () {
            b.element('a:fillStyleLst', nest: () {
              b.element('a:solidFill', nest: () => b.element('a:schemeClr', attributes: {'val': 'phClr'}));
              b.element('a:solidFill', nest: () => b.element('a:schemeClr', attributes: {'val': 'phClr'}));
              b.element('a:solidFill', nest: () => b.element('a:schemeClr', attributes: {'val': 'phClr'}));
            });
            b.element('a:lnStyleLst', nest: () {
              b.element('a:ln', attributes: {'w': '9525'}, nest: () => b.element('a:noFill'));
              b.element('a:ln', attributes: {'w': '9525'}, nest: () => b.element('a:noFill'));
              b.element('a:ln', attributes: {'w': '9525'}, nest: () => b.element('a:noFill'));
            });
            b.element('a:effectStyleLst', nest: () {
              b.element('a:effectStyle', nest: () => b.element('a:effectLst'));
              b.element('a:effectStyle', nest: () => b.element('a:effectLst'));
              b.element('a:effectStyle', nest: () => b.element('a:effectLst'));
            });
            b.element('a:bgFillStyleLst', nest: () {
              b.element('a:solidFill', nest: () => b.element('a:schemeClr', attributes: {'val': 'phClr'}));
              b.element('a:solidFill', nest: () => b.element('a:schemeClr', attributes: {'val': 'phClr'}));
              b.element('a:solidFill', nest: () => b.element('a:schemeClr', attributes: {'val': 'phClr'}));
            });
          });
        });
      },
    );
    return b.buildDocument().toXmlString();
  }

  static String _buildSlideXml(PptxSlide slide, int slideNumber) {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'p:sld',
      attributes: {
        'xmlns:a': 'http://schemas.openxmlformats.org/drawingml/2006/main',
        'xmlns:r':
            'http://schemas.openxmlformats.org/officeDocument/2006/relationships',
        'xmlns:p': 'http://schemas.openxmlformats.org/presentationml/2006/main',
      },
      nest: () {
        b.element('p:cSld', nest: () {
          b.element('p:bg', nest: () {
            b.element('p:bgPr', nest: () {
              b.element('a:solidFill', nest: () {
                b.element('a:srgbClr', attributes: {'val': _hexRgb(slide.backgroundArgb)});
              });
              b.element('a:effectLst');
            });
          });
          b.element('p:spTree', nest: () {
            b.element('p:nvGrpSpPr', nest: () {
              b.element('p:cNvPr', attributes: {'id': '1', 'name': ''});
              b.element('p:cNvGrpSpPr');
              b.element('p:nvPr');
            });
            b.element('p:grpSpPr');

            final algnAttr = switch (slide.titleAlign) {
              PptxAlign.center => 'ctr',
              PptxAlign.right => 'r',
              PptxAlign.left => 'l',
            };

            if (slide.layout == PptxSlideLayout.title) {
              _writeTextShape(
                b,
                id: 2,
                name: 'Title $slideNumber',
                phType: 'ctrTitle',
                x: 914400,
                y: 1900000,
                cx: 10363200,
                cy: 1800000,
                text: slide.title,
                fontSizePt: 44,
                bold: slide.titleBold,
                colorArgb: slide.titleColorArgb,
                algn: algnAttr,
                anchor: 'b',
              );
              if (slide.body.isNotEmpty) {
                _writeTextShape(
                  b,
                  id: 3,
                  name: 'Subtitle $slideNumber',
                  phType: 'subTitle',
                  x: 1371600,
                  y: 3900000,
                  cx: 9448800,
                  cy: 1300000,
                  text: slide.body,
                  fontSizePt: 22,
                  bold: false,
                  colorArgb: slide.bodyColorArgb,
                  algn: algnAttr,
                  anchor: 't',
                );
              }
            } else if (slide.layout == PptxSlideLayout.twoColumn) {
              _writeTextShape(
                b,
                id: 2,
                name: 'Title $slideNumber',
                phType: 'title',
                x: 685800,
                y: 457200,
                cx: 10820400,
                cy: 1050000,
                text: slide.title,
                fontSizePt: 34,
                bold: slide.titleBold,
                colorArgb: slide.titleColorArgb,
                algn: algnAttr,
                anchor: 'ctr',
              );
              _writeTextShape(
                b,
                id: 3,
                name: 'Content Left',
                phType: 'body',
                x: 685800,
                y: 1700000,
                cx: 5200000,
                cy: 4500000,
                text: slide.body,
                fontSizePt: 20,
                bold: false,
                colorArgb: slide.bodyColorArgb,
                algn: 'l',
                anchor: 't',
              );
              _writeTextShape(
                b,
                id: 4,
                name: 'Content Right',
                phType: 'body',
                x: 6306200,
                y: 1700000,
                cx: 5200000,
                cy: 4500000,
                text: slide.secondaryBody,
                fontSizePt: 20,
                bold: false,
                colorArgb: slide.bodyColorArgb,
                algn: 'l',
                anchor: 't',
              );
            } else if (slide.layout == PptxSlideLayout.titleAndContent) {
              _writeTextShape(
                b,
                id: 2,
                name: 'Title $slideNumber',
                phType: 'title',
                x: 685800,
                y: 457200,
                cx: 10820400,
                cy: 1050000,
                text: slide.title,
                fontSizePt: 34,
                bold: slide.titleBold,
                colorArgb: slide.titleColorArgb,
                algn: algnAttr,
                anchor: 'ctr',
              );
              if (slide.body.isNotEmpty) {
                _writeTextShape(
                  b,
                  id: 3,
                  name: 'Content $slideNumber',
                  phType: 'body',
                  x: 685800,
                  y: 1700000,
                  cx: 10820400,
                  cy: 4500000,
                  text: slide.body,
                  fontSizePt: 22,
                  bold: false,
                  colorArgb: slide.bodyColorArgb,
                  algn: 'l',
                  anchor: 't',
                );
              }
            }
          });
        });
        b.element('p:clrMapOvr', nest: () {
          b.element('a:masterClrMapping');
        });
      },
    );
    return b.buildDocument().toXmlString();
  }

  static void _writeTextShape(
    XmlBuilder b, {
    required int id,
    required String name,
    required String phType,
    required int x,
    required int y,
    required int cx,
    required int cy,
    required String text,
    required int fontSizePt,
    required bool bold,
    required int colorArgb,
    required String algn,
    required String anchor,
  }) {
    b.element('p:sp', nest: () {
      b.element('p:nvSpPr', nest: () {
        b.element('p:cNvPr', attributes: {'id': '$id', 'name': name});
        b.element('p:cNvSpPr', nest: () {
          b.element('a:spLocks', attributes: {'noGrp': '1'});
        });
        b.element('p:nvPr', nest: () {
          b.element('p:ph', attributes: {'type': phType});
        });
      });
      b.element('p:spPr', nest: () {
        b.element('a:xfrm', nest: () {
          b.element('a:off', attributes: {'x': '$x', 'y': '$y'});
          b.element('a:ext', attributes: {'cx': '$cx', 'cy': '$cy'});
        });
        b.element('a:prstGeom', attributes: {'prst': 'rect'}, nest: () {
          b.element('a:avLst');
        });
      });
      b.element('p:txBody', nest: () {
        b.element('a:bodyPr', attributes: {'wrap': 'square', 'anchor': anchor});
        b.element('a:lstStyle');
        final lines = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
        for (final line in lines) {
          b.element('a:p', nest: () {
            b.element('a:pPr', attributes: {'algn': algn});
            if (line.isNotEmpty) {
              b.element('a:r', nest: () {
                b.element('a:rPr', attributes: {
                  'lang': 'en-US',
                  'sz': '${fontSizePt * 100}',
                  if (bold) 'b': '1',
                }, nest: () {
                  b.element('a:solidFill', nest: () {
                    b.element('a:srgbClr', attributes: {'val': _hexRgb(colorArgb)});
                  });
                });
                b.element('a:t', nest: line);
              });
            }
          });
        }
      });
    });
  }

  static String _buildSlideRelsXml(int slideNumber, {required bool hasNotes}) {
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
              'http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout',
          'Target': '../slideLayouts/slideLayout1.xml',
        });
        if (hasNotes) {
          b.element('Relationship', attributes: {
            'Id': 'rId2',
            'Type':
                'http://schemas.openxmlformats.org/officeDocument/2006/relationships/notesSlide',
            'Target': '../notesSlides/notesSlide$slideNumber.xml',
          });
        }
      },
    );
    return b.buildDocument().toXmlString();
  }

  static String _buildNotesSlideXml(String notes) {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    b.element(
      'p:notes',
      attributes: {
        'xmlns:a': 'http://schemas.openxmlformats.org/drawingml/2006/main',
        'xmlns:r':
            'http://schemas.openxmlformats.org/officeDocument/2006/relationships',
        'xmlns:p': 'http://schemas.openxmlformats.org/presentationml/2006/main',
      },
      nest: () {
        b.element('p:cSld', nest: () {
          b.element('p:spTree', nest: () {
            b.element('p:nvGrpSpPr', nest: () {
              b.element('p:cNvPr', attributes: {'id': '1', 'name': ''});
              b.element('p:cNvGrpSpPr');
              b.element('p:nvPr');
            });
            b.element('p:grpSpPr');
            _writeTextShape(
              b,
              id: 2,
              name: 'Notes Placeholder',
              phType: 'body',
              x: 685800,
              y: 4343400,
              cx: 5486400,
              cy: 4114800,
              text: notes,
              fontSizePt: 12,
              bold: false,
              colorArgb: 0xFF18202C,
              algn: 'l',
              anchor: 't',
            );
          });
        });
      },
    );
    return b.buildDocument().toXmlString();
  }

  static String _buildNotesSlideRelsXml(int slideNumber) {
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
              'http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide',
          'Target': '../slides/slide$slideNumber.xml',
        });
      },
    );
    return b.buildDocument().toXmlString();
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

  static String _buildAppXml(int slideCount) {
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
        b.element('Slides', nest: '$slideCount');
      },
    );
    return b.buildDocument().toXmlString();
  }
}
