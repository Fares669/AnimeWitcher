import 'dart:math' as math;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/theme/theme_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  test('every theme is found again by its saved name', () {
    for (final style in AppThemeStyle.values) {
      expect(AppThemeStyle.fromName(style.name), style);
    }
  });

  testWidgets('light unfilled action labels stay readable on cream surfaces', (
    tester,
  ) async {
    final theme = AppTheme.createLightTheme(null);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: Column(
            children: [
              OutlinedButton(onPressed: () {}, child: const Text('تنزيلات')),
              TextButton(onPressed: () {}, child: const Text('عرض الكل')),
            ],
          ),
        ),
      ),
    );
    for (final label in ['تنزيلات', 'عرض الكل']) {
      final foreground = DefaultTextStyle.of(tester.element(find.text(label)))
          .style
          .color!;
      expect(
        _contrast(foreground, theme.scaffoldBackgroundColor),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrast(foreground, theme.colorScheme.surfaceContainerHighest),
        greaterThanOrEqualTo(4.5),
      );
    }
    expect(
      _contrast(
        theme.snackBarTheme.actionTextColor!,
        theme.snackBarTheme.backgroundColor!,
      ),
      greaterThanOrEqualTo(4.5),
    );
    // Filled controls retain the original gold/black identity.
    expect(theme.colorScheme.primary, AppTheme.animeWitcherAccent);
    expect(theme.colorScheme.onPrimary, Colors.black);
  });

  test('every tinted theme draws in its own accent', () {
    for (final style in AppThemeStyle.values) {
      final palette = AppTheme.paletteFor(style);
      if (palette == null) continue;
      final theme = AppTheme.darkThemeFor(style, null);
      expect(theme.colorScheme.primary, palette.accent, reason: style.name);
      expect(theme.scaffoldBackgroundColor, palette.background);
      expect(theme.brightness, Brightness.dark, reason: style.name);
      expect(style.swatch, palette.accent);
    }
  });

  test('text stays readable in every tinted theme', () {
    for (final style in AppThemeStyle.values) {
      final palette = AppTheme.paletteFor(style);
      if (palette == null) continue;
      // Labels on the accent, like a selected chip or a filled button.
      expect(
        _contrast(palette.accent, palette.onAccent),
        greaterThanOrEqualTo(4.5),
        reason: '${style.name}: text on the accent',
      );
      // Muted text on the page.
      expect(
        _contrast(palette.muted, palette.background),
        greaterThanOrEqualTo(4.5),
        reason: '${style.name}: muted text',
      );
      // A chosen item's text on its fill.
      expect(
        _contrast(palette.onSelected, palette.selected),
        greaterThanOrEqualTo(4.5),
        reason: '${style.name}: selected text',
      );
    }
  });

  test('tinted component surfaces and selection colors follow the palette', () {
    for (final style in AppThemeStyle.values) {
      final palette = AppTheme.paletteFor(style);
      if (palette == null) continue;
      final theme = AppTheme.darkThemeFor(style, null);

      expect(
        theme.popupMenuTheme.color,
        palette.surfaceHighest,
        reason: '${style.name}: popup surface',
      );
      expect(
        theme.menuTheme.style?.backgroundColor?.resolve(<WidgetState>{}),
        palette.surfaceHighest,
        reason: '${style.name}: menu surface',
      );
      expect(
        theme.chipTheme.backgroundColor,
        palette.surface,
        reason: '${style.name}: chip surface',
      );
      expect(
        theme.chipTheme.selectedColor,
        palette.accent.withValues(alpha: 0.18),
        reason: '${style.name}: selected chip',
      );
      expect(
        theme.chipTheme.secondaryLabelStyle?.color,
        palette.accent,
        reason: '${style.name}: selected chip label',
      );
      expect(
        theme.sliderTheme.activeTrackColor,
        palette.accent,
        reason: '${style.name}: slider track',
      );
      expect(
        theme.sliderTheme.thumbColor,
        palette.accent,
        reason: '${style.name}: slider thumb',
      );
      expect(
        theme.floatingActionButtonTheme.backgroundColor,
        palette.accent,
        reason: '${style.name}: FAB background',
      );
      expect(
        theme.floatingActionButtonTheme.foregroundColor,
        palette.onAccent,
        reason: '${style.name}: FAB foreground',
      );
      expect(
        theme.cardTheme.color,
        palette.surface,
        reason: '${style.name}: card surface',
      );
      expect(
        theme.textSelectionTheme.cursorColor,
        palette.accent,
        reason: '${style.name}: text caret',
      );
      expect(
        theme.splashColor,
        palette.accent.withValues(alpha: 0.10),
        reason: '${style.name}: press splash',
      );
      expect(
        theme.focusColor,
        palette.accent.withValues(alpha: 0.12),
        reason: '${style.name}: focus overlay',
      );
      expect(
        (theme.inputDecorationTheme.focusedBorder as OutlineInputBorder)
            .borderSide
            .color,
        palette.accent,
        reason: '${style.name}: focused input outline',
      );
    }
  });

  test('AMOLED is true black', () {
    expect(AppTheme.amoledPalette.background, const Color(0xFF000000));
  });
}
