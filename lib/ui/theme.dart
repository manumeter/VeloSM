import 'package:flutter/material.dart';

/// The two colors of the app icon.
const ink = Color(0xFF0B0B0D);
const cream = Color(0xFFFCE79A);

ThemeData appTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final base = ColorScheme.fromSeed(seedColor: cream, brightness: brightness);
  final scheme = dark
      ? base.copyWith(
          primary: cream,
          onPrimary: ink,
          primaryContainer: const Color(0xFF3B3417),
          onPrimaryContainer: cream,
          secondaryContainer: const Color(0xFF3B3417),
          onSecondaryContainer: cream,
          surface: ink,
          surfaceContainerLowest: Colors.black,
          surfaceContainerLow: const Color(0xFF141416),
          surfaceContainer: const Color(0xFF19191B),
          surfaceContainerHigh: const Color(0xFF212123),
          surfaceContainerHighest: const Color(0xFF2B2B2D),
        )
      : base.copyWith(
          primary: ink,
          onPrimary: cream,
          primaryContainer: cream,
          onPrimaryContainer: ink,
          secondaryContainer: cream,
          onSecondaryContainer: ink,
          surface: const Color(0xFFFFFCF3),
          surfaceContainerLowest: Colors.white,
          surfaceContainerLow: const Color(0xFFFBF6E6),
          surfaceContainer: const Color(0xFFF7F1DE),
          surfaceContainerHigh: const Color(0xFFF3ECD5),
          surfaceContainerHighest: const Color(0xFFEEE6CB),
        );
  return ThemeData(
    colorScheme: scheme,
    appBarTheme: const AppBarTheme(
        backgroundColor: ink, foregroundColor: cream, scrolledUnderElevation: 0),
    tabBarTheme: TabBarThemeData(
        labelColor: scheme.primary, indicatorColor: scheme.primary),
    floatingActionButtonTheme:
        const FloatingActionButtonThemeData(backgroundColor: cream, foregroundColor: ink),
  );
}
