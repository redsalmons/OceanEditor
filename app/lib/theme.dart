import 'package:flutter/material.dart';

/// Design tokens from the OceanDiary design blueprint (light / OLED dark).
@immutable
class OdTokens extends ThemeExtension<OdTokens> {
  const OdTokens({
    required this.bgCanvas,
    required this.bgSurface,
    required this.bgElevated,
    required this.bgGlass,
    required this.bgHover,
    required this.bgActive,
    required this.textPrimary,
    required this.textSecondary,
    required this.textTertiary,
    required this.accent,
    required this.borderSubtle,
    required this.danger,
  });

  final Color bgCanvas, bgSurface, bgElevated, bgGlass, bgHover, bgActive;
  final Color textPrimary, textSecondary, textTertiary, accent, borderSubtle, danger;

  static const OdTokens light = OdTokens(
    bgCanvas: Color(0xFFFFFFFF),
    bgSurface: Color(0xFFF6F7F9),
    bgElevated: Color(0xFFFFFFFF),
    bgGlass: Color(0xD1FFFFFF),
    bgHover: Color(0x0A000000),
    bgActive: Color(0x142563EB),
    textPrimary: Color(0xFF18191C),
    textSecondary: Color(0xFF646A73),
    textTertiary: Color(0xFF9AA0A6),
    accent: Color(0xFF2563EB),
    borderSubtle: Color(0x0F000000),
    danger: Color(0xFFEF4444),
  );

  static const OdTokens dark = OdTokens(
    bgCanvas: Color(0xFF141519),
    bgSurface: Color(0xFF0C0D10),
    bgElevated: Color(0xFF1C1E24),
    bgGlass: Color(0xD1141519),
    bgHover: Color(0x0FFFFFFF),
    bgActive: Color(0x263B82F6),
    textPrimary: Color(0xFFF3F4F6),
    textSecondary: Color(0xFF9CA3AF),
    textTertiary: Color(0xFF6B7280),
    accent: Color(0xFF3B82F6),
    borderSubtle: Color(0x14FFFFFF),
    danger: Color(0xFFF87171),
  );

  @override
  OdTokens copyWith() => this;

  @override
  OdTokens lerp(ThemeExtension<OdTokens>? other, double t) => t < 0.5 ? this : (other as OdTokens? ?? this);
}

extension OdTheme on BuildContext {
  OdTokens get od => Theme.of(this).extension<OdTokens>()!;
}

const List<String> kFontFallback = <String>['PingFang SC', 'Hiragino Sans GB', 'Microsoft YaHei', 'sans-serif'];

/// Monospace stack: macOS (Menlo), Windows (Cascadia Mono / Consolas), then CJK fallback for mixed text.
const List<String> kMonoFallback = <String>['Menlo', 'Cascadia Mono', 'Consolas', 'monospace', ...kFontFallback];

ThemeData buildTheme(Brightness b) {
  final OdTokens t = b == Brightness.light ? OdTokens.light : OdTokens.dark;
  final ColorScheme scheme = ColorScheme.fromSeed(seedColor: t.accent, brightness: b).copyWith(
    primary: t.accent,
    surface: t.bgSurface,
    error: t.danger,
  );
  return ThemeData(
    useMaterial3: true,
    brightness: b,
    colorScheme: scheme,
    scaffoldBackgroundColor: t.bgCanvas,
    canvasColor: t.bgSurface,
    fontFamilyFallback: kFontFallback,
    dividerColor: t.borderSubtle,
    extensions: <ThemeExtension<dynamic>>[t],
    textTheme: Typography.material2021().black.apply(fontFamilyFallback: kFontFallback).apply(
          bodyColor: t.textPrimary,
          displayColor: t.textPrimary,
        ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: t.bgElevated,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: t.borderSubtle)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: t.borderSubtle)),
    ),
    dialogTheme: DialogThemeData(backgroundColor: t.bgElevated, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18))),
  );
}
