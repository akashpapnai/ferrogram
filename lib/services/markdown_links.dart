import '../models/drive_item.dart';

/// Parsed Obsidian-style `[[Target|Alias]]` or `![[Image.png]]` reference.
class ParsedWikiLink {
  const ParsedWikiLink({
    required this.raw,
    required this.target,
    required this.displayLabel,
    required this.isEmbed,
    this.heading,
  });

  final String raw;
  final String target;
  final String displayLabel;
  final bool isEmbed;
  final String? heading;

  String get baseName {
    final normalized = target.replaceAll('\\', '/');
    final slash = normalized.lastIndexOf('/');
    return (slash >= 0 ? normalized.substring(slash + 1) : normalized).trim();
  }
}

class MarkdownLinks {
  static final RegExp wikiLinkPattern = RegExp(r'(!?)\[\[([^\[\]\n]+)\]\]');

  static ParsedWikiLink? parseInner(String inner, {bool isEmbed = false}) {
    final trimmed = inner.trim();
    if (trimmed.isEmpty) return null;
    final pipeIdx = trimmed.indexOf('|');
    final targetWithHeading =
        (pipeIdx >= 0 ? trimmed.substring(0, pipeIdx) : trimmed).trim();
    final alias = pipeIdx >= 0 ? trimmed.substring(pipeIdx + 1).trim() : '';

    final hashIdx = targetWithHeading.indexOf('#');
    final target = (hashIdx >= 0
            ? targetWithHeading.substring(0, hashIdx)
            : targetWithHeading)
        .trim();
    final heading = hashIdx >= 0
        ? targetWithHeading.substring(hashIdx + 1).trim()
        : null;
    if (target.isEmpty) return null;

    final label = alias.isNotEmpty
        ? alias
        : (heading != null && heading.isNotEmpty ? '$target › $heading' : target);
    return ParsedWikiLink(
      raw: inner,
      target: target,
      displayLabel: label,
      isEmbed: isEmbed,
      heading: (heading != null && heading.isNotEmpty) ? heading : null,
    );
  }

  /// Extracts all outgoing `[[wikilink]]` references (excluding image embeds).
  static List<ParsedWikiLink> extractOutgoingLinks(String markdown) {
    final seen = <String>{};
    final out = <ParsedWikiLink>[];
    for (final m in wikiLinkPattern.allMatches(markdown)) {
      final isEmbed = m.group(1) == '!';
      if (isEmbed) continue;
      final parsed = parseInner(m.group(2) ?? '', isEmbed: false);
      if (parsed == null) continue;
      if (seen.add(parsed.target.toLowerCase())) {
        out.add(parsed);
      }
    }
    return out;
  }

  static String stemOfNote(String name) {
    final trimmed = name.trim();
    final lower = trimmed.toLowerCase();
    for (final ext in const ['.markdown', '.mdown', '.md']) {
      if (lower.endsWith(ext) && trimmed.length > ext.length) {
        return trimmed.substring(0, trimmed.length - ext.length);
      }
    }
    return trimmed;
  }

  /// Resolves a wikilink target against all active Markdown notes in the Drive.
  /// Prefers notes inside [currentParentId] when multiple notes share a name.
  static DriveItem? resolveNote(
    String target,
    List<DriveItem> notes, {
    String? currentParentId,
  }) {
    final clean = target.replaceAll('\\', '/').trim();
    if (clean.isEmpty) return null;
    final slash = clean.lastIndexOf('/');
    final base = (slash >= 0 ? clean.substring(slash + 1) : clean).trim();
    final baseLower = base.toLowerCase();
    final baseStemLower = stemOfNote(base).toLowerCase();

    DriveItem? exactInFolder;
    DriveItem? exactAnywhere;
    DriveItem? stemInFolder;
    DriveItem? stemAnywhere;

    for (final note in notes) {
      final nameLower = note.name.toLowerCase();
      final noteStemLower = stemOfNote(note.name).toLowerCase();
      final sameFolder = note.parentId == currentParentId;

      if (nameLower == baseLower) {
        if (sameFolder) {
          exactInFolder ??= note;
        } else {
          exactAnywhere ??= note;
        }
      } else if (noteStemLower == baseStemLower) {
        if (sameFolder) {
          stemInFolder ??= note;
        } else {
          stemAnywhere ??= note;
        }
      }
    }

    return exactInFolder ?? stemInFolder ?? exactAnywhere ?? stemAnywhere;
  }

  static String normalizeNewNoteName(String rawTarget) {
    final base = rawTarget.replaceAll('\\', '/').split('/').last.trim();
    final sanitized = base.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
    if (sanitized.isEmpty) return 'Untitled.md';
    final lower = sanitized.toLowerCase();
    if (lower.endsWith('.md') ||
        lower.endsWith('.markdown') ||
        lower.endsWith('.mdown')) {
      return sanitized;
    }
    return '$sanitized.md';
  }
}
