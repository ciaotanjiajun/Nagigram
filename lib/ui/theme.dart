import 'package:flutter/material.dart';

const Color kBrandSeed = Color(0xFF8B5CF6);

/// 关闭动态取色或系统取色不可用时回退品牌紫；开启且取到系统强调色时沿用系统种子。
Color resolveThemeSeed({required bool dynamicColor, Color? systemAccent}) {
  if (dynamicColor && systemAccent != null) return systemAccent;
  return kBrandSeed;
}

const List<Color> kAvatarPalette = [
  Color(0xFFD96B6B),
  Color(0xFFD65DB1),
  Color(0xFFA66BD6),
  Color(0xFF7B7FE0),
  Color(0xFF5B8DEF),
  Color(0xFF4BA3E3),
  Color(0xFF3FA7A3),
  Color(0xFF4CAF7D),
  Color(0xFF9BBF57),
  Color(0xFFD9A441),
  Color(0xFFDB8554),
];

Color avatarColorFor(String name) {
  if (name.isEmpty) return kAvatarPalette.first;
  final hash = name.runes.fold<int>(0, (a, b) => (a * 31 + b) & 0x7fffffff);
  return kAvatarPalette[hash % kAvatarPalette.length];
}

ThemeData buildAppTheme(Brightness brightness, {Color seedColor = kBrandSeed}) {
  final scheme = ColorScheme.fromSeed(
    seedColor: seedColor,
    brightness: brightness,
    dynamicSchemeVariant: DynamicSchemeVariant.tonalSpot,
  );
  final base = ThemeData(useMaterial3: true, colorScheme: scheme);

  OutlineInputBorder border(Color color, double width) => OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: color, width: width),
      );

  return base.copyWith(
    scaffoldBackgroundColor: scheme.surface,
    textTheme: base.textTheme.apply(
      fontFamilyFallback: const ['Microsoft YaHei UI', 'Microsoft YaHei', 'Segoe UI', 'Noto Sans SC'],
    ),
    dividerTheme: DividerThemeData(
      color: scheme.outlineVariant.withValues(alpha: 0.45),
      thickness: 1,
      space: 1,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
      border: border(Colors.transparent, 0),
      enabledBorder: border(Colors.transparent, 0),
      focusedBorder: border(scheme.primary, 1.6),
      errorBorder: border(scheme.error, 1.2),
      focusedErrorBorder: border(scheme.error, 1.6),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      labelStyle: TextStyle(color: scheme.onSurfaceVariant),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 46),
        padding: const EdgeInsets.symmetric(horizontal: 22),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 46),
        padding: const EdgeInsets.symmetric(horizontal: 22),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        side: BorderSide(color: scheme.outlineVariant),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    dialogTheme: DialogThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    ),
    chipTheme: base.chipTheme.copyWith(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.6)),
    ),
  );
}