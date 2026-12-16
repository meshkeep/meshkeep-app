import 'package:flutter/material.dart';

import '../models/custom_theme.dart';
import 'theme_icons.dart';

/// Meshkeep palette: plum-tinted dark surfaces with peach accents. Values are
/// the dark set; the light set is the `light*` group. See
/// docs/brand/app-identity.md in meshkeep-spec.
class MeshPalette {
  MeshPalette._();

  // Surfaces shared with the map overlays and navigation.
  static const bg = Color(0xFF1A1320);
  static const bg1 = Color(0xFF211928);
  static const bg2 = Color(0xFF302636);
  static const bg3 = Color(0xFF3B3041);
  static const bg4 = Color(0xFF4D4252);

  // Lines
  static const line = Color(0xFF4D4252);
  static const line2 = Color(0xFF998C9D);
  static const line3 = Color(0xFFB5A8B9);

  // Ink
  static const ink = Color(0xFFF1E9F2);
  static const ink2 = Color(0xFFCFC2D3);
  static const ink3 = Color(0xFFAA9DAE);
  static const ink4 = Color(0xFF8D8092);

  // Signal-quality green (used only for SNR coloring, not UI chrome)
  static const signal = Color(0xFF22C55E);
  static const signalDim = Color(0xFF16A34A);

  // Warn
  static const warn = Color(0xFFF59E0B);
  static const warnDim = Color(0xFFD97706);
  static const warnBg = Color(0x1FF59E0B);
  static const warnLine = Color(0x66F59E0B);

  // Alert
  static const alert = Color(0xFFEF4444);
  static const alertBg = Color(0x1FEF4444);
  static const alertLine = Color(0x66EF4444);

  // Accent (the name is upstream's): peach on dark, plum on light.
  static const blue = Color(0xFFFFB39B);
  static const blueDim = Color(0xFF36283D);
  static const blueBg = Color(0x29FFB39B);
  static const blueLine = Color(0x80FFB39B);

  // Secondary (the name is upstream's)
  static const magenta = Color(0xFFD4C0DA);
  static const magentaBg = Color(0x1CD4C0DA);
  static const magentaLine = Color(0x47D4C0DA);

  // Me bubble (dark): plum-rose with a rose border
  static const me = Color(0xFF55384A);
  static const meBorder = Color(0xFF8E6470);
  static const meInk = Color(0xFFFFDBCF);

  // ── Light variant (used when user explicitly picks light theme)
  static const lightBg = Color(0xFFFBF8FB);
  static const lightBg1 = Color(0xFFF5F0F5);
  static const lightBg2 = Color(0xFFE9E2EB);
  static const lightLine = Color(0xFF7D7082);
  static const lightInk = Color(0xFF1F1724);
  static const lightInk2 = Color(0xFF4E4354);
  static const lightInk3 = Color(0xFF6B5872);
  static const lightBlue = Color(0xFF36283D);
}

/// High-contrast semantic colors for UI rendered over variable map tiles.
class MapPalette {
  MapPalette._();

  static const online = Color(0xFF22C55E);
  static const offline = Color(0xFF6B7280);
  static const stale = Color(0xFFF59E0B);
  static const repeater = Color(0xFF2563EB);
  static const router = Color(0xFF7C3AED);
  static const batteryLow = Color(0xFFEF4444);
  static const cluster = Color(0xFFF97316);
  static const selected = Color(0xFF0EA5E9);
  static const sensor = Color(0xFF0F766E);
  static const shared = Color(0xFF0369A1);

  static const panelLight = Color(0xF0FFFFFF);
  static const panelDark = Color(0xF50B1220);
  static const textPrimary = Color(0xFFF8FAFC);
  static const textSecondary = Color(0xFFCBD5E1);
  static const textMuted = Color(0xFF94A3B8);
  static const border = Color(0x5264758B);
  static const markerOutline = Colors.white;
  static const markerShadow = Color(0xB3000000);
}

/// High-contrast colors for line-of-sight maps and elevation profiles.
class LosPalette {
  LosPalette._();

  static const terrain = Color(0xFFA3E635);
  static const beam = Color(0xFF38BDF8);
  static const horizon = Color(0xFFFBBF24);
  static const blocked = Color(0xFFEF4444);
  static const marginal = Color(0xFFF59E0B);
  static const clear = Color(0xFF22C55E);
  static const selected = Color(0xFF0EA5E9);
  static const chartBackground = Color(0xFF0B1220);
  static const panelDark = Color(0xF00F172A);
  static const panelLight = Color(0xF5FFFFFF);
  static const text = Color(0xFFF8FAFC);
  static const textMuted = Color(0xFFCBD5E1);
  static const border = Color(0x5264758B);
  static const shadow = Color(0x99000000);
}

