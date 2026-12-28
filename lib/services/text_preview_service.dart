import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

class BinaryPreviewException implements Exception {
  const BinaryPreviewException(this.message);
  final String message;

  @override
  String toString() => message;
}

class TextPreviewResult {
  const TextPreviewResult({
    required this.content,
    required this.lines,
    required this.language,
    required this.totalFileBytes,
    required this.previewBytes,
    required this.truncated,
    required this.truncatedLines,
  });

  final String content;
  final List<String> lines;
  final String language;
  final int totalFileBytes;
  final int previewBytes;
  final bool truncated;
  final bool truncatedLines;
}

/// Read-only text/code preview helper with strict large-file and binary guards.
///
/// - Files <= [maxFullDownloadBytes] (5 MB) are downloaded/cached normally and
///   displayed up to [maxPreviewBytes] (256 KB) / [maxPreviewLines] (2,000 lines).
/// - Files > [maxFullDownloadBytes] (e.g. multi-hundred-MB `.log` files) fetch
///   ONLY the first [maxPreviewBytes] via HTTP `Range` request so previewing
///   never stalls or blows up memory.
class TextPreviewService {
  static const int maxFullDownloadBytes = 5 * 1024 * 1024; // 5 MB
  static const int maxPreviewBytes = 256 * 1024; // 256 KB
  static const int maxPreviewLines = 2000;

  static const Set<String> _supportedExtensions = {
    '.txt', '.log', '.json', '.jsonc', '.yaml', '.yml', '.toml', '.ini',
    '.conf', '.cfg', '.env', '.properties', '.xml', '.svg', '.html', '.htm',
    '.css', '.scss', '.sass', '.less', '.js', '.mjs', '.cjs', '.jsx', '.ts',
    '.tsx', '.dart', '.py', '.pyw', '.go', '.rs', '.java', '.kt', '.kts',
    '.swift', '.c', '.h', '.cpp', '.cc', '.cxx', '.hpp', '.cs', '.rb', '.php',
    '.sh', '.bash', '.zsh', '.fish', '.ps1', '.bat', '.cmd', '.sql', '.graphql',
    '.gql', '.proto', '.gradle', '.cmake', '.tex', '.r', '.lua', '.pl', '.ex',
    '.exs', '.erl', '.clj', '.hs', '.scala', '.vue', '.svelte', '.astro',
    '.patch', '.diff', '.gitignore', '.gitattributes', '.editorconfig',
  };

  static const Set<String> _supportedBasenames = {
    'makefile', 'dockerfile', 'jenkinsfile', 'vagrantfile', 'gemfile',
    'rakefile', 'podfile', 'readme', 'license', 'changelog', 'contributing',
    'authors', 'notice', 'cmakelists.txt', '.gitignore', '.env',
  };

  static bool isTextOrCode({String? mimeType, required String fileName}) {
    final lowerName = fileName.toLowerCase();
    final lowerMime = (mimeType ?? '').toLowerCase();

    // Dedicated editors/previews handle these separately.
    if (lowerName.endsWith('.md') ||
        lowerName.endsWith('.markdown') ||
        lowerName.endsWith('.mdown') ||
        lowerName.endsWith('.csv') ||
        lowerName.endsWith('.tsv') ||
        lowerMime == 'text/markdown' ||
        lowerMime == 'text/csv' ||
        lowerMime == 'text/tab-separated-values') {
      return false;
    }

    final base = p.basename(lowerName);
    if (_supportedBasenames.contains(base)) return true;

    final ext = p.extension(lowerName);
    if (_supportedExtensions.contains(ext)) return true;

    if (lowerMime.startsWith('text/') ||
        lowerMime == 'application/json' ||
        lowerMime == 'application/xml' ||
        lowerMime == 'application/javascript' ||
        lowerMime == 'application/x-yaml' ||
        lowerMime == 'application/x-sh' ||
        lowerMime == 'application/sql' ||
        lowerMime == 'image/svg+xml') {
      return true;
    }

    return false;
  }

