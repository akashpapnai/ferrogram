import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Vector-rendered FerroGram app logo whose cloud glow, rim, orbital ring, and
/// vault-bar accents dynamically match the active [AppAccentTheme].
///
/// Reproduces `assets/logo/ferrogram_logo.svg` in native Flutter canvas calls
/// so theme switching is crisp at every DPI with zero extra image assets.
class FerroGramLogo extends StatelessWidget {
  const FerroGramLogo({
    super.key,
    required this.size,
    this.borderRadius,
    this.accentTheme,
  });

  final double size;
  final double? borderRadius;
  final AppAccentTheme? accentTheme;

  /// Renders the themed logo as a PNG with rounded squircle transparency for
  /// native desktop taskbar/dock icons.
  static Future<Uint8List> renderPngBytes(
    AppAccentTheme accent, {
    int size = 256,
  }) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble()),
    );
    _FerroGramLogoPainter(accent, clipSquircle: true).paint(
      canvas,
      Size(size.toDouble(), size.toDouble()),
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(size, size);
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) {
        throw StateError('Failed to encode FerroGramLogo PNG.');
      }
      return byteData.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final accent = accentTheme ?? FerroAccentExtension.of(context);
    final radius = borderRadius ?? (size * 0.24);
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: size,
        height: size,
        child: CustomPaint(
          painter: _FerroGramLogoPainter(accent),
        ),
      ),
    );
  }
}

class _FerroGramLogoPainter extends CustomPainter {
  const _FerroGramLogoPainter(
    this.accent, {
    this.clipSquircle = false,
  });

  final AppAccentTheme accent;
  final bool clipSquircle;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = math.min(size.width, size.height) / 1024.0;
    canvas.save();
    canvas.scale(scale, scale);