/// Named font stacks — Flutter falls back to system fonts when the named
/// family isn't installed, keeping things working without bundled assets.
class MeshFonts {
  MeshFonts._();

  static const sans = 'IBM Plex Sans';
  static const mono = 'JetBrains Mono';
  static const display = 'Instrument Serif';
  static const emoji = 'Noto Color Emoji';

  static const List<String> sansFallback = [
    'system-ui',
    '-apple-system',
    'Roboto',
    'Noto Sans',
    'sans-serif',
  ];
  static const List<String> monoFallback = [
    'SF Mono',
    'Menlo',
    'Consolas',
    'Roboto Mono',
    'monospace',
  ];
  static const List<String> displayFallback = [
    'Cormorant Garamond',
    'Georgia',
    'Times New Roman',
    'serif',
  ];
  static const List<String> emojiFallback = [
    'Apple Color Emoji',
    'Segoe UI Emoji',
    'Noto Emoji',
  ];
}

/// Radii used consistently across the app.
class MeshRadii {
  MeshRadii._();
  static const xs = 8.0;
  static const sm = 12.0;
  static const md = 16.0;
  static const lg = 18.0;
  static const xl = 18.0;
  static const pill = 999.0;
}

/// Map colors. The stock themes keep the map's own high-contrast palette;
/// custom themes tint the tiles and use their accent and surfaces.
@immutable
class MeshMapTheme extends ThemeExtension<MeshMapTheme> {
  /// Selection, own-position and route color.
  final Color accent;

  /// Washed over map tiles; null leaves tiles untouched.
  final Color? tileTint;

  /// True for custom themes: map overlays use the theme's colors instead of
  /// [MapPalette]'s fixed dark panels.
  final bool followsTheme;

  const MeshMapTheme({
    required this.accent,
    this.tileTint,
    this.followsTheme = false,
  });

  static const standard = MeshMapTheme(accent: MapPalette.selected);

  /// How strongly [tileTint] colors the tiles.
  static const double tileTintStrength = 0.22;

  static MeshMapTheme of(BuildContext context) =>
      Theme.of(context).extension<MeshMapTheme>() ?? standard;

  @override
  MeshMapTheme copyWith({Color? accent, Color? tileTint, bool? followsTheme}) {
    return MeshMapTheme(
      accent: accent ?? this.accent,
      tileTint: tileTint ?? this.tileTint,
      followsTheme: followsTheme ?? this.followsTheme,
    );
  }

  @override
  MeshMapTheme lerp(MeshMapTheme? other, double t) {
    if (other == null) return this;
    return MeshMapTheme(
      accent: Color.lerp(accent, other.accent, t)!,
      tileTint: Color.lerp(tileTint, other.tileTint, t),
      followsTheme: t < 0.5 ? followsTheme : other.followsTheme,
    );
  }
}

/// Colors for your own (outgoing) chat bubbles. Part of the theme so custom
/// themes can tint them with their accent.
@immutable
class MeshBubbleTheme extends ThemeExtension<MeshBubbleTheme> {
  final Color me;
  final Color meBorder;
  final Color meInk;

  const MeshBubbleTheme({
    required this.me,
    required this.meBorder,
    required this.meInk,
  });

  /// The dark bubble. The built-in light and dark themes pass their own.
  static const standard = MeshBubbleTheme(
    me: MeshPalette.me,
    meBorder: MeshPalette.meBorder,
    meInk: MeshPalette.meInk,
  );

  static MeshBubbleTheme of(BuildContext context) =>
      Theme.of(context).extension<MeshBubbleTheme>() ?? standard;

  @override
  MeshBubbleTheme copyWith({Color? me, Color? meBorder, Color? meInk}) {
    return MeshBubbleTheme(
      me: me ?? this.me,
      meBorder: meBorder ?? this.meBorder,
      meInk: meInk ?? this.meInk,
    );
  }

  @override
  MeshBubbleTheme lerp(MeshBubbleTheme? other, double t) {
    if (other == null) return this;
    return MeshBubbleTheme(
      me: Color.lerp(me, other.me, t)!,
      meBorder: Color.lerp(meBorder, other.meBorder, t)!,
      meInk: Color.lerp(meInk, other.meInk, t)!,
    );
  }
}