  static String detectLanguage(String fileName) {
    final lower = p.basename(fileName).toLowerCase();
    if (lower == 'dockerfile') return 'dockerfile';
    if (lower == 'makefile') return 'makefile';
    final ext = p.extension(lower);
    return switch (ext) {
      '.dart' => 'dart',
      '.py' || '.pyw' => 'python',
      '.js' || '.mjs' || '.cjs' || '.jsx' => 'javascript',
      '.ts' || '.tsx' => 'typescript',
      '.json' || '.jsonc' => 'json',
      '.yaml' || '.yml' => 'yaml',
      '.toml' || '.ini' || '.conf' || '.cfg' || '.env' || '.properties' => 'config',
      '.xml' || '.svg' || '.html' || '.htm' || '.vue' || '.svelte' => 'markup',
      '.css' || '.scss' || '.sass' || '.less' => 'css',
      '.sql' => 'sql',
      '.sh' || '.bash' || '.zsh' || '.fish' => 'shell',
      '.go' => 'go',
      '.rs' => 'rust',
      '.java' || '.kt' || '.kts' || '.scala' => 'java',
      '.c' || '.h' || '.cpp' || '.cc' || '.cxx' || '.hpp' || '.cs' => 'c',
      '.log' => 'log',
      _ => 'plain',
    };
  }

  static bool looksBinary(List<int> bytes) {
    final sampleLen = min(bytes.length, 8192);
    if (sampleLen == 0) return false;
    var suspicious = 0;
    for (var i = 0; i < sampleLen; i++) {
      final b = bytes[i];
      if (b == 0) return true;
      if (b < 0x09 || (b > 0x0D && b < 0x20)) {
        suspicious++;
      }
    }
    return suspicious > sampleLen * 0.1;
  }

  static TextPreviewResult decodePreviewBytes({
    required List<int> bytes,
    required String fileName,
    required int totalFileBytes,
    bool forceTruncated = false,
  }) {
    if (looksBinary(bytes)) {
      throw const BinaryPreviewException(
        'This file appears to contain binary data and cannot be previewed as text. '
        'Save it to your device to open it.',
      );
    }

    final limited = bytes.length > maxPreviewBytes
        ? bytes.sublist(0, maxPreviewBytes)
        : bytes;
    var text = utf8.decode(limited, allowMalformed: true);
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    }
    text = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

    final allLines = text.split('\n');
    final truncatedLines = allLines.length > maxPreviewLines;
    final lines = truncatedLines
        ? allLines.sublist(0, maxPreviewLines)
        : allLines;

    return TextPreviewResult(
      content: lines.join('\n'),
      lines: lines,
      language: detectLanguage(fileName),
      totalFileBytes: totalFileBytes,
      previewBytes: limited.length,
      truncated: forceTruncated ||
          bytes.length > maxPreviewBytes ||
          totalFileBytes > maxPreviewBytes ||
          truncatedLines,
      truncatedLines: truncatedLines,
    );
  }

  /// Reads at most [maxPreviewBytes] from a local file without loading the
  /// entire file into memory.
  static Future<TextPreviewResult> loadFromFile(
    File file, {
    required String fileName,
    int? totalFileBytes,
  }) async {
    final diskSize = await file.length();
    final effectiveTotal = totalFileBytes != null && totalFileBytes > diskSize
        ? totalFileBytes
        : diskSize;
    final readLen = min(diskSize, maxPreviewBytes + 1);
    final builder = <int>[];
    await for (final chunk in file.openRead(0, readLen)) {
      builder.addAll(chunk);
    }
    return decodePreviewBytes(
      bytes: builder,
      fileName: fileName,
      totalFileBytes: effectiveTotal,
      forceTruncated: diskSize > maxPreviewBytes,
    );
  }

  /// Fetches ONLY the first [maxPreviewBytes] over loopback HTTP `Range`
  /// from `MediaStreamServer` (supports both unencrypted and encrypted files).
  static Future<TextPreviewResult> loadFromStreamUri(
    Uri uri, {
    required String fileName,
    required int totalFileBytes,
  }) async {
    final client = HttpClient();
    try {
      final endByte = max(0, min(totalFileBytes, maxPreviewBytes) - 1);
      final req = await client.getUrl(uri);
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-$endByte');
      final res = await req.close();
      if (res.statusCode != HttpStatus.partialContent &&
          res.statusCode != HttpStatus.ok) {
        throw HttpException('Preview stream returned HTTP ${res.statusCode}.');
      }
      final collected = <int>[];
      await for (final chunk in res) {
        collected.addAll(chunk);
        if (collected.length > maxPreviewBytes) break;
      }
      return decodePreviewBytes(
        bytes: collected,
        fileName: fileName,
        totalFileBytes: totalFileBytes,
        forceTruncated: totalFileBytes > maxPreviewBytes,
      );
    } finally {
      client.close(force: true);
    }
  }
}
