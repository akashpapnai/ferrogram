import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';

import '../models/markdown_reading_prefs.dart';

/// Paints a calm reading surface with an optional subtle procedural texture
/// (`grain`, `dots`, or `ruled`) that adds warmth without lowering contrast.
class MarkdownPaperBackground extends StatelessWidget {
  const MarkdownPaperBackground({
    super.key,
    required this.palette,
    required this.texture,
    required this.child,
    this.lineHeightPx = 26.4,
  });

  final MarkdownSurfacePalette palette;
  final MarkdownPaperTexture texture;
  final double lineHeightPx;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: palette.background,
      child: texture == MarkdownPaperTexture.smooth
          ? child
          : CustomPaint(
              painter: _PaperTexturePainter(
                texture: texture,
                color: palette.textureColor,
                isDark: palette.isDark,
                lineHeightPx: lineHeightPx,
              ),
              child: child,
            ),
    );
  }
}

class _PaperTexturePainter extends CustomPainter {
  const _PaperTexturePainter({
    required this.texture,
    required this.color,
    required this.isDark,
    required this.lineHeightPx,
  });

  final MarkdownPaperTexture texture;
  final Color color;
  final bool isDark;
  final double lineHeightPx;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    switch (texture) {
      case MarkdownPaperTexture.smooth:
        return;
      case MarkdownPaperTexture.grain:
        _paintGrain(canvas, size);
      case MarkdownPaperTexture.dots:
        _paintDots(canvas, size);
      case MarkdownPaperTexture.ruled:
        _paintRuled(canvas, size);
    }
  }

  void _paintGrain(Canvas canvas, Size size) {
    // Deterministic tiled speckle + subtle fibers so scrolling and typing
    // never flicker and painting remains fast on large windows.
    const tileSize = 180.0;
    final rng = Random(42017);
    final specks = <Offset>[];
    final altSpecks = <Offset>[];
    final fibers = <(Offset, Offset)>[];

    for (var i = 0; i < 160; i++) {
      final point = Offset(
        rng.nextDouble() * tileSize,
        rng.nextDouble() * tileSize,
      );
      if (i.isEven) {
        specks.add(point);
      } else {
        altSpecks.add(point);
      }
    }
    for (var i = 0; i < 18; i++) {
      final start = Offset(
        rng.nextDouble() * tileSize,
        rng.nextDouble() * tileSize,
      );
      final angle = rng.nextDouble() * pi;
      final len = 6 + rng.nextDouble() * 14;
      fibers.add((start, start + Offset(cos(angle) * len, sin(angle) * len)));
    }

    final speckPaint = Paint()
      ..color = color.withValues(alpha: isDark ? 0.055 : 0.06)
      ..strokeWidth = 1.1
      ..strokeCap = StrokeCap.round;
    final altPaint = Paint()
      ..color = (isDark ? Colors.white : Colors.black).withValues(
        alpha: isDark ? 0.018 : 0.02,
      )
      ..strokeWidth = 0.9
      ..strokeCap = StrokeCap.round;
    final fiberPaint = Paint()
      ..color = color.withValues(alpha: isDark ? 0.032 : 0.038)
      ..strokeWidth = 0.7;

    for (var y = 0.0; y < size.height; y += tileSize) {
      for (var x = 0.0; x < size.width; x += tileSize) {
        canvas.save();
        canvas.translate(x, y);
        for (final pt in specks) {
          canvas.drawCircle(pt, 0.7, speckPaint);
        }
        for (final pt in altSpecks) {
          canvas.drawCircle(pt, 0.55, altPaint);
        }
        for (final (a, b) in fibers) {
          canvas.drawLine(a, b, fiberPaint);
        }
        canvas.restore();
      }
    }
  }

  void _paintDots(Canvas canvas, Size size) {
    const spacing = 24.0;
    final paint = Paint()
      ..color = color.withValues(alpha: isDark ? 0.12 : 0.18);
    for (var y = 16.0; y < size.height; y += spacing) {
      for (var x = 16.0; x < size.width; x += spacing) {
        canvas.drawCircle(Offset(x, y), 0.95, paint);
      }
    }
  }

  void _paintRuled(Canvas canvas, Size size) {
    final step = lineHeightPx.clamp(20.0, 48.0);
    final paint = Paint()
      ..color = color.withValues(alpha: isDark ? 0.085 : 0.13)
      ..strokeWidth = 1.0;
    for (var y = step + 10; y < size.height; y += step) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(_PaperTexturePainter oldDelegate) {
    return oldDelegate.texture != texture ||
        oldDelegate.color != color ||
        oldDelegate.isDark != isDark ||
        oldDelegate.lineHeightPx != lineHeightPx;
  }
}

