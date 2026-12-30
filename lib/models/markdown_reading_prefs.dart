import 'dart:convert';

import 'package:flutter/material.dart';

/// Font family presets for Markdown viewing and editing.
/// Each preset uses cross-platform [fallback] stacks so text renders cleanly
/// offline on Linux, Windows, macOS, Android, and iOS.
enum MarkdownFontFamily {
  sans(
    label: 'Sans',
    description: 'Clean everyday reading',
    primaryFamily: null,
    fallbacks: ['Inter', 'Segoe UI', 'SF Pro Text', 'Noto Sans', 'Roboto'],
  ),
  serif(
    label: 'Serif',
    description: 'Book-style long-form reading',
    primaryFamily: 'Georgia',
    fallbacks: [
      'Charter',
      'Palatino',
      'Liberation Serif',
      'DejaVu Serif',
      'Noto Serif',
      'Times New Roman',
      'serif',
    ],
  ),
  mono(
    label: 'Mono',
    description: 'Fixed-width notes & code',
    primaryFamily: 'JetBrains Mono',
    fallbacks: [
      'Fira Code',
      'SF Mono',
      'Menlo',
      'Cascadia Mono',
      'Consolas',
      'Liberation Mono',
      'DejaVu Sans Mono',
      'monospace',
    ],
  );

  const MarkdownFontFamily({
    required this.label,
    required this.description,
    required this.primaryFamily,
    required this.fallbacks,
  });

  final String label;
  final String description;
  final String? primaryFamily;
  final List<String> fallbacks;

  static MarkdownFontFamily fromName(String? raw) {
    for (final value in MarkdownFontFamily.values) {
      if (value.name == raw) return value;
    }
    return MarkdownFontFamily.sans;
  }
}

/// Low-glare surface themes tailored for comfortable reading.
enum MarkdownSurfaceTheme {
  auto(label: 'Auto', swatch: null),
  paper(label: 'Paper', swatch: Color(0xFFFBF7EE)),
  sepia(label: 'Sepia', swatch: Color(0xFFF2E6CE)),
  slate(label: 'Slate', swatch: Color(0xFF1D232C)),
  night(label: 'Night', swatch: Color(0xFF0E1218));

  const MarkdownSurfaceTheme({required this.label, required this.swatch});

  final String label;
  final Color? swatch;

  static MarkdownSurfaceTheme fromName(String? raw) {
    for (final value in MarkdownSurfaceTheme.values) {
      if (value.name == raw) return value;
    }
    return MarkdownSurfaceTheme.auto;
  }
}

/// Subtle procedural background textures that reduce stark flat glare
/// and add comfortable visual structure while reading or writing.
enum MarkdownPaperTexture {
  smooth(label: 'Smooth', icon: Icons.crop_square_rounded),
  grain(label: 'Paper grain', icon: Icons.grain_rounded),
  dots(label: 'Dot grid', icon: Icons.grid_4x4_rounded),
  ruled(label: 'Ruled lines', icon: Icons.dehaze_rounded);

  const MarkdownPaperTexture({required this.label, required this.icon});

  final String label;
  final IconData icon;

  static MarkdownPaperTexture fromName(String? raw) {
    for (final value in MarkdownPaperTexture.values) {
      if (value.name == raw) return value;
    }
    return MarkdownPaperTexture.smooth;
  }
}

/// Optimal measure presets keeping line lengths easy to track on wide screens.
enum MarkdownReadingWidth {
  narrow(label: 'Narrow', maxWidth: 620),
  comfortable(label: 'Comfort', maxWidth: 760),
  wide(label: 'Wide', maxWidth: 980),
  full(label: 'Full', maxWidth: null);

  const MarkdownReadingWidth({required this.label, required this.maxWidth});

  final String label;
  final double? maxWidth;

  static MarkdownReadingWidth fromName(String? raw) {
    for (final value in MarkdownReadingWidth.values) {
      if (value.name == raw) return value;
    }
    return MarkdownReadingWidth.comfortable;
  }
}

