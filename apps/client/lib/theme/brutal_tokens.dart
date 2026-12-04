import 'package:flutter/material.dart';

/// Neobrutalism design tokens — lihat docs/DESIGN.md.
class BrutalColors {
  static const paper = Color(0xFFFFFDF5);
  static const paperAlt = Color(0xFFF3EFE0);
  static const stage = Color(0xFF0F0F12);
  static const ink = Color(0xFF0A0A0A);
  static const white = Color(0xFFFFFFFF);
  static const yellow = Color(0xFFFFE500);
  static const magenta = Color(0xFFFF3B7F);
  static const mint = Color(0xFF00E599);
  static const blue = Color(0xFF4D96FF);
  static const orange = Color(0xFFFF7A00);
  static const danger = Color(0xFFFF4D4D);
}

class BrutalTokens {
  static const thin = 2.0;
  static const stroke = 3.0;
  static const heavy = 4.0;
  static const radiusCard = Radius.circular(6);
  static const radiusBadge = Radius.circular(2);
  static const pressOffset = Offset(2, 2);
  static const elevatedOffset = Offset(4, 4);
  static const sheetOffset = Offset(6, 6);
  static const pressDuration = Duration(milliseconds: 80);

  static const bodyFont = 'Space Grotesk';
  static const monoFont = 'JetBrains Mono';

  static List<BoxShadow> get elevated => const [
        BoxShadow(
          offset: elevatedOffset,
          color: BrutalColors.ink,
          blurRadius: 0,
          spreadRadius: 0,
        ),
      ];

  static List<BoxShadow> get sheet => const [
        BoxShadow(
          offset: sheetOffset,
          color: BrutalColors.ink,
          blurRadius: 0,
          spreadRadius: 0,
        ),
      ];

  static TextStyle get mono => const TextStyle(
        fontFamily: monoFont,
        fontWeight: FontWeight.w700,
        fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
      );

  static TextStyle get display => const TextStyle(
        fontFamily: bodyFont,
        fontWeight: FontWeight.w800,
        letterSpacing: 0.6,
      );
}

class BrutalTheme {
  static ThemeData get light {
    const bodyFont = BrutalTokens.bodyFont;
    return ThemeData(
      useMaterial3: true,
      scaffoldBackgroundColor: BrutalColors.paper,
      colorScheme: const ColorScheme.light(
        primary: BrutalColors.yellow,
        secondary: BrutalColors.magenta,
        surface: BrutalColors.paper,
        onSurface: BrutalColors.ink,
        error: BrutalColors.danger,
      ),
      fontFamily: bodyFont,
      textTheme: const TextTheme(
        displayLarge: TextStyle(
          fontFamily: bodyFont,
          fontSize: 40,
          fontWeight: FontWeight.w800,
          letterSpacing: -1,
          color: BrutalColors.ink,
        ),
        titleLarge: TextStyle(
          fontFamily: bodyFont,
          fontSize: 22,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.4,
          color: BrutalColors.ink,
        ),
        titleMedium: TextStyle(
          fontFamily: bodyFont,
          fontSize: 16,
          fontWeight: FontWeight.w700,
          color: BrutalColors.ink,
        ),
        bodyMedium: TextStyle(
          fontFamily: bodyFont,
          fontSize: 14,
          fontWeight: FontWeight.w500,
          color: BrutalColors.ink,
        ),
        labelLarge: TextStyle(
          fontFamily: bodyFont,
          fontSize: 14,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.6,
          color: BrutalColors.ink,
        ),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: BrutalColors.paper,
        foregroundColor: BrutalColors.ink,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),
    );
  }
}

enum BrutalVariant { primary, danger, mint, blue, ghost }

extension BrutalVariantColor on BrutalVariant {
  Color get color => switch (this) {
        BrutalVariant.primary => BrutalColors.yellow,
        BrutalVariant.danger => BrutalColors.magenta,
        BrutalVariant.mint => BrutalColors.mint,
        BrutalVariant.blue => BrutalColors.blue,
        BrutalVariant.ghost => BrutalColors.paperAlt,
      };
}
