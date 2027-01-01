import 'package:flutter/material.dart';

/// Public entry point for persisted lowercase design keys.
/// Unknown keys fall back to Google; brightness follows Android's design rules.
ThemeData buildTheme(String design, Brightness brightness) =>
    AppTheme.build(design: AppDesign.fromId(design), brightness: brightness);

/// Matches the design IDs persisted by the Android application.
enum AppDesign {
  google('Google', 'GOOGLE'),
  cyberpunk('Киберпанк', 'CYBERPUNK'),
  forest('Лес', 'FOREST'),
  mono('Моно', 'MONO'),
  eclipse('Затмение · OLED', 'ECLIPSE'),
  coral('Коралловый риф', 'CORAL'),
  lagoon('Лагуна', 'LAGOON'),
  iris('Ирис', 'IRIS'),
  amber('Янтарь', 'AMBER');

  const AppDesign(this.label, this.storageId);

  final String label;
  final String storageId;

  static AppDesign fromId(String? value) => values.firstWhere(
    (design) => design.storageId == value?.toUpperCase(),
    orElse: () => google,
  );
}

/// Material 3 themes using only Flutter SDK fonts and components.
///
/// Set MaterialApp.theme and darkTheme with [light] and [dark], respectively,
/// and use ThemeMode.system. Forest stays light; Cyberpunk stays dark.
abstract final class AppTheme {
  static ThemeData light(AppDesign design) =>
      build(design: design, brightness: Brightness.light);

  static ThemeData dark(AppDesign design) =>
      build(design: design, brightness: Brightness.dark);

  static ThemeData build({
    AppDesign design = AppDesign.google,
    Brightness brightness = Brightness.light,
  }) {
    final effectiveBrightness = switch (design) {
      AppDesign.cyberpunk ||
      AppDesign.eclipse ||
      AppDesign.coral ||
      AppDesign.lagoon ||
      AppDesign.iris ||
      AppDesign.amber => Brightness.dark,
      AppDesign.forest => Brightness.light,
      _ => brightness,
    };
    final isDark = effectiveBrightness == Brightness.dark;
    final colors = _colors(design, isDark);
    final shape = shapeFor(design);
    final base = ThemeData(
      useMaterial3: true,
      brightness: effectiveBrightness,
      colorScheme: colors,
      scaffoldBackgroundColor: colors.surface,
      fontFamily: design == AppDesign.cyberpunk || design == AppDesign.mono
          ? 'monospace'
          : null,
    );

    return base.copyWith(
      appBarTheme: AppBarTheme(
        backgroundColor: colors.surface,
        foregroundColor: colors.onSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
      ),
      cardTheme: CardThemeData(
        color: colors.surfaceContainer,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: shape,
        clipBehavior: Clip.antiAlias,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(48, 48),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          shape: shape,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(48, 48),
          shape: shape,
          side: BorderSide(color: colors.outlineVariant),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colors.surfaceContainer,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(
            design == AppDesign.mono ? 2 : 16,
          ),
          borderSide: BorderSide.none,
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 18,
          vertical: 16,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: colors.surface,
        indicatorColor: colors.primaryContainer,
        elevation: 0,
      ),
      sliderTheme: base.sliderTheme.copyWith(
        trackHeight: 4,
        activeTrackColor: colors.primary,
        inactiveTrackColor: colors.surfaceContainerHighest,
        thumbColor: colors.primary,
      ),
      dividerTheme: DividerThemeData(
        color: colors.outlineVariant,
        thickness: 1,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: shape,
      ),
    );
  }