/// Resolved color palette for a [MarkdownSurfaceTheme] given the active app [ThemeData].
@immutable
class MarkdownSurfacePalette {
  const MarkdownSurfacePalette({
    required this.isDark,
    required this.background,
    required this.toolbarBackground,
    required this.ink,
    required this.mutedInk,
    required this.accent,
    required this.syntaxMarker,
    required this.codeBackground,
    required this.codeBorder,
    required this.codeInk,
    required this.quoteBackground,
    required this.quoteBorder,
    required this.tableHeaderBackground,
    required this.border,
    required this.linkColor,
    required this.selectionColor,
    required this.textureColor,
  });

  final bool isDark;
  final Color background;
  final Color toolbarBackground;
  final Color ink;
  final Color mutedInk;
  final Color accent;
  final Color syntaxMarker;
  final Color codeBackground;
  final Color codeBorder;
  final Color codeInk;
  final Color quoteBackground;
  final Color quoteBorder;
  final Color tableHeaderBackground;
  final Color border;
  final Color linkColor;
  final Color selectionColor;
  final Color textureColor;

  static MarkdownSurfacePalette resolve(
    MarkdownSurfaceTheme surface,
    ThemeData theme,
  ) {
    switch (surface) {
      case MarkdownSurfaceTheme.paper:
        return const MarkdownSurfacePalette(
          isDark: false,
          background: Color(0xFFFBF7EE),
          toolbarBackground: Color(0xFFF3ECE0),
          ink: Color(0xFF28231D),
          mutedInk: Color(0xFF6B6156),
          accent: Color(0xFFB55320),
          syntaxMarker: Color(0xFF9A8B7A),
          codeBackground: Color(0xFFF1EADF),
          codeBorder: Color(0xFFDFD5C5),
          codeInk: Color(0xFF2F2821),
          quoteBackground: Color(0xFFF2EADF),
          quoteBorder: Color(0xFFB55320),
          tableHeaderBackground: Color(0xFFEDE4D5),
          border: Color(0xFFDCD2C2),
          linkColor: Color(0xFF1A5FB4),
          selectionColor: Color(0x44B55320),
          textureColor: Color(0xFF8B7963),
        );
      case MarkdownSurfaceTheme.sepia:
        return const MarkdownSurfacePalette(
          isDark: false,
          background: Color(0xFFF2E6CE),
          toolbarBackground: Color(0xFFE8D9BD),
          ink: Color(0xFF3A2E20),
          mutedInk: Color(0xFF72604A),
          accent: Color(0xFF9B4B1C),
          syntaxMarker: Color(0xFF947D61),
          codeBackground: Color(0xFFE8DAC0),
          codeBorder: Color(0xFFD2C0A0),
          codeInk: Color(0xFF33281C),
          quoteBackground: Color(0xFFE7D7BA),
          quoteBorder: Color(0xFF9B4B1C),
          tableHeaderBackground: Color(0xFFE2D1B2),
          border: Color(0xFFCEBB9B),
          linkColor: Color(0xFF18538F),
          selectionColor: Color(0x409B4B1C),
          textureColor: Color(0xFF7E6547),
        );
      case MarkdownSurfaceTheme.slate:
        return const MarkdownSurfacePalette(
          isDark: true,
          background: Color(0xFF1D232C),
          toolbarBackground: Color(0xFF232A35),
          ink: Color(0xFFE1E6EE),
          mutedInk: Color(0xFF98A3B5),
          accent: Color(0xFF7AB3FF),
          syntaxMarker: Color(0xFF6B788C),
          codeBackground: Color(0xFF141920),
          codeBorder: Color(0xFF2D3644),
          codeInk: Color(0xFFDCE3EE),
          quoteBackground: Color(0xFF232B37),
          quoteBorder: Color(0xFF7AB3FF),
          tableHeaderBackground: Color(0xFF262E3A),
          border: Color(0xFF303A4A),
          linkColor: Color(0xFF82B8FF),
          selectionColor: Color(0x447AB3FF),
          textureColor: Color(0xFFB8C4D8),
        );
      case MarkdownSurfaceTheme.night:
        return const MarkdownSurfacePalette(
          isDark: true,
          background: Color(0xFF0E1218),
          toolbarBackground: Color(0xFF141A23),
          ink: Color(0xFFDCDFE6),
          mutedInk: Color(0xFF8D96A6),
          accent: Color(0xFFEDA169),
          syntaxMarker: Color(0xFF606A7B),
          codeBackground: Color(0xFF090C10),
          codeBorder: Color(0xFF222936),
          codeInk: Color(0xFFDDE3EC),
          quoteBackground: Color(0xFF151B24),
          quoteBorder: Color(0xFFEDA169),
          tableHeaderBackground: Color(0xFF171E29),
          border: Color(0xFF252D3C),
          linkColor: Color(0xFF78B7FF),
          selectionColor: Color(0x40EDA169),
          textureColor: Color(0xFF98A6BD),
        );
      case MarkdownSurfaceTheme.auto:
        final isDark = theme.brightness == Brightness.dark;
        final scheme = theme.colorScheme;
        final accent = scheme.primary;
        return MarkdownSurfacePalette(
          isDark: isDark,
          background: isDark ? const Color(0xFF10151E) : const Color(0xFFFCFDFE),
          toolbarBackground: scheme.surface,
          ink: isDark ? const Color(0xFFE7ECF4) : const Color(0xFF1F2630),
          mutedInk: (isDark ? const Color(0xFFE7ECF4) : const Color(0xFF1F2630))
              .withValues(alpha: 0.64),
          accent: accent,
          syntaxMarker: (isDark
                  ? const Color(0xFF9BA7BA)
                  : const Color(0xFF7D8898))
              .withValues(alpha: 0.85),
          codeBackground: isDark
              ? const Color(0xFF0A0E14)
              : const Color(0xFFF3F6FA),
          codeBorder: isDark
              ? const Color(0xFF263042)
              : const Color(0xFFDCE2EC),
          codeInk: isDark ? const Color(0xFFE6EDF3) : const Color(0xFF24292F),
          quoteBackground: accent.withValues(alpha: isDark ? 0.08 : 0.06),
          quoteBorder: accent,
          tableHeaderBackground: isDark
              ? const Color(0xFF192130)
              : const Color(0xFFEDF1F7),
          border: isDark ? const Color(0xFF263042) : const Color(0xFFDCE2EC),
          linkColor: isDark ? const Color(0xFF79B8FF) : const Color(0xFF1F6FEB),
          selectionColor: accent.withValues(alpha: 0.28),
          textureColor: isDark
              ? const Color(0xFFB4C0D4)
              : const Color(0xFF6B778C),
        );
    }
  }
}

