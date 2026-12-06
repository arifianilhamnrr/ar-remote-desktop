import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';

/// Refined precision design tokens — flat surfaces, disciplined color budget,
/// crisp tabular figures, zero blur, and zero heavy shadow overdraw.
class BrutalColors {
  // Light utility surfaces (Discovery, Settings, Sheets)
  static const paper = Color(0xFFF7F7F5);
  static const paperAlt = Color(0xFFEFEFEB);
  static const white = Color(0xFFFFFFFF);
  static const borderSubtle = Color(0xFFDCDCD6);
  static const borderStrong = Color(0xFFC5C5BE);

  // True-black OLED Stage surfaces (Video Mirror & Remote Workspace)
  static const stage = Color(0xFF000000);
  static const stageSurface = Color(0xFF121215);
  static const stageRaised = Color(0xFF1D1D22);
  static const stageBorder = Color(0xFF2B2B31);
  static const stageText = Color(0xFFF4F4F5);
  static const stageMuted = Color(0xFFA1A1AA);

  // Typography ink
  static const ink = Color(0xFF111113);
  static const inkMuted = Color(0xFF5C5C62);

  // Disciplined semantic accents (used sparingly on status & primary state)
  static const yellow = Color(0xFFF5C518); // Focused highlight / zoom
  static const magenta = Color(0xFFDB2777); // Live recording tag
  static const mint = Color(0xFF16A34A); // Connected / active positive
  static const blue = Color(0xFF2563EB); // Interactive selection / accent
  static const orange = Color(0xFFD97706); // Attention / warning
  static const danger = Color(0xFFDC2626); // Destructive / stop / lock

  // Quiet semantic tints for status pills (high contrast dark text on soft fill)
  static const mintSoft = Color(0xFFDCFCE7);
  static const mintInk = Color(0xFF14532D);
  static const yellowSoft = Color(0xFFFEF3C7);
  static const yellowInk = Color(0xFF78350F);
  static const blueSoft = Color(0xFFDBEAFE);
  static const blueInk = Color(0xFF1E3A8A);
  static const dangerSoft = Color(0xFFFEE2E2);
  static const dangerInk = Color(0xFF7F1D1D);
}

class BrutalTokens {
  static const thin = 1.0;
  static const stroke = 1.25;
  static const heavy = 2.0;
  static const radiusCard = Radius.circular(8);
  static const radiusBadge = Radius.circular(5);
  static const pressOffset = Offset(0, 0);
  static const elevatedOffset = Offset(0, 1);
  static const sheetOffset = Offset(0, 2);
  static const pressDuration = Duration(milliseconds: 60);

  static const bodyFont = 'Space Grotesk';
  static const monoFont = 'JetBrains Mono';

  /// On iOS, use native static system typography (`.SF Pro` / `Menlo`) to avoid
  /// Impeller variable-font (`fvar`/`gvar`) glyph-atlas thrashing during scroll.
  static bool get _useNativeIosTypography =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  static String? get resolvedBodyFont =>
      _useNativeIosTypography ? null : bodyFont;

  static String get resolvedMonoFont =>
      _useNativeIosTypography ? 'Menlo' : monoFont;

  static String get typographyLabel =>
      _useNativeIosTypography ? 'SF Pro / Menlo' : '$bodyFont / $monoFont';

  /// Flat zero-blur elevation token kept for API/test compatibility.
  static List<BoxShadow> get elevated => const [
        BoxShadow(
          offset: elevatedOffset,
          color: Color(0x14000000),
          blurRadius: 0,
          spreadRadius: 0,
        ),
      ];

  static List<BoxShadow> get sheet => const [
        BoxShadow(
          offset: sheetOffset,
          color: Color(0x1A000000),
          blurRadius: 0,
          spreadRadius: 0,
        ),
      ];

  static TextStyle get mono => TextStyle(
        fontFamily: resolvedMonoFont,
        fontWeight: FontWeight.w600,
        fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
      );

  static TextStyle get display => TextStyle(
        fontFamily: resolvedBodyFont,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.2,
      );
}

class BrutalTheme {
  static final ThemeData _lightIos = _buildLight(bodyFont: null);
  static final ThemeData _lightDefault =
      _buildLight(bodyFont: BrutalTokens.bodyFont);

  static ThemeData get light =>
      BrutalTokens._useNativeIosTypography ? _lightIos : _lightDefault;

  static ThemeData _buildLight({required String? bodyFont}) {
    return ThemeData(
      useMaterial3: true,
      scaffoldBackgroundColor: BrutalColors.paper,
      colorScheme: const ColorScheme.light(
        primary: BrutalColors.ink,
        secondary: BrutalColors.blue,
        surface: BrutalColors.paper,
        onSurface: BrutalColors.ink,
        error: BrutalColors.danger,
      ),
      fontFamily: bodyFont,
      textTheme: TextTheme(
        displayLarge: TextStyle(
          fontFamily: bodyFont,
          fontSize: 32,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.8,
          color: BrutalColors.ink,
        ),
        titleLarge: TextStyle(
          fontFamily: bodyFont,
          fontSize: 18,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.2,
          color: BrutalColors.ink,
        ),
        titleMedium: TextStyle(
          fontFamily: bodyFont,
          fontSize: 14.5,
          fontWeight: FontWeight.w600,
          color: BrutalColors.ink,
        ),
        bodyMedium: TextStyle(
          fontFamily: bodyFont,
          fontSize: 13.5,
          fontWeight: FontWeight.w400,
          height: 1.4,
          color: BrutalColors.inkMuted,
        ),
        labelLarge: TextStyle(
          fontFamily: bodyFont,
          fontSize: 13,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.25,
          color: BrutalColors.ink,
        ),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: BrutalColors.paper,
        foregroundColor: BrutalColors.ink,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      dividerTheme: const DividerThemeData(
        color: BrutalColors.borderSubtle,
        thickness: 1,
        space: 1,
      ),
    );
  }
}

enum BrutalVariant {
  primary,
  danger,
  mint,
  blue,
  ghost;

  Color get color => switch (this) {
        BrutalVariant.primary => BrutalColors.ink,
        BrutalVariant.danger => BrutalColors.danger,
        BrutalVariant.mint => BrutalColors.mint,
        BrutalVariant.blue => BrutalColors.blue,
        BrutalVariant.ghost => BrutalColors.white,
      };

  Color get foreground => switch (this) {
        BrutalVariant.primary => BrutalColors.white,
        BrutalVariant.danger => BrutalColors.white,
        BrutalVariant.mint => BrutalColors.white,
        BrutalVariant.blue => BrutalColors.white,
        BrutalVariant.ghost => BrutalColors.ink,
      };

  Color get darkColor => switch (this) {
        BrutalVariant.primary => BrutalColors.white,
        BrutalVariant.danger => BrutalColors.danger,
        BrutalVariant.mint => BrutalColors.mint,
        BrutalVariant.blue => BrutalColors.blue,
        BrutalVariant.ghost => BrutalColors.stageRaised,
      };

  Color get darkForeground => switch (this) {
        BrutalVariant.primary => BrutalColors.ink,
        BrutalVariant.danger => BrutalColors.white,
        BrutalVariant.mint => BrutalColors.white,
        BrutalVariant.blue => BrutalColors.white,
        BrutalVariant.ghost => BrutalColors.stageText,
      };
}
