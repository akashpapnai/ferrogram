import 'package:flutter/material.dart';

enum AppAccentTheme {
  amber(
    label: 'Amber',
    darkPrimary: Color(0xFFE87A3E),
    lightPrimary: Color(0xFFD46224),
    secondary: Color(0xFF2AB7A9),
    logoTop: Color(0xFFFFB25E),
    logoMid: Color(0xFFEB7A3C),
    logoBottom: Color(0xFFBF4A1B),
    logoSheen: Color(0xFFFFE0B5),
    logoShadow: Color(0xFF5C1F0A),
  ),
  ocean(
    label: 'Ocean',
    darkPrimary: Color(0xFF4C9AFF),
    lightPrimary: Color(0xFF1F6FEB),
    secondary: Color(0xFF2AB7A9),
    logoTop: Color(0xFF8CC5FF),
    logoMid: Color(0xFF3B8BFF),
    logoBottom: Color(0xFF1B4FBF),
    logoSheen: Color(0xFFD6ECFF),
    logoShadow: Color(0xFF0A245C),
  ),
  emerald(
    label: 'Emerald',
    darkPrimary: Color(0xFF34D399),
    lightPrimary: Color(0xFF0D9468),
    secondary: Color(0xFF38BDF8),
    logoTop: Color(0xFF6EE7B7),
    logoMid: Color(0xFF10B981),
    logoBottom: Color(0xFF047857),
    logoSheen: Color(0xFFD1FAE5),
    logoShadow: Color(0xFF064E3B),
  ),
  violet(
    label: 'Violet',
    darkPrimary: Color(0xFFA78BFA),
    lightPrimary: Color(0xFF6D28D9),
    secondary: Color(0xFF2DD4BF),
    logoTop: Color(0xFFC4B5FD),
    logoMid: Color(0xFF8B5CF6),
    logoBottom: Color(0xFF5B21B6),
    logoSheen: Color(0xFFEDE9FE),
    logoShadow: Color(0xFF2E1065),
  ),
  rose(
    label: 'Rose',
    darkPrimary: Color(0xFFFB7185),
    lightPrimary: Color(0xFFE11D48),
    secondary: Color(0xFF38BDF8),
    logoTop: Color(0xFFFDA4AF),
    logoMid: Color(0xFFF43F5E),
    logoBottom: Color(0xFFBE123C),
    logoSheen: Color(0xFFFFE4E6),
    logoShadow: Color(0xFF4C0519),
  ),
  teal(
    label: 'Teal',
    darkPrimary: Color(0xFF2DD4BF),
    lightPrimary: Color(0xFF0F766E),
    secondary: Color(0xFFF59E0B),
    logoTop: Color(0xFF5EEAD4),
    logoMid: Color(0xFF14B8A6),
    logoBottom: Color(0xFF0F766E),
    logoSheen: Color(0xFFCCFBF1),
    logoShadow: Color(0xFF042F2E),
  );

  const AppAccentTheme({
    required this.label,
    required this.darkPrimary,
    required this.lightPrimary,
    required this.secondary,
    required this.logoTop,
    required this.logoMid,
    required this.logoBottom,
    required this.logoSheen,
    required this.logoShadow,
  });

  final String label;
  final Color darkPrimary;
  final Color lightPrimary;
  final Color secondary;
  final Color logoTop;
  final Color logoMid;
  final Color logoBottom;
  final Color logoSheen;
  final Color logoShadow;

  static AppAccentTheme fromName(String? raw) {
    for (final value in AppAccentTheme.values) {
      if (value.name == raw) return value;
    }
    return AppAccentTheme.amber;
  }
}

class FerroAccentExtension extends ThemeExtension<FerroAccentExtension> {
  const FerroAccentExtension(this.accent);

  final AppAccentTheme accent;

  static AppAccentTheme of(BuildContext context) {
    return Theme.of(context).extension<FerroAccentExtension>()?.accent ??
        AppAccentTheme.amber;
  }

  @override
  FerroAccentExtension copyWith({AppAccentTheme? accent}) =>
      FerroAccentExtension(accent ?? this.accent);