/// Shared helpers exposed via [MeshTheme.of].
class MeshTheme {
  MeshTheme._();

  static ThemeData dark() {
    const scheme = ColorScheme.dark(
      primary: Color(0xFFFFB39B),
      onPrimary: Color(0xFF36283D),
      primaryContainer: Color(0xFF55384A),
      onPrimaryContainer: Color(0xFFFFDBCF),
      secondary: Color(0xFFD4C0DA),
      onSecondary: Color(0xFF392C3F),
      secondaryContainer: Color(0xFF514356),
      onSecondaryContainer: Color(0xFFF0DCF5),
      tertiary: Color(0xFF8FD3CA),
      onTertiary: Color(0xFF003733),
      tertiaryContainer: Color(0xFF1F504C),
      onTertiaryContainer: Color(0xFFABF0E6),
      error: Color(0xFFFFB4AB),
      onError: Color(0xFF690005),
      errorContainer: Color(0xFF93000A),
      onErrorContainer: Color(0xFFFFDAD6),
      surface: Color(0xFF1A1320),
      onSurface: Color(0xFFF1E9F2),
      surfaceContainerLowest: Color(0xFF140E19),
      surfaceContainerLow: Color(0xFF211928),
      surfaceContainer: Color(0xFF261D2C),
      surfaceContainerHigh: Color(0xFF302636),
      surfaceContainerHighest: Color(0xFF3B3041),
      onSurfaceVariant: Color(0xFFCFC2D3),
      outline: Color(0xFF998C9D),
      outlineVariant: Color(0xFF4D4252),
      shadow: Color(0xFF000000),
      scrim: Color(0xFF000000),
      inverseSurface: Color(0xFFF1E9F2),
      onInverseSurface: Color(0xFF34293A),
      inversePrimary: Color(0xFF36283D),
    );
    return _build(
      scheme,
      Brightness.dark,
      MeshBubbleTheme(
        me: MeshPalette.me,
        meBorder: MeshPalette.meBorder,
        meInk: MeshPalette.meInk,
      ),
      MeshIconTheme.none,
      MeshMapTheme.standard,
    );
  }

  static ThemeData light() {
    const scheme = ColorScheme.light(
      primary: Color(0xFF36283D),
      onPrimary: Color(0xFFFFFFFF),
      primaryContainer: Color(0xFFFFB39B),
      onPrimaryContainer: Color(0xFF36283D),
      secondary: Color(0xFF6B5872),
      onSecondary: Color(0xFFFFFFFF),
      secondaryContainer: Color(0xFFEBDDEF),
      onSecondaryContainer: Color(0xFF2A1F30),
      tertiary: Color(0xFF2E6A65),
      onTertiary: Color(0xFFFFFFFF),
      tertiaryContainer: Color(0xFFBFEBE4),
      onTertiaryContainer: Color(0xFF00201D),
      error: Color(0xFFB3261E),
      onError: Color(0xFFFFFFFF),
      errorContainer: Color(0xFFF9DEDC),
      onErrorContainer: Color(0xFF410E0B),
      surface: Color(0xFFFBF8FB),
      onSurface: Color(0xFF1F1724),
      surfaceContainerLowest: Color(0xFFFFFFFF),
      surfaceContainerLow: Color(0xFFF5F0F5),
      surfaceContainer: Color(0xFFEFE9F0),
      surfaceContainerHigh: Color(0xFFE9E2EB),
      surfaceContainerHighest: Color(0xFFE2DAE4),
      onSurfaceVariant: Color(0xFF4E4354),
      outline: Color(0xFF7D7082),
      outlineVariant: Color(0xFFCFC4D2),
      shadow: Color(0xFF000000),
      scrim: Color(0xFF000000),
      inverseSurface: Color(0xFF34293A),
      onInverseSurface: Color(0xFFF6EEF7),
      inversePrimary: Color(0xFFFFB39B),
    );
    return _build(
      scheme,
      Brightness.light,
      MeshBubbleTheme(
        me: Color(0xFFFFB39B),
        meBorder: Color(0xFFFFB39B),
        meInk: Color(0xFF36283D),
      ),
      MeshIconTheme.none,
      MeshMapTheme.standard,
    );
  }

