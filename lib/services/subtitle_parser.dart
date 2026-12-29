import 'dart:convert';
import 'dart:io';

/// A single timed subtitle line parsed from `.srt` or `.vtt`.
class SubtitleCue {
  const SubtitleCue({
    required this.start,
    required this.end,
    required this.text,
  });

  final Duration start;
  final Duration end;
  final String text;
}

/// Pure-Dart parser for SubRip (`.srt`) and WebVTT (`.vtt`) subtitle files.
class SubtitleParser {
  static const List<String> supportedExtensions = ['.srt', '.vtt'];

  static bool isSubtitleFileName(String name) {
    final lower = name.trim().toLowerCase();
    return supportedExtensions.any(lower.endsWith);
  }

  /// Strips the extension from [name] (lowercased) so sibling subtitles like
  /// `movie.mp4` + `movie.srt` or `movie.en.srt` can be matched automatically.
  static String stemOf(String name) {
    final trimmed = name.trim().toLowerCase();
    final dot = trimmed.lastIndexOf('.');
    return dot > 0 ? trimmed.substring(0, dot) : trimmed;
  }

  static Future<List<SubtitleCue>> parseFile(File file) async {
    final bytes = await file.readAsBytes();
    final raw = utf8.decode(bytes, allowMalformed: true);
    return parse(raw);
  }

  static List<SubtitleCue> parse(String raw) {
    // Strip UTF-8 BOM if present and normalize line endings.
    var content = raw.startsWith('\uFEFF') ? raw.substring(1) : raw;
    content = content.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

    final cues = <SubtitleCue>[];
    final blocks = content.split(RegExp(r'\n{2,}'));
    final timingRe = RegExp(
      r'((?:\d{1,2}:)?\d{2}:\d{2}[.,]\d{3})\s*-->\s*((?:\d{1,2}:)?\d{2}:\d{2}[.,]\d{3})',
    );

    for (final rawBlock in blocks) {
      final lines = rawBlock.split('\n').map((l) => l.trimRight()).toList();
      if (lines.isEmpty) continue;
      final first = lines.first.trim();
      if (first.startsWith('WEBVTT') ||
          first.startsWith('NOTE') ||
          first.startsWith('STYLE') ||
          first.startsWith('REGION')) {
        continue;
      }

      var timingIndex = -1;
      RegExpMatch? match;
      for (var i = 0; i < lines.length && i < 3; i++) {
        final m = timingRe.firstMatch(lines[i]);
        if (m != null) {
          timingIndex = i;
          match = m;
          break;
        }
      }
      if (timingIndex < 0 || match == null) continue;

      final start = _parseTimestamp(match.group(1)!);
      final end = _parseTimestamp(match.group(2)!);
      if (start == null || end == null || end <= start) continue;

      final textLines = lines
          .sublist(timingIndex + 1)
          .map(_stripMarkup)
          .where((l) => l.isNotEmpty)
          .toList();
      if (textLines.isEmpty) continue;

      cues.add(SubtitleCue(
        start: start,
        end: end,
        text: textLines.join('\n'),
      ));
    }

    cues.sort((a, b) => a.start.compareTo(b.start));
    return cues;
  }

  /// Binary-searches [cues] for the active subtitle line at [position].
  static String? cueAt(List<SubtitleCue> cues, Duration position) {
    if (cues.isEmpty) return null;
    var lo = 0;
    var hi = cues.length - 1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      final cue = cues[mid];
      if (position < cue.start) {
        hi = mid - 1;
      } else if (position >= cue.end) {
        lo = mid + 1;
      } else {
        // Collect any overlapping cues nearby.
        final matches = <String>[cue.text];
        for (var i = mid - 1; i >= 0; i--) {
          final prev = cues[i];
          if (position >= prev.start && position < prev.end) {
            matches.insert(0, prev.text);
          } else {
            break;
          }
        }
        for (var i = mid + 1; i < cues.length; i++) {
          final next = cues[i];
          if (position >= next.start && position < next.end) {
            matches.add(next.text);
          } else {
            break;
          }
        }
        return matches.join('\n');
      }
    }
    return null;
  }

  static Duration? _parseTimestamp(String raw) {
    final normalized = raw.trim().replaceAll(',', '.');
    final parts = normalized.split(':');
    if (parts.length != 2 && parts.length != 3) return null;
    try {
      final hours = parts.length == 3 ? int.parse(parts[0]) : 0;
      final minutes = int.parse(parts[parts.length - 2]);
      final secParts = parts.last.split('.');
      final seconds = int.parse(secParts[0]);
      final millis =
          secParts.length > 1 ? int.parse(secParts[1].padRight(3, '0').substring(0, 3)) : 0;
      return Duration(
        hours: hours,
        minutes: minutes,
        seconds: seconds,
        milliseconds: millis,
      );
    } catch (_) {
      return null;
    }
  }

  static String _stripMarkup(String line) {
    // Remove ASS/SSA override tags like {\an8} and HTML/VTT tags like <i>, <c.yellow>.
    var cleaned = line.replaceAll(RegExp(r'\{[^}]*\}'), '');
    cleaned = cleaned.replaceAll(RegExp(r'<[^>]+>'), '');
    return cleaned
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&nbsp;', ' ')
        .trim();
  }
}