  @override
  FerroAccentExtension lerp(
    ThemeExtension<FerroAccentExtension>? other,
    double t,
  ) {
    if (other is! FerroAccentExtension) return this;
    return t < 0.5 ? this : other;
  }
}

class AppTheme {
  // Default FerroGram palette: deep obsidian-slate + copper-amber + crisp teal.
  static const Color accentAmber = Color(0xFFE87A3E);
  static const Color accentTeal = Color(0xFF2AB7A9);

  static TextTheme _buildTextTheme(Color onSurface) {
    final muted = onSurface.withValues(alpha: 0.65);
    return TextTheme(
      headlineLarge: TextStyle(
        fontSize: 34,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.8,
        color: onSurface,
      ),
      headlineMedium: TextStyle(
        fontSize: 30,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.6,
        color: onSurface,
      ),
      headlineSmall: TextStyle(
        fontSize: 27,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.5,
        color: onSurface,
      ),
      titleLarge: TextStyle(
        fontSize: 23,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.3,
        color: onSurface,
      ),
      titleMedium: TextStyle(
        fontSize: 19.5,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.2,
        color: onSurface,
      ),
      titleSmall: TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w600,
        color: onSurface,
      ),
      bodyLarge: TextStyle(fontSize: 17.5, color: onSurface),
      bodyMedium: TextStyle(fontSize: 15.5, color: onSurface),
      bodySmall: TextStyle(fontSize: 13.5, color: muted),
      labelLarge: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        color: onSurface,
      ),
      labelMedium: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: onSurface,
      ),
      labelSmall: TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.2,
        color: muted,
      ),
    );
  }

  static final ButtonStyle _largeButtonStyle = ButtonStyle(
    minimumSize: const WidgetStatePropertyAll(Size(0, 52)),
    padding: const WidgetStatePropertyAll(
      EdgeInsets.symmetric(horizontal: 20, vertical: 14),
    ),
    textStyle: const WidgetStatePropertyAll(
      TextStyle(fontSize: 16, fontWeight: FontWeight.w600, letterSpacing: -0.1),
    ),
    iconSize: const WidgetStatePropertyAll(21),
    shape: WidgetStatePropertyAll(
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
    ),
  );

  static ThemeData _build({
    required Brightness brightness,
    required Color bg,
    required Color surface,
    required Color surfaceHigh,
    required Color border,
    required Color primary,
    required Color secondary,
    required AppAccentTheme accent,
    required Color onSurface,
  }) {
    final isDark = brightness == Brightness.dark;
    final onPrimary =
        ThemeData.estimateBrightnessForColor(primary) == Brightness.dark
            ? Colors.white
            : const Color(0xFF0A0F18);
    final colorScheme = ColorScheme.fromSeed(
      seedColor: primary,
      brightness: brightness,
      primary: primary,
      onPrimary: onPrimary,
      secondary: secondary,
      surface: surface,
      surfaceContainerHighest: surfaceHigh,
      outline: border,
    );
    final textTheme = _buildTextTheme(onSurface);

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colorScheme,
      extensions: [FerroAccentExtension(accent)],
      textTheme: textTheme,
      scaffoldBackgroundColor: bg,
      appBarTheme: AppBarTheme(
        backgroundColor: bg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        toolbarHeight: 68,
        titleTextStyle: TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.4,
          color: onSurface,
        ),
        iconTheme: IconThemeData(color: onSurface, size: 25),
      ),
      cardTheme: CardThemeData(
        color: surface,
        surfaceTintColor: Colors.transparent,
        elevation: isDark ? 0 : 1,
        shadowColor: Colors.black.withValues(alpha: 0.05),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(
            color: border.withValues(alpha: isDark ? 0.85 : 1.0),
            width: 1,
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surfaceHigh,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 17,
        ),
        labelStyle: TextStyle(
          fontSize: 15.5,
          color: onSurface.withValues(alpha: 0.72),
        ),
        hintStyle: TextStyle(
          fontSize: 15,
          color: onSurface.withValues(alpha: 0.42),
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: BorderSide(color: border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: BorderSide(color: border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: BorderSide(color: primary, width: 1.8),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(style: _largeButtonStyle),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: _largeButtonStyle.copyWith(
          side: WidgetStatePropertyAll(BorderSide(color: border, width: 1.2)),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(style: _largeButtonStyle),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(0, 44),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          iconSize: 20,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(11),
          ),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          iconSize: 24,
          minimumSize: const Size(46, 46),
        ),
      ),
      listTileTheme: ListTileThemeData(
        minVerticalPadding: 10,
        titleTextStyle: textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w500),
        subtitleTextStyle: textTheme.bodySmall,
      ),
      chipTheme: ChipThemeData(
        labelStyle: textTheme.labelMedium,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: textTheme.titleLarge,
        contentTextStyle: textTheme.bodyMedium,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: border),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: isDark ? const Color(0xFF1A202B) : Colors.white,
        surfaceTintColor: Colors.transparent,
        elevation: 16,
        shadowColor: Colors.black.withValues(alpha: isDark ? 0.65 : 0.16),
        menuPadding: const EdgeInsets.symmetric(vertical: 6),
        labelTextStyle: WidgetStatePropertyAll(
          textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
            color: isDark ? const Color(0xFF2B3445) : const Color(0xFFDDE2EB),
          ),
        ),
      ),
      dropdownMenuTheme: DropdownMenuThemeData(
        textStyle: textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: surfaceHigh,
          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: primary, width: 1.5),
          ),
        ),
        menuStyle: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(
            isDark ? const Color(0xFF1A202B) : Colors.white,
          ),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          elevation: const WidgetStatePropertyAll(16),
          shadowColor: WidgetStatePropertyAll(
            Colors.black.withValues(alpha: isDark ? 0.62 : 0.16),
          ),
          padding: const WidgetStatePropertyAll(EdgeInsets.all(6)),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(
                color: isDark ? const Color(0xFF2B3445) : const Color(0xFFDDE2EB),
              ),
            ),
          ),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        dragHandleColor: onSurface.withValues(alpha: 0.24),
        dragHandleSize: const Size(38, 4),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 70,
        elevation: 0,
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        indicatorColor: primary.withValues(alpha: isDark ? 0.2 : 0.14),
        indicatorShape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return IconThemeData(
            size: 24,
            color: selected ? primary : onSurface.withValues(alpha: 0.62),
          );
        }),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontSize: 12.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? primary : onSurface.withValues(alpha: 0.65),
          );
        }),
      ),
      dividerTheme: DividerThemeData(color: border, thickness: 1),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: primary,
        foregroundColor: onPrimary,
        iconSize: 26,
        elevation: 3,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        extendedTextStyle: const TextStyle(
          fontSize: 15.5,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.1,
        ),
        extendedPadding: const EdgeInsets.symmetric(horizontal: 20),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: isDark ? const Color(0xFF222938) : onSurface,
        contentTextStyle: const TextStyle(color: Colors.white, fontSize: 15),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }

  static ThemeData dark({AppAccentTheme accent = AppAccentTheme.amber}) =>
      _build(
        brightness: Brightness.dark,
        bg: const Color(0xFF090C12),
        surface: const Color(0xFF121722),
        surfaceHigh: const Color(0xFF1A2130),
        border: const Color(0xFF232C3D),
        primary: accent.darkPrimary,
        secondary: accent.secondary,
        accent: accent,
        onSurface: const Color(0xFFF3F6FB),
      );

  static ThemeData light({AppAccentTheme accent = AppAccentTheme.amber}) =>
      _build(
        brightness: Brightness.light,
        bg: const Color(0xFFF5F7FB),
        surface: const Color(0xFFFFFFFF),
        surfaceHigh: const Color(0xFFEDF1F7),
        border: const Color(0xFFE1E7F0),
        primary: accent.lightPrimary,
        secondary: accent.secondary,
        accent: accent,
        onSurface: const Color(0xFF141A24),
      );
}