  /// Builds a full theme from a user's two-color [CustomTheme].
  ///
  /// Surfaces are stepped from the background toward the text color, so any
  /// background yields evenly separated cards, inputs and borders. Text is
  /// near-white on dark backgrounds and near-black on light ones. Status
  /// colors (warning, error, secondary) come from the stock theme of the
  /// same brightness so they keep their meaning.
  static ThemeData fromCustom(CustomTheme custom) {
    final dark = custom.isDark;
    final bg = custom.background;
    final accent = custom.accent;
    final ink = dark ? MeshPalette.ink : MeshPalette.lightInk;
    Color step(double t) => Color.lerp(bg, ink, t)!;
    Color onColor(Color c) =>
        isDarkColor(c) ? Colors.white : MeshPalette.lightInk;

    final base = (dark ? MeshTheme.dark() : MeshTheme.light()).colorScheme;
    final primaryContainer = Color.lerp(bg, accent, 0.4)!;
    final scheme = base.copyWith(
      primary: accent,
      onPrimary: onColor(accent),
      primaryContainer: primaryContainer,
      onPrimaryContainer: onColor(primaryContainer),
      surface: bg,
      onSurface: ink,
      surfaceContainerLowest: bg,
      surfaceContainerLow: step(dark ? 0.04 : 0.035),
      surfaceContainer: step(dark ? 0.04 : 0.035),
      surfaceContainerHigh: step(dark ? 0.08 : 0.07),
      surfaceContainerHighest: step(dark ? 0.13 : 0.11),
      onSurfaceVariant: step(dark ? 0.8 : 0.75),
      outline: step(dark ? 0.28 : 0.24),
      outlineVariant: step(dark ? 0.15 : 0.13),
      inverseSurface: ink,
      onInverseSurface: bg,
      inversePrimary: Color.lerp(accent, bg, 0.3),
    );

    final me = Color.lerp(bg, accent, dark ? 0.35 : 0.22)!;
    return _build(
      scheme,
      dark ? Brightness.dark : Brightness.light,
      MeshBubbleTheme(me: me, meBorder: accent, meInk: onColor(me)),
      MeshIconTheme(custom.icons),
      MeshMapTheme(accent: accent, tileTint: bg, followsTheme: true),
    );
  }

