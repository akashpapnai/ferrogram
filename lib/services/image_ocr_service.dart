import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;

/// A recognized text line or block with normalized image coordinates (`0..1`).
class OcrTextBlock {
  const OcrTextBlock({
    required this.text,
    required this.normalizedRect,
  });

  final String text;

  /// Bounding box in `[0..1]` fractions of the original image width/height.
  final Rect normalizedRect;
}

class OcrResult {
  const OcrResult({
    required this.fullText,
    required this.blocks,
    this.engine,
    this.unavailableMessage,
  });

  final String fullText;
  final List<OcrTextBlock> blocks;
  final String? engine;
  final String? unavailableMessage;

  bool get isUnavailable => unavailableMessage != null;
  bool get hasText => fullText.trim().isNotEmpty;
}

/// 100% local, offline OCR service for selecting text from images.
///
/// - **Linux**: `tesseract` CLI with TSV word/line bounding boxes.
/// - **Windows**: built-in `Windows.Media.Ocr.OcrEngine` via PowerShell.
/// - **macOS**: Apple Vision (`VNRecognizeTextRequest`) via `swift`, falling
///   back to `tesseract` when available.
/// - **Android / iOS**: invokes optional native channel
///   `com.ferrogram.ferrogram/ocr`.
class ImageOcrService {
  static const MethodChannel _nativeChannel = MethodChannel(
    'com.ferrogram.ferrogram/ocr',
  );

  static Future<OcrResult> recognizeFile(File file) async {
    if (!await file.exists()) {
      return const OcrResult(
        fullText: '',
        blocks: [],
        unavailableMessage: 'Image file is not available locally.',
      );
    }

    try {
      if (Platform.isLinux) {
        return await _recognizeWithTesseract(file);
      }
      if (Platform.isWindows) {
        return await _recognizeOnWindows(file);
      }
      if (Platform.isMacOS) {
        return await _recognizeOnMacOs(file);
      }
      if (Platform.isAndroid || Platform.isIOS) {
        return await _recognizeNativeMobile(file);
      }
    } catch (e) {
      debugPrint('Local OCR failed: $e');
      return OcrResult(
        fullText: '',
        blocks: const [],
        unavailableMessage: 'Text recognition failed: $e',
      );
    }

    return const OcrResult(
      fullText: '',
      blocks: [],
      unavailableMessage: 'Text recognition is not supported on this platform.',
    );
  }

  static Future<OcrResult> _recognizeNativeMobile(File file) async {
    try {
      final raw = await _nativeChannel.invokeMethod<Map<Object?, Object?>>(
        'recognizeFile',
        {'path': file.path},
      );
      if (raw == null) {
        return const OcrResult(fullText: '', blocks: [], engine: 'native');
      }
      final fullText = (raw['text'] as String?) ?? '';
      final rawBlocks = (raw['blocks'] as List<Object?>?) ?? const [];
      final blocks = <OcrTextBlock>[];
      for (final entry in rawBlocks) {
        if (entry is! Map) continue;
        final text = (entry['text'] as String?)?.trim() ?? '';
        final l = (entry['left'] as num?)?.toDouble();
        final t = (entry['top'] as num?)?.toDouble();
        final r = (entry['right'] as num?)?.toDouble();
        final b = (entry['bottom'] as num?)?.toDouble();
        if (text.isEmpty || l == null || t == null || r == null || b == null) {
          continue;
        }
        blocks.add(
          OcrTextBlock(
            text: text,
            normalizedRect: Rect.fromLTRB(
              l.clamp(0.0, 1.0),
              t.clamp(0.0, 1.0),
              r.clamp(0.0, 1.0),
              b.clamp(0.0, 1.0),
            ),
          ),
        );
      }
      return OcrResult(fullText: fullText, blocks: blocks, engine: 'native');
    } on MissingPluginException {
      return const OcrResult(
        fullText: '',
        blocks: [],
        unavailableMessage:
            'On-device OCR engine is not enabled on this mobile build yet.',
      );
    }
  }

  static Future<OcrResult> _recognizeWithTesseract(File file) async {
    final size = await _readImageDimensions(file);
    ProcessResult res;
    try {
      res = await Process.run('tesseract', [
        file.path,
        'stdout',
        '--oem',
        '1',
        'tsv',
      ]);
    } on ProcessException {
      return const OcrResult(
        fullText: '',
        blocks: [],
        unavailableMessage:
            'Tesseract OCR is not installed. Run: sudo apt install tesseract-ocr',
      );
    }

    if (res.exitCode != 0) {
      final err = (res.stderr ?? '').toString().trim();
      return OcrResult(
        fullText: '',
        blocks: const [],
        unavailableMessage: err.isEmpty
            ? 'Tesseract OCR exited with code ${res.exitCode}.'
            : 'Tesseract OCR error: $err',
      );
    }

    final tsv = (res.stdout ?? '').toString();
    final parsed = parseTesseractTsv(
      tsv,
      imageWidth: size?.width,
      imageHeight: size?.height,
    );
    return OcrResult(
      fullText: parsed.fullText,
      blocks: parsed.blocks,
      engine: 'tesseract',
    );
  }