  static OutlinedBorder shapeFor(AppDesign design) => switch (design) {
    AppDesign.cyberpunk => const BeveledRectangleBorder(
      borderRadius: BorderRadius.only(
        topRight: Radius.circular(16),
        bottomLeft: Radius.circular(16),
      ),
    ),
    AppDesign.mono => RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(2),
    ),
    AppDesign.forest => RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(24),
    ),
    AppDesign.eclipse => RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
    ),
    AppDesign.coral => RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(22),
    ),
    AppDesign.lagoon => RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(28),
    ),
    AppDesign.iris => ContinuousRectangleBorder(
      borderRadius: BorderRadius.circular(38),
    ),
    AppDesign.amber => RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
    ),
    AppDesign.google => RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(20),
    ),
  };

  static final _swatches = {
    for (final design in AppDesign.values)
      design: _colors(design, design != AppDesign.forest).primary,
  };
  static Color swatch(AppDesign design) => _swatches[design]!;

  static ColorScheme _colors(AppDesign design, bool dark) {
    final (
      seed,
      primary,
      secondary,
      surface,
      container,
      foreground,
    ) = switch (design) {
      AppDesign.eclipse => (
        const Color(0xFFD0D6FF),
        const Color(0xFFD0D6FF),
        const Color(0xFF91A2E0),
        const Color(0xFF000000),
        const Color(0xFF111114),
        const Color(0xFFF8F5FF),
      ),
      AppDesign.coral => (
        const Color(0xFFFF967E),
        const Color(0xFFFF967E),
        const Color(0xFFFFD5A5),
        const Color(0xFF1B1016),
        const Color(0xFF35202A),
        const Color(0xFFF8F5FF),
      ),
      AppDesign.lagoon => (
        const Color(0xFF50E1CE),
        const Color(0xFF50E1CE),
        const Color(0xFF6DBFFF),
        const Color(0xFF06191F),
        const Color(0xFF10313A),
        const Color(0xFFF8F5FF),
      ),
      AppDesign.iris => (
        const Color(0xFFCEAAFF),
        const Color(0xFFCEAAFF),
        const Color(0xFFFF95C9),
        const Color(0xFF150F22),
        const Color(0xFF30203F),
        const Color(0xFFF8F5FF),
      ),
      AppDesign.amber => (
        const Color(0xFFFFCA63),
        const Color(0xFFFFCA63),
        const Color(0xFFF39D74),
        const Color(0xFF1B150B),
        const Color(0xFF372814),
        const Color(0xFFF8F5FF),
      ),
      AppDesign.google when dark => (
        const Color(0xFF4D5E99),
        const Color(0xFFBAC7FF),
        const Color(0xFFCBC3E9),
        const Color(0xFF111318),
        const Color(0xFF1D2029),
        const Color(0xFFE3E2EA),
      ),
      AppDesign.google => (
        const Color(0xFF4D5E99),
        const Color(0xFF4D5E99),
        const Color(0xFF625A7C),
        const Color(0xFFFAF8FF),
        const Color(0xFFF0EEF7),
        const Color(0xFF1B1B23),
      ),
      AppDesign.cyberpunk => (
        const Color(0xFFFFD600),
        const Color(0xFFFFD600),
        const Color(0xFF00E5FF),
        const Color(0xFF0D1117),
        const Color(0xFF131A21),
        const Color(0xFFE7F1F2),
      ),
      AppDesign.forest => (
        const Color(0xFF286A42),
        const Color(0xFF286A42),
        const Color(0xFF52654F),
        const Color(0xFFF8FBF5),
        const Color(0xFFEAF3E7),
        const Color(0xFF191D19),
      ),
      AppDesign.mono when dark => (
        const Color(0xFF808080),
        Colors.white,
        const Color(0xFFBDBDBD),
        const Color(0xFF101010),
        const Color(0xFF1B1B1B),
        const Color(0xFFF2F2F2),
      ),
      AppDesign.mono => (
        const Color(0xFF808080),
        Colors.black,
        const Color(0xFF4A4A4A),
        Colors.white,
        const Color(0xFFF0F0F0),
        Colors.black,
      ),
    };
    final generated = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: dark ? Brightness.dark : Brightness.light,
    );
    final scheme = generated.copyWith(
      primary: primary,
      onPrimary: dark ? Colors.black : Colors.white,
      secondary: secondary,
      onSecondary: dark ? Colors.black : Colors.white,
      surface: surface,
      surfaceContainer: container,
      onSurface: foreground,
    );
    if (design == AppDesign.mono) {
      return scheme.copyWith(
        primaryContainer: Color(dark ? 0xFF3A3A3A : 0xFFE0E0E0),
        onPrimaryContainer: foreground,
        secondaryContainer: Color(dark ? 0xFF303030 : 0xFFE8E8E8),
        onSecondaryContainer: foreground,
        tertiary: secondary,
        onTertiary: dark ? Colors.black : Colors.white,
        tertiaryContainer: container,
        onTertiaryContainer: foreground,
        onSurfaceVariant: Color(dark ? 0xFFBDBDBD : 0xFF444444),
        surfaceContainerHighest: Color(dark ? 0xFF303030 : 0xFFE2E2E2),
        outline: Color(dark ? 0xFF999999 : 0xFF666666),
        outlineVariant: Color(dark ? 0xFF444444 : 0xFFBDBDBD),
      );
    }
    if (design == AppDesign.cyberpunk) {
      return scheme.copyWith(
        primaryContainer: const Color(0xFF5B4D00),
        onPrimaryContainer: const Color(0xFFFFE56B),
        secondaryContainer: const Color(0xFF004F58),
        onSecondaryContainer: const Color(0xFF82F3FF),
        tertiary: const Color(0xFFFF3D81),
        onSurfaceVariant: const Color(0xFFA8B9BC),
        outlineVariant: const Color(0xFF26383D),
      );
    }
    return scheme;
  }
}