  static ThemeData _build(
    ColorScheme scheme,
    Brightness brightness,
    MeshBubbleTheme bubble,
    MeshIconTheme icons,
    MeshMapTheme map,
  ) {
    final baseText =
        Typography.material2021(
          platform: TargetPlatform.android,
          colorScheme: scheme,
        ).black.apply(
          bodyColor: scheme.onSurface,
          displayColor: scheme.onSurface,
          fontFamily: MeshFonts.sans,
          fontFamilyFallback: MeshFonts.sansFallback,
        );
    // Larger than Material's defaults, for reading at a glance outdoors.
    TextStyle? type(
      TextStyle? base,
      double size,
      double height,
      FontWeight weight, {
      double? tracking,
    }) => base?.copyWith(
      fontSize: size,
      height: height / size,
      fontWeight: weight,
      letterSpacing: tracking,
    );
    final textTheme = baseText.copyWith(
      titleLarge: type(
        baseText.titleLarge,
        22,
        28,
        FontWeight.w600,
        tracking: -0.2,
      ),
      titleMedium: type(baseText.titleMedium, 18, 24, FontWeight.w600),
      bodyLarge: type(baseText.bodyLarge, 18, 26, FontWeight.w400),
      bodyMedium: type(baseText.bodyMedium, 16, 22, FontWeight.w400),
      bodySmall: type(baseText.bodySmall, 14, 20, FontWeight.w400),
      labelLarge: type(baseText.labelLarge, 15, 20, FontWeight.w600),
      labelMedium: type(baseText.labelMedium, 14, 18, FontWeight.w500),
      labelSmall: type(baseText.labelSmall, 13, 16, FontWeight.w500),
    );

    // SettingsReveal uses surfaceContainerHighest, so inactive slider tracks and
    // drag bubbles need a distinct step toward onSurfaceVariant / inverseSurface
    // to stay legible inside both MeshCard and SettingsReveal.
    final sliderInactiveTrack = Color.lerp(
      scheme.surfaceContainerHighest,
      scheme.onSurfaceVariant,
      brightness == Brightness.dark ? 0.42 : 0.54,
    )!;
    final sliderInactiveTick = Color.lerp(
      sliderInactiveTrack,
      scheme.onSurface,
      0.7,
    )!;
    final sliderActiveTick = Color.lerp(
      scheme.primary,
      scheme.onPrimary,
      0.65,
    )!;

    return ThemeData(
      useMaterial3: true,
      extensions: [bubble, icons, map],
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
      canvasColor: scheme.surface,
      fontFamily: MeshFonts.sans,
      fontFamilyFallback: MeshFonts.sansFallback,
      textTheme: textTheme,
      visualDensity: VisualDensity.standard,
      dividerColor: scheme.outlineVariant,
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant,
        thickness: 1,
        space: 1,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          fontFamily: MeshFonts.sans,
          fontFamilyFallback: MeshFonts.sansFallback,
          fontSize: 22,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.2,
          color: scheme.onSurface,
        ),
        iconTheme: IconThemeData(color: scheme.onSurface),
        shape: Border(
          bottom: BorderSide(color: scheme.outlineVariant, width: 1),
        ),
      ),
      cardTheme: CardThemeData(
        color: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(MeshRadii.md),
          side: BorderSide(color: scheme.outlineVariant, width: 1),
        ),
        margin: const EdgeInsets.symmetric(vertical: 6, horizontal: 0),
      ),
      listTileTheme: ListTileThemeData(
        iconColor: scheme.onSurfaceVariant,
        textColor: scheme.onSurface,
        tileColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(MeshRadii.md),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: scheme.primary,
        foregroundColor: scheme.onPrimary,
        elevation: 0,
        focusElevation: 0,
        hoverElevation: 0,
        highlightElevation: 2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(MeshRadii.md),
        ),
        extendedTextStyle: const TextStyle(
          fontFamily: MeshFonts.sans,
          fontFamilyFallback: MeshFonts.sansFallback,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.2,
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: scheme.primary,
          foregroundColor: scheme.onPrimary,
          elevation: 0,
          minimumSize: const Size(64, 56),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(MeshRadii.sm),
          ),
          textStyle: const TextStyle(
            fontFamily: MeshFonts.sans,
            fontFamilyFallback: MeshFonts.sansFallback,
            fontWeight: FontWeight.w600,
            fontSize: 15,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: scheme.onSurface,
          side: BorderSide(color: scheme.outline),
          minimumSize: const Size(64, 48),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(MeshRadii.sm),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: scheme.primary,
          minimumSize: const Size(64, 48),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(MeshRadii.sm),
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerHigh,
        hintStyle: TextStyle(color: scheme.onSurfaceVariant),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 12,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(MeshRadii.md),
          borderSide: BorderSide(color: scheme.outline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(MeshRadii.md),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(MeshRadii.md),
          borderSide: BorderSide(color: scheme.primary, width: 1.5),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        side: BorderSide(color: scheme.outlineVariant),
        labelStyle: TextStyle(
          fontFamily: MeshFonts.sans,
          fontFamilyFallback: MeshFonts.sansFallback,
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: scheme.onSurfaceVariant,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(MeshRadii.xs),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        indicatorColor: scheme.primary,
        indicatorShape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(MeshRadii.md),
        ),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontFamily: MeshFonts.sans,
            fontFamilyFallback: MeshFonts.sansFallback,
            fontSize: 12,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            letterSpacing: 0.1,
            color: selected ? scheme.onPrimary : scheme.onSurfaceVariant,
          );
        }),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return IconThemeData(
            color: selected ? scheme.onPrimary : scheme.onSurfaceVariant,
            size: 22,
          );
        }),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        modalBackgroundColor: scheme.surfaceContainerLow,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(MeshRadii.lg),
          ),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(MeshRadii.lg),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: scheme.surfaceContainerHigh,
        contentTextStyle: TextStyle(color: scheme.onSurface, fontSize: 16),
        actionTextColor: scheme.onSurface,
        disabledActionTextColor: scheme.onSurfaceVariant,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(MeshRadii.md),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: scheme.surfaceContainerHigh,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(MeshRadii.md),
        ),
      ),
      iconTheme: IconThemeData(color: scheme.onSurfaceVariant, size: 22),
      splashFactory: InkRipple.splashFactory,
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          selectedBackgroundColor: scheme.primary.withValues(alpha: 0.16),
          selectedForegroundColor: scheme.primary,
          side: BorderSide(color: scheme.outlineVariant),
          textStyle: const TextStyle(
            fontFamily: MeshFonts.sans,
            fontFamilyFallback: MeshFonts.sansFallback,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? scheme.onPrimary
              : scheme.onSurfaceVariant,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? scheme.primary
              : scheme.surfaceContainerHighest,
        ),
        trackOutlineColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? Colors.transparent
              : scheme.outline,
        ),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: scheme.primary,
        inactiveTrackColor: sliderInactiveTrack,
        disabledActiveTrackColor: scheme.onSurface.withValues(alpha: 0.38),
        disabledInactiveTrackColor: sliderInactiveTrack.withValues(alpha: 0.38),
        activeTickMarkColor: sliderActiveTick,
        inactiveTickMarkColor: sliderInactiveTick,
        thumbColor: scheme.primary,
        disabledThumbColor: scheme.onSurface.withValues(alpha: 0.38),
        overlayColor: scheme.primary.withValues(alpha: 0.12),
        valueIndicatorColor: scheme.inverseSurface,
        valueIndicatorTextStyle: TextStyle(
          fontFamily: MeshFonts.mono,
          fontFamilyFallback: MeshFonts.monoFallback,
          color: scheme.onInverseSurface,
          fontSize: 12,
        ),
        trackHeight: 3,
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: scheme.primary,
        unselectedLabelColor: scheme.onSurfaceVariant,
        indicatorColor: scheme.primary,
        dividerColor: scheme.outlineVariant,
        labelStyle: const TextStyle(
          fontFamily: MeshFonts.sans,
          fontFamilyFallback: MeshFonts.sansFallback,
          fontSize: 13.5,
          fontWeight: FontWeight.w700,
        ),
        unselectedLabelStyle: const TextStyle(
          fontFamily: MeshFonts.sans,
          fontFamilyFallback: MeshFonts.sansFallback,
          fontSize: 13.5,
          fontWeight: FontWeight.w500,
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: scheme.primary,
        linearTrackColor: scheme.surfaceContainerHigh,
        circularTrackColor: Colors.transparent,
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(MeshRadii.sm),
          border: Border.all(color: scheme.outline),
        ),
        textStyle: TextStyle(color: scheme.onSurface, fontSize: 12),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: scheme.primary,
          foregroundColor: scheme.onPrimary,
          minimumSize: const Size(64, 56),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(MeshRadii.sm),
          ),
          textStyle: const TextStyle(
            fontFamily: MeshFonts.sans,
            fontFamilyFallback: MeshFonts.sansFallback,
            fontWeight: FontWeight.w600,
            fontSize: 15,
          ),
        ),
      ),
    );
  }

  /// Mono text style — sizes default to the body size Inter is using.
  static TextStyle mono({
    double? fontSize,
    FontWeight? fontWeight,
    Color? color,
    double? letterSpacing,
  }) {
    return TextStyle(
      fontFamily: MeshFonts.mono,
      fontFamilyFallback: MeshFonts.monoFallback,
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      letterSpacing: letterSpacing ?? 0.2,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
  }

  /// Serif display style.
  static TextStyle display({
    double? fontSize,
    FontWeight? fontWeight,
    Color? color,
    double? letterSpacing,
  }) {
    return TextStyle(
      fontFamily: MeshFonts.display,
      fontFamilyFallback: MeshFonts.displayFallback,
      fontSize: fontSize,
      fontWeight: fontWeight ?? FontWeight.w400,
      color: color,
      letterSpacing: letterSpacing ?? -0.2,
    );
  }

  /// Section-accent / chip label — sans for legibility, with light tracking
  /// to keep the "label" feel that section headers rely on.
  static TextStyle accentLabel({Color? color, double? fontSize}) {
    return TextStyle(
      fontFamily: MeshFonts.sans,
      fontFamilyFallback: MeshFonts.sansFallback,
      fontSize: fontSize ?? 11,
      fontWeight: FontWeight.w700,
      letterSpacing: 0.6,
      color: color,
    );
  }

  /// Color-emoji style with platform fallbacks and stable vertical metrics.
  static TextStyle emoji({double fontSize = 28}) {
    return TextStyle(
      fontFamily: MeshFonts.emoji,
      fontFamilyFallback: MeshFonts.emojiFallback,
      fontSize: fontSize,
      height: 1,
    );
  }

  /// Color-code an SNR value for consistency across the app.
  static Color snrColor(num? snr, {required bool blocked}) {
    if (blocked) return MeshPalette.alert;
    if (snr == null) return MeshPalette.ink3;
    if (snr > -5) return MeshPalette.signal;
    if (snr > -12) return MeshPalette.warn;
    return MeshPalette.alert;
  }
}