/// Shows a live-updating Reading Style sheet so users can tune font, paper tone,
/// texture, font size, line height, letter spacing, and reading width while
/// watching the document update underneath.
Future<void> showMarkdownReadingSheet({
  required BuildContext context,
  required MarkdownReadingPrefs initialPrefs,
  required ValueChanged<MarkdownReadingPrefs> onChanged,
  required VoidCallback onOpenShortcuts,
}) {
  return showModalBottomSheet<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.22),
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetCtx) {
      var prefs = initialPrefs;
      return StatefulBuilder(
        builder: (ctx, setSheetState) {
          void update(MarkdownReadingPrefs next) {
            if (next == prefs) return;
            setSheetState(() => prefs = next);
            onChanged(next);
          }

          final theme = Theme.of(ctx);
          final accent = theme.colorScheme.primary;
          final muted = theme.colorScheme.onSurface.withValues(alpha: 0.65);

          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.84,
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.auto_stories_outlined, color: accent, size: 22),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Reading & Typography',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () {
                            Navigator.of(sheetCtx).pop();
                            onOpenShortcuts();
                          },
                          icon: const Icon(Icons.keyboard_rounded, size: 18),
                          label: const Text('Shortcuts'),
                        ),
                        IconButton(
                          tooltip: 'Reset to defaults',
                          icon: const Icon(Icons.restart_alt_rounded, size: 20),
                          onPressed: () => update(const MarkdownReadingPrefs()),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    _sectionLabel('Font', muted),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        for (final family in MarkdownFontFamily.values) ...[
                          Expanded(
                            child: _FontCard(
                              family: family,
                              selected: prefs.fontFamily == family,
                              onTap: () =>
                                  update(prefs.copyWith(fontFamily: family)),
                            ),
                          ),
                          if (family != MarkdownFontFamily.values.last)
                            const SizedBox(width: 8),
                        ],
                      ],
                    ),
                    const SizedBox(height: 12),
                    _sectionLabel('Paper tone', muted),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        for (final surface in MarkdownSurfaceTheme.values)
                          _SurfaceChip(
                            surface: surface,
                            selected: prefs.surfaceTheme == surface,
                            onTap: () =>
                                update(prefs.copyWith(surfaceTheme: surface)),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    _sectionLabel('Texture', muted),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        for (final tex in MarkdownPaperTexture.values)
                          ChoiceChip(
                            visualDensity: VisualDensity.compact,
                            avatar: Icon(tex.icon, size: 16),
                            label: Text(tex.label),
                            selected: prefs.paperTexture == tex,
                            onSelected: (_) =>
                                update(prefs.copyWith(paperTexture: tex)),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    _SliderRow(
                      label: 'Text size',
                      valueLabel: '${prefs.fontSize.round()} px',
                      value: prefs.fontSize,
                      min: MarkdownReadingPrefs.minFontSize,
                      max: MarkdownReadingPrefs.maxFontSize,
                      divisions: 11,
                      leadingIcon: Icons.text_decrease_rounded,
                      trailingIcon: Icons.text_increase_rounded,
                      onStep: (delta) => update(
                        prefs.copyWith(fontSize: prefs.fontSize + delta),
                      ),
                      onChanged: (v) => update(prefs.copyWith(fontSize: v)),
                    ),
                    _SliderRow(
                      label: 'Line spacing',
                      valueLabel: prefs.lineHeight.toStringAsFixed(2),
                      value: prefs.lineHeight,
                      min: MarkdownReadingPrefs.minLineHeight,
                      max: MarkdownReadingPrefs.maxLineHeight,
                      divisions: 8,
                      leadingIcon: Icons.format_line_spacing_rounded,
                      trailingIcon: Icons.height_rounded,
                      onStep: (delta) => update(
                        prefs.copyWith(
                          lineHeight: prefs.lineHeight + (delta * 0.1),
                        ),
                      ),
                      onChanged: (v) => update(prefs.copyWith(lineHeight: v)),
                    ),
                    _SliderRow(
                      label: 'Letter spacing',
                      valueLabel: prefs.letterSpacing.toStringAsFixed(1),
                      value: prefs.letterSpacing,
                      min: MarkdownReadingPrefs.minLetterSpacing,
                      max: MarkdownReadingPrefs.maxLetterSpacing,
                      divisions: 12,
                      leadingIcon: Icons.space_bar_rounded,
                      trailingIcon: Icons.format_textdirection_l_to_r_rounded,
                      onStep: (delta) => update(
                        prefs.copyWith(
                          letterSpacing: prefs.letterSpacing + (delta * 0.1),
                        ),
                      ),
                      onChanged: (v) =>
                          update(prefs.copyWith(letterSpacing: v)),
                    ),
                    const SizedBox(height: 8),
                    _sectionLabel('Reading width', muted),
                    const SizedBox(height: 6),
                    SegmentedButton<MarkdownReadingWidth>(
                      showSelectedIcon: false,
                      style: const ButtonStyle(
                        visualDensity: VisualDensity.compact,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      segments: [
                        for (final width in MarkdownReadingWidth.values)
                          ButtonSegment(
                            value: width,
                            label: Text(width.label),
                          ),
                      ],
                      selected: {prefs.readingWidth},
                      onSelectionChanged: (sel) {
                        if (sel.isNotEmpty) {
                          update(prefs.copyWith(readingWidth: sel.first));
                        }
                      },
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
    },
  );
}

Widget _sectionLabel(String label, Color color) {
  return Text(
    label.toUpperCase(),
    style: TextStyle(
      fontSize: 11.5,
      fontWeight: FontWeight.w700,
      letterSpacing: 0.7,
      color: color,
    ),
  );
}

class _FontCard extends StatelessWidget {
  const _FontCard({
    required this.family,
    required this.selected,
    required this.onTap,
  });

  final MarkdownFontFamily family;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = theme.colorScheme.primary;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: selected
              ? accent.withValues(alpha: 0.14)
              : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? accent : theme.colorScheme.outline,
            width: selected ? 1.6 : 1,
          ),
        ),
        child: Column(
          children: [
            Text(
              'Aa',
              style: TextStyle(
                fontFamily: family.primaryFamily,
                fontFamilyFallback: family.fallbacks,
                fontSize: 22,
                fontWeight: FontWeight.w700,
                color: selected ? accent : theme.colorScheme.onSurface,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              family.label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: theme.colorScheme.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SurfaceChip extends StatelessWidget {
  const _SurfaceChip({
    required this.surface,
    required this.selected,
    required this.onTap,
  });

  final MarkdownSurfaceTheme surface;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = theme.colorScheme.primary;
    final palette = MarkdownSurfacePalette.resolve(surface, theme);
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? accent.withValues(alpha: 0.14)
              : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected ? accent : theme.colorScheme.outline,
            width: selected ? 1.6 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 18,
              height: 18,
              decoration: BoxDecoration(
                color: surface == MarkdownSurfaceTheme.auto
                    ? null
                    : palette.background,
                gradient: surface == MarkdownSurfaceTheme.auto
                    ? const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFFFCFDFE), Color(0xFF10151E)],
                      )
                    : null,
                shape: BoxShape.circle,
                border: Border.all(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.25),
                ),
              ),
            ),
            const SizedBox(width: 7),
            Text(
              surface.label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.valueLabel,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.leadingIcon,
    required this.trailingIcon,
    required this.onStep,
    required this.onChanged,
  });

  final String label;
  final String valueLabel;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final IconData leadingIcon;
  final IconData trailingIcon;
  final ValueChanged<double> onStep;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        SizedBox(
          width: 96,
          child: Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w600,
              color: theme.colorScheme.onSurface.withValues(alpha: 0.8),
            ),
          ),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints.tightFor(width: 32, height: 32),
          icon: Icon(leadingIcon, size: 18),
          onPressed: value > min ? () => onStep(-1) : null,
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
              trackHeight: 3,
            ),
            child: Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              divisions: divisions,
              onChanged: onChanged,
            ),
          ),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints.tightFor(width: 32, height: 32),
          icon: Icon(trailingIcon, size: 18),
          onPressed: value < max ? () => onStep(1) : null,
        ),
        SizedBox(
          width: 44,
          child: Text(
            valueLabel,
            textAlign: TextAlign.right,
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w700,
              color: theme.colorScheme.primary,
            ),
          ),
        ),
      ],
    );
  }
}