  /// Parses Tesseract TSV output into grouped line blocks with normalized rects.
  @visibleForTesting
  static ({String fullText, List<OcrTextBlock> blocks}) parseTesseractTsv(
    String tsv, {
    double? imageWidth,
    double? imageHeight,
  }) {
    final lines = const LineSplitter().convert(tsv);
    if (lines.length <= 1) return (fullText: '', blocks: const []);

    final grouped = <String, _LineAccum>{};
    var maxX = imageWidth ?? 0.0;
    var maxY = imageHeight ?? 0.0;

    for (var i = 1; i < lines.length; i++) {
      final cols = lines[i].split('\t');
      if (cols.length < 12) continue;
      final level = int.tryParse(cols[0]) ?? 0;
      if (level != 5) continue; // Word level
      final conf = double.tryParse(cols[10]) ?? -1;
      final text = cols[11].trim();
      if (text.isEmpty || conf < 15) continue;

      final left = double.tryParse(cols[6]) ?? 0;
      final top = double.tryParse(cols[7]) ?? 0;
      final width = double.tryParse(cols[8]) ?? 0;
      final height = double.tryParse(cols[9]) ?? 0;
      final right = left + width;
      final bottom = top + height;
      if (right > maxX) maxX = right;
      if (bottom > maxY) maxY = bottom;

      final lineKey = '${cols[1]}_${cols[2]}_${cols[3]}_${cols[4]}';
      final acc = grouped.putIfAbsent(
        lineKey,
        () => _LineAccum(
          left: left,
          top: top,
          right: right,
          bottom: bottom,
        ),
      );
      acc.words.add(text);
      if (left < acc.left) acc.left = left;
      if (top < acc.top) acc.top = top;
      if (right > acc.right) acc.right = right;
      if (bottom > acc.bottom) acc.bottom = bottom;
    }

    if (grouped.isEmpty || maxX <= 0 || maxY <= 0) {
      return (fullText: '', blocks: const []);
    }

    final blocks = <OcrTextBlock>[];
    final fullLines = <String>[];
    for (final acc in grouped.values) {
      final lineText = acc.words.join(' ').trim();
      if (lineText.isEmpty) continue;
      fullLines.add(lineText);
      blocks.add(
        OcrTextBlock(
          text: lineText,
          normalizedRect: Rect.fromLTRB(
            (acc.left / maxX).clamp(0.0, 1.0),
            (acc.top / maxY).clamp(0.0, 1.0),
            (acc.right / maxX).clamp(0.0, 1.0),
            (acc.bottom / maxY).clamp(0.0, 1.0),
          ),
        ),
      );
    }

    return (fullText: fullLines.join('\n'), blocks: blocks);
  }

  static Future<OcrResult> _recognizeOnWindows(File file) async {
    final escaped = file.path.replaceAll("'", "''");
    final script = r'''
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
function Await($WinRtTask, $ResultType) {
  $asTask = $asTaskGeneric.MakeGenericMethod($ResultType)
  $netTask = $asTask.Invoke($null, @($WinRtTask))
  $netTask.Wait(-1) | Out-Null
  $netTask.Result
}
[Windows.Storage.StorageFile,Windows.Storage,ContentType=WindowsRuntime] | Out-Null
[Windows.Graphics.Imaging.BitmapDecoder,Windows.Graphics,ContentType=WindowsRuntime] | Out-Null
[Windows.Media.Ocr.OcrEngine,Windows.Foundation,ContentType=WindowsRuntime] | Out-Null
$file = Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync('__PATH__')) ([Windows.Storage.StorageFile])
$stream = Await ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
$decoder = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
$bitmap = Await ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
$result = Await ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
$w = [double]$bitmap.PixelWidth
$h = [double]$bitmap.PixelHeight
$blocks = @()
foreach ($line in $result.Lines) {
  $minX = 1e9; $minY = 1e9; $maxX = 0; $maxY = 0
  foreach ($word in $line.Words) {
    $r = $word.BoundingRect
    if ($r.X -lt $minX) { $minX = $r.X }
    if ($r.Y -lt $minY) { $minY = $r.Y }
    if (($r.X + $r.Width) -gt $maxX) { $maxX = $r.X + $r.Width }
    if (($r.Y + $r.Height) -gt $maxY) { $maxY = $r.Y + $r.Height }
  }
  if ($w -gt 0 -and $h -gt 0 -and $maxX -gt $minX) {
    $blocks += @{ text = $line.Text; left = ($minX / $w); top = ($minY / $h); right = ($maxX / $w); bottom = ($maxY / $h) }
  }
}
@{ text = $result.Text; blocks = $blocks } | ConvertTo-Json -Depth 4 -Compress
'''.replaceAll('__PATH__', escaped);

    final res = await Process.run('powershell', [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      script,
    ]);
    if (res.exitCode != 0) {
      return const OcrResult(
        fullText: '',
        blocks: [],
        unavailableMessage: 'Windows OCR could not read this image.',
      );
    }

    final decoded = jsonDecode((res.stdout ?? '').toString());
    if (decoded is! Map) {
      return const OcrResult(fullText: '', blocks: [], engine: 'windows-ocr');
    }
    final text = (decoded['text'] as String?) ?? '';
    final rawBlocks = decoded['blocks'];
    final blocks = <OcrTextBlock>[];
    if (rawBlocks is List) {
      for (final entry in rawBlocks) {
        if (entry is! Map) continue;
        final lineText = (entry['text'] as String?)?.trim() ?? '';
        final l = (entry['left'] as num?)?.toDouble() ?? 0;
        final t = (entry['top'] as num?)?.toDouble() ?? 0;
        final r = (entry['right'] as num?)?.toDouble() ?? 0;
        final b = (entry['bottom'] as num?)?.toDouble() ?? 0;
        if (lineText.isNotEmpty) {
          blocks.add(
            OcrTextBlock(
              text: lineText,
              normalizedRect: Rect.fromLTRB(
                l.clamp(0.0, 1.0),
                t.clamp(0.0, 1.0),
                r.clamp(0.0, 1.0),
                b.clamp(0.0, 1.0),
              ),
            ),
          );
        }
      }
    }
    return OcrResult(fullText: text, blocks: blocks, engine: 'windows-ocr');
  }

