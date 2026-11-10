import 'package:flutter/material.dart';

/// 電影感深色主題: 近黑背景 + 海報色主導, 圓角 16, 大量留白與毛玻璃導航列
class AppTheme {
  static const bg = Color(0xFF0B0B10);
  static const surface = Color(0xFF16161E);
  static const accent = Color(0xFF6C5CE7);
  static const accent2 = Color(0xFF00D2FF);
  static ThemeData get dark => ThemeData(
    brightness: Brightness.dark, scaffoldBackgroundColor: bg,
    colorScheme: const ColorScheme.dark(primary: accent, secondary: accent2, surface: surface),
    appBarTheme: const AppBarTheme(backgroundColor: Colors.transparent, elevation: 0),
    cardTheme: CardThemeData(color: surface, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: surface.withOpacity(0.92), indicatorColor: accent.withOpacity(0.25)),
    useMaterial3: true,
  );
  static const posterRadius = BorderRadius.all(Radius.circular(12));
  static const gradient = LinearGradient(colors: [accent, accent2]);
}
