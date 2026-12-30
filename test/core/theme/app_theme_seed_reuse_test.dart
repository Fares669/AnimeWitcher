import 'dart:convert';

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/theme/theme_provider.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _stock = bool.fromEnvironment('APP_THEME_SEED_STOCK');

// Independently reproduce the original fixed seed and role overrides. Full
// ColorScheme equality checks every role, including untouched seeded colors.
ColorScheme _darkReference() => ColorScheme.fromSeed(
  seedColor: AppTheme.animeWitcherAccent,
  brightness: Brightness.dark,
  surface: Colors.black,
).copyWith(
  primary: AppTheme.animeWitcherAccent,
  onPrimary: Colors.black,
  secondary: AppTheme.animeWitcherAccent,
  onSecondary: Colors.black,
  tertiary: AppTheme.animeWitcherAccent,
  onTertiary: Colors.black,
  surface: Colors.black,
  onSurfaceVariant: AppTheme.darkIconNeutral,
);

ColorScheme _lightReference() => ColorScheme.fromSeed(
  seedColor: AppTheme.animeWitcherAccent,
  brightness: Brightness.light,
).copyWith(
  primary: AppTheme.animeWitcherAccent,
  onPrimary: Colors.black,
  secondary: AppTheme.animeWitcherAccent,
  onSecondary: Colors.black,
  tertiary: AppTheme.animeWitcherAccent,
  onTertiary: Colors.black,
  surface: AppTheme.lightBackground,
  onSurface: AppTheme.lightTextPrimary,
  onSurfaceVariant: AppTheme.lightTextSecondary,
  outline: const Color(0xFFC9BBA6),
  outlineVariant: const Color(0xFFD9C9AE),
  error: const Color(0xFFBA1A1A),
  onError: Colors.white,
  surfaceContainerLowest: AppTheme.lightSurface,
  surfaceContainerLow: const Color(0xFFF7F3EE),
  surfaceContainer: const Color(0xFFEFEAE2),
  surfaceContainerHigh: AppTheme.lightSurfaceHighlight,
  surfaceContainerHighest: const Color(0xFFE4D9C8),
);

ColorScheme _paletteReference(ColorScheme dark, AppDarkPalette p) =>
    dark.copyWith(
      primary: p.accent,
      onPrimary: p.onAccent,
      primaryContainer: p.selected,
      onPrimaryContainer: p.onSelected,
      secondary: p.accent,
      onSecondary: p.onAccent,
      secondaryContainer: p.selected,
      onSecondaryContainer: p.onSelected,
      tertiary: p.accent,
      onTertiary: p.onAccent,
      surface: p.background,
      surfaceDim: p.background,
      surfaceBright: p.surfaceHighest,
      surfaceContainerLowest: p.background,
      surfaceContainerLow: p.surface,
      surfaceContainer: p.surface,
      surfaceContainerHigh: p.surfaceHigh,
      surfaceContainerHighest: p.surfaceHighest,
      onSurfaceVariant: p.muted,
      outlineVariant: p.outline,
    );

List<String?> _textWitness(TextTheme t) => [
  for (final style in [
    t.displayLarge, t.displayMedium, t.displaySmall,
    t.headlineLarge, t.headlineMedium, t.headlineSmall,
    t.titleLarge, t.titleMedium, t.titleSmall,
    t.bodyLarge, t.bodyMedium, t.bodySmall,
    t.labelLarge, t.labelMedium, t.labelSmall,
  ])
    style?.toString(),
];

List<Object?> _themeTextWitness(ThemeData theme) => [
  _textWitness(theme.textTheme),
  _textWitness(theme.primaryTextTheme),
  _textWitness(theme.typography.black),
  _textWitness(theme.typography.white),
  _textWitness(theme.typography.englishLike),
  _textWitness(theme.typography.dense),
  _textWitness(theme.typography.tall),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('fixed schemes preserve every color role and platform text theme', () {
    final generated = <Brightness>[];
    final originalPlatform = debugDefaultTargetPlatformOverride;
    AppTheme.debugSeedGenerated = generated.add;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() {
      AppTheme.debugSeedGenerated = null;
      debugDefaultTargetPlatformOverride = originalPlatform;
    });

    final referenceDark = _darkReference();
    final referenceLight = _lightReference();
    // A supplied dynamic scheme is intentionally ignored by both factories.
    const dynamicBlue = ColorScheme.dark(primary: Colors.blue);
    expect(AppTheme.createDarkTheme(dynamicBlue).colorScheme, referenceDark);
    expect(AppTheme.createLightTheme(dynamicBlue).colorScheme, referenceLight);
    expect(generated, [Brightness.dark, Brightness.light]);
    generated.clear();

    const custom = AppDarkPalette(
      accent: Colors.teal,
      onAccent: Colors.black,
      background: Color(0xff001122),
      surface: Color(0xff112233),
      surfaceHigh: Color(0xff223344),
      surfaceHighest: Color(0xff334455),
      selected: Color(0xff445566),
      onSelected: Colors.white,
      muted: Color(0xffbbccdd),
      outline: Color(0xff556677),
    );
    final witness = <Object?>[];
    for (final platform in TargetPlatform.values) {
      debugDefaultTargetPlatformOverride = platform;
      final light = AppTheme.createLightTheme(null);
      expect(light.platform, platform);
      expect(light.colorScheme, referenceLight);
      witness.add([platform.name, 'light', _themeTextWitness(light)]);
      for (final style in AppThemeStyle.values) {
        final dark = AppTheme.darkThemeFor(style, dynamicBlue);
        final palette = AppTheme.paletteFor(style);
        expect(dark.platform, platform);
        expect(dark.colorScheme, palette == null
            ? referenceDark
            : _paletteReference(referenceDark, palette));
        witness.add([platform.name, style.name, _themeTextWitness(dark)]);
      }
      final tinted = AppTheme.createPaletteTheme(custom);
      expect(tinted.platform, platform);
      expect(tinted.colorScheme, _paletteReference(referenceDark, custom));
      witness.add([platform.name, 'custom', _themeTextWitness(tinted)]);
    }

    final builds = TargetPlatform.values.length * (AppThemeStyle.values.length + 2);
    expect(witness, hasLength(builds));
    expect(generated, hasLength(_stock ? builds : 0));
    expect(generated.where((b) => b == Brightness.light),
        hasLength(_stock ? TargetPlatform.values.length : 0));
    final textSha = sha256.convert(utf8.encode(jsonEncode(witness)));
    debugPrint('APP_THEME_SEED_FACTORIES stock=$_stock cold=2 '
        'warm=${generated.length} themeBuilds=$builds textSha=$textSha');
  });
}