  static Future<OcrResult> _recognizeOnMacOs(File file) async {
    final swiftCode = '''
import Foundation
import Vision
import AppKit

let url = URL(fileURLWithPath: CommandLine.arguments[1])
guard let image = NSImage(contentsOf: url),
      let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
  print("{\\"text\\":\\"\\",\\"blocks\\":[]}")
  exit(0)
}
let req = VNRecognizeTextRequest()
req.recognitionLevel = .accurate
req.usesLanguageCorrection = true
let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
try handler.perform([req])
var blocks: [[String: Any]] = []
var lines: [String] = []
for obs in req.results ?? [] {
  guard let cand = obs.topCandidates(1).first else { continue }
  lines.append(cand.string)
  let box = obs.boundingBox
  blocks.append([
    "text": cand.string,
    "left": box.minX,
    "top": 1.0 - box.maxY,
    "right": box.maxX,
    "bottom": 1.0 - box.minY
  ])
}
let payload: [String: Any] = ["text": lines.joined(separator: "\\n"), "blocks": blocks]
let data = try JSONSerialization.data(withJSONObject: payload, options: [])
print(String(data: data, encoding: .utf8) ?? "{}")
''';
    try {
      final res = await Process.run('swift', ['-e', swiftCode, file.path]);
      if (res.exitCode == 0) {
        final decoded = jsonDecode((res.stdout ?? '').toString());
        if (decoded is Map) {
          final text = (decoded['text'] as String?) ?? '';
          final rawBlocks = decoded['blocks'];
          final blocks = <OcrTextBlock>[];
          if (rawBlocks is List) {
            for (final entry in rawBlocks) {
              if (entry is! Map) continue;
              final lineText = (entry['text'] as String?)?.trim() ?? '';
              final l = (entry['left'] as num?)?.toDouble() ?? 0;
              final t = (entry['top'] as num?)?.toDouble() ?? 0;
              final r = (entry['right'] as num?)?.toDouble() ?? 0;
              final b = (entry['bottom'] as num?)?.toDouble() ?? 0;
              if (lineText.isNotEmpty) {
                blocks.add(
                  OcrTextBlock(
                    text: lineText,
                    normalizedRect: Rect.fromLTRB(
                      l.clamp(0.0, 1.0),
                      t.clamp(0.0, 1.0),
                      r.clamp(0.0, 1.0),
                      b.clamp(0.0, 1.0),
                    ),
                  ),
                );
              }
            }
          }
          return OcrResult(
            fullText: text,
            blocks: blocks,
            engine: 'apple-vision',
          );
        }
      }
    } catch (_) {}

    return _recognizeWithTesseract(file);
  }

  static Future<Size?> _readImageDimensions(File file) async {
    try {
      final bytes = await file.readAsBytes();
      final decoded = img.decodeImage(bytes);
      if (decoded == null) return null;
      return Size(decoded.width.toDouble(), decoded.height.toDouble());
    } catch (_) {
      return null;
    }
  }
}

class _LineAccum {
  _LineAccum({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  double left;
  double top;
  double right;
  double bottom;
  final List<String> words = [];
}