    if (clipSquircle) {
      canvas.clipRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(0, 0, 1024, 1024),
          const Radius.circular(228),
        ),
      );
    }

    final fullRect = const Rect.fromLTWH(0, 0, 1024, 1024);
    final iconRRect = RRect.fromRectAndRadius(
      const Rect.fromLTWH(0, 0, 1024, 1024),
      const Radius.circular(0),
    );

    // 1. Deep obsidian-slate icon base gradient.
    canvas.drawRRect(
      iconRRect,
      Paint()
        ..shader = ui.Gradient.linear(
          const Offset(120, 60),
          const Offset(900, 960),
          const [Color(0xFF1E2738), Color(0xFF121824), Color(0xFF0B0F17)],
          const [0.0, 0.52, 1.0],
        ),
    );

    // 2. Ambient primary glow behind the emblem.
    canvas.drawRect(
      fullRect,
      Paint()
        ..shader = ui.Gradient.radial(
          const Offset(1024 * 0.62, 1024 * 0.38),
          1024 * 0.48,
          [
            accent.darkPrimary.withValues(alpha: 0.34),
            accent.darkPrimary.withValues(alpha: 0.09),
            accent.darkPrimary.withValues(alpha: 0.0),
          ],
          const [0.0, 0.55, 1.0],
        ),
    );

    // 3. Subtle secondary counterbalance glow.
    canvas.drawRect(
      fullRect,
      Paint()
        ..shader = ui.Gradient.radial(
          const Offset(1024 * 0.28, 1024 * 0.74),
          1024 * 0.36,
          [
            accent.secondary.withValues(alpha: 0.22),
            accent.secondary.withValues(alpha: 0.0),
          ],
          const [0.0, 1.0],
        ),
    );

    // 4. Metallic outer rim highlight.
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(8, 8, 1008, 1008),
        const Radius.circular(230),
      ),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 10
        ..shader = ui.Gradient.linear(
          Offset.zero,
          const Offset(1024, 1024),
          [
            accent.logoTop.withValues(alpha: 0.36),
            const Color(0xFF3A465C).withValues(alpha: 0.32),
            accent.secondary.withValues(alpha: 0.28),
          ],
          const [0.0, 0.45, 1.0],
        ),
    );

    // 5. Subtle orbital rings behind the cloud emblem.
    canvas.drawCircle(
      const Offset(512, 500),
      326,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = Colors.white.withValues(alpha: 0.06),
    );
    _drawDashedCircle(
      canvas,
      center: const Offset(512, 500),
      radius: 378,
      dashLength: 14,
      gapLength: 18,
      paint: Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = accent.darkPrimary.withValues(alpha: 0.12),
    );

    // 6. Soft contact shadow under cloud.
    canvas.drawOval(
      Rect.fromCenter(center: const Offset(512, 708), width: 488, height: 56),
      Paint()..color = const Color(0xFF05080D).withValues(alpha: 0.62),
    );

    // 7. Bold geometric cloud body matching ferrogram_logo.svg.
    final cloudPath = Path()
      ..moveTo(308, 686)
      ..cubicTo(228, 686, 168, 628, 168, 552)
      ..cubicTo(168, 486, 214, 432, 278, 421)
      ..cubicTo(298, 318, 390, 242, 500, 242)
      ..cubicTo(608, 242, 698, 316, 721, 417)
      ..cubicTo(796, 426, 856, 486, 856, 560)
      ..cubicTo(856, 630, 798, 686, 718, 686)
      ..close();

    canvas.drawPath(
      cloudPath,
      Paint()
        ..shader = ui.Gradient.linear(
          const Offset(210, 270),
          const Offset(820, 750),
          [accent.logoTop, accent.logoMid, accent.logoBottom],
          const [0.0, 0.46, 1.0],
        ),
    );

    // Soft upper highlight layer on cloud.
    canvas.drawPath(
      cloudPath,
      Paint()
        ..shader = ui.Gradient.linear(
          const Offset(260, 290),
          const Offset(720, 620),
          [
            accent.logoSheen.withValues(alpha: 0.55),
            Colors.white.withValues(alpha: 0.08),
            Colors.white.withValues(alpha: 0.0),
          ],
          const [0.0, 0.55, 1.0],
        ),
    );

    // 8. Dark inner recess under the flying paper plane.
    final recessPath = Path()
      ..moveTo(332, 532)
      ..lineTo(694, 392)
      ..lineTo(620, 652)
      ..lineTo(516, 576)
      ..lineTo(458, 628)
      ..lineTo(444, 562)
      ..close();
    canvas.drawPath(
      recessPath,
      Paint()..color = accent.logoShadow.withValues(alpha: 0.28),
    );

    // 9. Iconic paper plane soaring through the cloud.
    final leftWing = Path()
      ..moveTo(326, 498)
      ..lineTo(702, 356)
      ..lineTo(454, 540)
      ..close();
    canvas.drawPath(
      leftWing,
      Paint()
        ..shader = ui.Gradient.linear(
          const Offset(360, 380),
          const Offset(740, 540),
          const [Colors.white, Color(0xFFF2F6FC)],
        ),
    );

    final rightWing = Path()
      ..moveTo(702, 356)
      ..lineTo(620, 626)
      ..lineTo(494, 552)
      ..close();
    canvas.drawPath(rightWing, Paint()..color = Colors.white);

    final crease = Path()
      ..moveTo(702, 356)
      ..lineTo(494, 552)
      ..lineTo(454, 540)
      ..close();
    canvas.drawPath(
      crease,
      Paint()
        ..shader = ui.Gradient.linear(
          const Offset(420, 450),
          const Offset(660, 660),
          const [Color(0xFFCBD5E4), Color(0xFF9FB0C7)],
        ),
    );

    final tailNotch = Path()
      ..moveTo(454, 540)
      ..lineTo(494, 552)
      ..lineTo(462, 606)
      ..close();
    canvas.drawPath(tailNotch, Paint()..color = const Color(0xFF8EA1BA));

    // 10. Metallic drive-bar accent beneath the cloud.
    final barRRect = RRect.fromRectAndRadius(
      const Rect.fromLTWH(330, 742, 364, 32),
      const Radius.circular(16),
    );
    canvas.drawRRect(barRRect, Paint()..color = const Color(0xFF182230));
    canvas.drawRRect(
      barRRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4
        ..color = const Color(0xFF2D3C52),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(342, 750, 218, 16),
        const Radius.circular(8),
      ),
      Paint()
        ..shader = ui.Gradient.linear(
          const Offset(330, 742),
          const Offset(694, 742),
          [
            accent.secondary,
            Color.lerp(accent.secondary, Colors.white, 0.35)!,
          ],
        ),
    );
    canvas.drawCircle(
      const Offset(662, 758),
      7,
      Paint()..color = accent.logoTop,
    );

    canvas.restore();
  }

  void _drawDashedCircle(
    Canvas canvas, {
    required Offset center,
    required double radius,
    required double dashLength,
    required double gapLength,
    required Paint paint,
  }) {
    final circumference = 2 * math.pi * radius;
    final step = dashLength + gapLength;
    final count = (circumference / step).floor();
    final rect = Rect.fromCircle(center: center, radius: radius);
    final sweep = dashLength / radius;
    for (var i = 0; i < count; i++) {
      final startAngle = (i * step) / radius;
      canvas.drawArc(rect, startAngle, sweep, false, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _FerroGramLogoPainter oldDelegate) =>
      oldDelegate.accent != accent || oldDelegate.clipSquircle != clipSquircle;
}