/// Persisted typography, surface, texture, and layout settings for the
/// Markdown viewer and editor.
@immutable
class MarkdownReadingPrefs {
  const MarkdownReadingPrefs({
    this.fontFamily = MarkdownFontFamily.sans,
    this.surfaceTheme = MarkdownSurfaceTheme.auto,
    this.paperTexture = MarkdownPaperTexture.smooth,
    this.fontSize = defaultFontSize,
    this.lineHeight = defaultLineHeight,
    this.letterSpacing = defaultLetterSpacing,
    this.readingWidth = MarkdownReadingWidth.comfortable,
  });

  static const double minFontSize = 13.0;
  static const double maxFontSize = 24.0;
  static const double defaultFontSize = 16.0;
  static const double minLineHeight = 1.35;
  static const double maxLineHeight = 2.15;
  static const double defaultLineHeight = 1.65;
  static const double minLetterSpacing = 0.0;
  static const double maxLetterSpacing = 1.2;
  static const double defaultLetterSpacing = 0.0;

  final MarkdownFontFamily fontFamily;
  final MarkdownSurfaceTheme surfaceTheme;
  final MarkdownPaperTexture paperTexture;
  final double fontSize;
  final double lineHeight;
  final double letterSpacing;
  final MarkdownReadingWidth readingWidth;

  TextStyle applyTypography({
    required Color color,
    FontWeight? fontWeight,
    FontStyle? fontStyle,
    double scale = 1.0,
    double? heightOverride,
    TextDecoration? decoration,
    Color? backgroundColor,
  }) {
    return TextStyle(
      fontFamily: fontFamily.primaryFamily,
      fontFamilyFallback: fontFamily.fallbacks,
      fontSize: fontSize * scale,
      height: heightOverride ?? lineHeight,
      letterSpacing: letterSpacing,
      color: color,
      fontWeight: fontWeight,
      fontStyle: fontStyle,
      decoration: decoration,
      backgroundColor: backgroundColor,
    );
  }

