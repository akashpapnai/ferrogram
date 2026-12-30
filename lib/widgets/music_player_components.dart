import 'package:flutter/material.dart';

/// Displays fetched internet cover art with smooth rounded corners and a subtle
/// fallback gradient icon whenever artwork is unavailable or fails to load.
class TrackArtwork extends StatelessWidget {
  const TrackArtwork({
    super.key,
    required this.size,
    required this.artworkUrl,
    this.borderRadius = 14,
    this.icon = Icons.music_note_rounded,
    this.showShadow = false,
  });

  final double size;
  final String? artworkUrl;
  final double borderRadius;
  final IconData icon;
  final bool showShadow;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = theme.colorScheme.primary;
    final isDark = theme.brightness == Brightness.dark;
    final radius = BorderRadius.circular(borderRadius);

    final fallback = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            accent.withValues(alpha: isDark ? 0.34 : 0.24),
            theme.colorScheme.secondary.withValues(alpha: isDark ? 0.24 : 0.16),
          ],
        ),
      ),
      child: Center(
        child: Icon(
          icon,
          size: (size * 0.44).clamp(16.0, 96.0),
          color: isDark
              ? Colors.white.withValues(alpha: 0.9)
              : accent.withValues(alpha: 0.92),
        ),
      ),
    );

    final url = artworkUrl;
    final content = (url != null && url.isNotEmpty)
        ? Image.network(
            url,
            width: size,
            height: size,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            frameBuilder: (context, child, frame, wasSync) {
              if (wasSync || frame != null) return child;
              return fallback;
            },
            errorBuilder: (_, _, _) => fallback,
          )
        : fallback;

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: showShadow
            ? [
                BoxShadow(
                  color: accent.withValues(alpha: isDark ? 0.26 : 0.18),
                  blurRadius: size >= 120 ? 36 : 12,
                  offset: Offset(0, size >= 120 ? 16 : 4),
                ),
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.38 : 0.12),
                  blurRadius: size >= 120 ? 18 : 6,
                  offset: Offset(0, size >= 120 ? 6 : 2),
                ),
              ]
            : null,
      ),
      child: ClipRRect(borderRadius: radius, child: content),
    );
  }
}
