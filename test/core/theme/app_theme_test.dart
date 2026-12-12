import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:animewitcher/core/theme/app_theme.dart';

void main() {
  test('dark SnackBars use the application surface colors', () {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: AppTheme.primary,
      brightness: Brightness.dark,
    );
    final theme = AppTheme.snackBarThemeFor(colorScheme);

    expect(theme.backgroundColor, AppTheme.surface);
    expect(theme.contentTextStyle?.color, AppTheme.onSurface);
  });

  test(
    'light SnackBars use nearby surface colors instead of inverse colors',
    () {
      final colorScheme = ColorScheme.fromSeed(seedColor: AppTheme.lightCoral);
      final theme = AppTheme.snackBarThemeFor(colorScheme);

      expect(theme.backgroundColor, colorScheme.surfaceContainerHigh);
      expect(theme.contentTextStyle?.color, colorScheme.onSurface);
    },
  );
  test('AnimeWitcher accent is the fixed app accent in dark and light themes', () {
    const dynamicBlue = ColorScheme.dark(primary: Color(0xFF448AFF));
    final darkTheme = AppTheme.createDarkTheme(dynamicBlue);
    final lightTheme = AppTheme.createLightTheme(null);

    expect(AppTheme.animeWitcherAccent, const Color(0xFFEEC60A));
    expect(darkTheme.colorScheme.primary, AppTheme.animeWitcherAccent);
    expect(darkTheme.colorScheme.secondary, AppTheme.animeWitcherAccent);
    expect(lightTheme.colorScheme.primary, AppTheme.animeWitcherAccent);
    expect(lightTheme.colorScheme.secondary, AppTheme.animeWitcherAccent);
  });

  test(
    'dark heading and menu text styles use warm onSurface instead of pure white',
    () {
      for (final theme in [
        AppTheme.createDarkTheme(null),
        AppTheme.createPaletteTheme(AppTheme.oceanPalette),
      ]) {
        final onSurface = theme.colorScheme.onSurface;
        expect(onSurface, AppTheme.darkWarmOnSurface);
        expect(onSurface, isNot(Colors.white));
        expect(onSurface, isNot(const Color(0xFFF9FAFB)));

        final styles = <TextStyle?>[
          theme.textTheme.displayLarge,
          theme.textTheme.displayMedium,
          theme.textTheme.displaySmall,
          theme.textTheme.headlineLarge,
          theme.textTheme.headlineMedium,
          theme.textTheme.headlineSmall,
          theme.textTheme.titleLarge,
          theme.textTheme.titleMedium,
          theme.textTheme.titleSmall,
          theme.textTheme.labelLarge,
          theme.dialogTheme.titleTextStyle,
          theme.appBarTheme.titleTextStyle,
        ];
        for (final style in styles) {
          expect(style?.color, onSurface);
        }
      }
    },
  );
}
