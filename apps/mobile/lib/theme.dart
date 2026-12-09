// Flutter 3.35 compatibility: retain the pre-extraction Material entrypoint.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

abstract final class GoColors {
  static const background = Color(0xFF171816);
  static const surface = Color(0xFF20211E);
  static const panel = Color(0xFF272824);
  static const border = Color(0xFF393A33);
  static const amber = Color(0xFFE3B36C);
  static const text = Color(0xFFECE9DF);
  static const muted = Color(0xFFAAA99E);
  static const green = Color(0xFFA5C5A0);
}

ThemeData buildGoTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: GoColors.amber,
    brightness: Brightness.dark,
    surface: GoColors.surface,
    primary: GoColors.amber,
    onPrimary: const Color(0xFF322614),
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: GoColors.background,
    dividerColor: GoColors.border,
    textTheme: Typography.material2021(
      platform: TargetPlatform.android,
      colorScheme: scheme,
    ).white.apply(bodyColor: GoColors.text, displayColor: GoColors.text),
    appBarTheme: const AppBarTheme(
      backgroundColor: GoColors.background,
      surfaceTintColor: Colors.transparent,
      centerTitle: false,
    ),
    cardTheme: CardThemeData(
      color: GoColors.surface,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: GoColors.border),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: GoColors.background,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: GoColors.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: GoColors.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: GoColors.amber),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(44, 46),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(44, 44),
        side: const BorderSide(color: GoColors.border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
    tooltipTheme: const TooltipThemeData(
      waitDuration: Duration(milliseconds: 400),
    ),
  );
}