/// Shows a compact, searchable-at-a-glance keyboard shortcut cheat sheet
/// using platform-appropriate modifier labels (`⌘` on macOS, `Ctrl` elsewhere).
Future<void> showMarkdownShortcutsDialog({
  required BuildContext context,
  required bool canEdit,
}) {
  final mod = Platform.isMacOS ? '⌘' : 'Ctrl';
  final groups = <(String, List<(String, String)>)>[
    (
      'Reading & View',
      [
        if (canEdit) ('$mod+Shift+V', 'Toggle Preview / Edit'),
        if (canEdit) ('$mod+\\', 'Toggle Split view (wide screen)'),
        ('$mod++ / $mod+=', 'Increase text size'),
        ('$mod+-', 'Decrease text size'),
        ('$mod+0', 'Reset text size'),
        ('$mod+F', 'Find & replace'),
        ('Esc', 'Close Find bar'),
        ('$mod+/', 'Show keyboard shortcuts'),
      ],
    ),
    if (canEdit) ...[
      (
        'Formatting',
        [
          ('$mod+B', 'Bold'),
          ('$mod+I', 'Italic'),
          ('$mod+Shift+X', 'Strikethrough'),
          ('$mod+E', 'Inline code'),
          ('$mod+Shift+C', 'Code block'),
          ('$mod+K', 'Insert link'),
          ('$mod+1 … 6', 'Set heading H1 … H6'),
          ('$mod+Shift+Q', 'Toggle blockquote'),
          ('$mod+Shift+L', 'Toggle bullet list'),
          ('$mod+Shift+7', 'Toggle numbered list'),
          ('$mod+Shift+9', 'Toggle task checkbox'),
          ('$mod+Shift+H', 'Insert horizontal rule'),
        ],
      ),
      (
        'Editing',
        [
          ('$mod+S', 'Save'),
          ('$mod+Shift+S', 'Save As'),
          ('$mod+Z', 'Undo'),
          ('$mod+Shift+Z', 'Redo'),
          ('Tab / Shift+Tab', 'Indent / outdent line(s)'),
          ('$mod+D', 'Duplicate line'),
          ('$mod+Enter', 'Toggle task done on line'),
        ],
      ),
    ],
  ];

  return showDialog<void>(
    context: context,
    builder: (ctx) {
      final theme = Theme.of(ctx);
      return AlertDialog(
        title: Row(
          children: [
            Icon(Icons.keyboard_rounded, color: theme.colorScheme.primary),
            const SizedBox(width: 10),
            const Text('Keyboard Shortcuts'),
          ],
        ),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (groupTitle, items) in groups) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 10, bottom: 6),
                    child: Text(
                      groupTitle.toUpperCase(),
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.7,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
                  for (final (keys, action) in items)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              action,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontSize: 13.5,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: theme.colorScheme.outline,
                              ),
                            ),
                            child: Text(
                              keys,
                              style: TextStyle(
                                fontFamily: MarkdownFontFamily.mono.primaryFamily,
                                fontFamilyFallback:
                                    MarkdownFontFamily.mono.fallbacks,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Done'),
          ),
        ],
      );
    },
  );
}