  TextStyle codeTextStyle({
    required Color color,
    double scale = 0.9,
    double? heightOverride,
    Color? backgroundColor,
  }) {
    return TextStyle(
      fontFamily: MarkdownFontFamily.mono.primaryFamily,
      fontFamilyFallback: MarkdownFontFamily.mono.fallbacks,
      fontSize: fontSize * scale,
      height: heightOverride ?? (lineHeight - 0.05).clamp(1.3, 2.1),
      color: color,
      backgroundColor: backgroundColor,
    );
  }

  MarkdownReadingPrefs copyWith({
    MarkdownFontFamily? fontFamily,
    MarkdownSurfaceTheme? surfaceTheme,
    MarkdownPaperTexture? paperTexture,
    double? fontSize,
    double? lineHeight,
    double? letterSpacing,
    MarkdownReadingWidth? readingWidth,
  }) {
    return MarkdownReadingPrefs(
      fontFamily: fontFamily ?? this.fontFamily,
      surfaceTheme: surfaceTheme ?? this.surfaceTheme,
      paperTexture: paperTexture ?? this.paperTexture,
      fontSize: (fontSize ?? this.fontSize).clamp(minFontSize, maxFontSize),
      lineHeight: (lineHeight ?? this.lineHeight).clamp(
        minLineHeight,
        maxLineHeight,
      ),
      letterSpacing: (letterSpacing ?? this.letterSpacing).clamp(
        minLetterSpacing,
        maxLetterSpacing,
      ),
      readingWidth: readingWidth ?? this.readingWidth,
    );
  }

  Map<String, dynamic> toJson() => {
    'fontFamily': fontFamily.name,
    'surfaceTheme': surfaceTheme.name,
    'paperTexture': paperTexture.name,
    'fontSize': fontSize,
    'lineHeight': lineHeight,
    'letterSpacing': letterSpacing,
    'readingWidth': readingWidth.name,
  };

  String encode() => jsonEncode(toJson());

  static MarkdownReadingPrefs fromJson(Map<String, dynamic> map) {
    double readDouble(Object? raw, double fallback, double min, double max) {
      final value = raw is num ? raw.toDouble() : double.tryParse('$raw');
      if (value == null || !value.isFinite) return fallback;
      return value.clamp(min, max);
    }

    return MarkdownReadingPrefs(
      fontFamily: MarkdownFontFamily.fromName(map['fontFamily'] as String?),
      surfaceTheme: MarkdownSurfaceTheme.fromName(
        map['surfaceTheme'] as String?,
      ),
      paperTexture: MarkdownPaperTexture.fromName(
        map['paperTexture'] as String?,
      ),
      fontSize: readDouble(
        map['fontSize'],
        defaultFontSize,
        minFontSize,
        maxFontSize,
      ),
      lineHeight: readDouble(
        map['lineHeight'],
        defaultLineHeight,
        minLineHeight,
        maxLineHeight,
      ),
      letterSpacing: readDouble(
        map['letterSpacing'],
        defaultLetterSpacing,
        minLetterSpacing,
        maxLetterSpacing,
      ),
      readingWidth: MarkdownReadingWidth.fromName(
        map['readingWidth'] as String?,
      ),
    );
  }

  static MarkdownReadingPrefs decode(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const MarkdownReadingPrefs();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return fromJson(decoded);
      }
      if (decoded is Map) {
        return fromJson(
          decoded.map((key, value) => MapEntry('$key', value)),
        );
      }
    } catch (_) {}
    return const MarkdownReadingPrefs();
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MarkdownReadingPrefs &&
        other.fontFamily == fontFamily &&
        other.surfaceTheme == surfaceTheme &&
        other.paperTexture == paperTexture &&
        other.fontSize == fontSize &&
        other.lineHeight == lineHeight &&
        other.letterSpacing == letterSpacing &&
        other.readingWidth == readingWidth;
  }

  @override
  int get hashCode => Object.hash(
    fontFamily,
    surfaceTheme,
    paperTexture,
    fontSize,
    lineHeight,
    letterSpacing,
    readingWidth,
  );
}
