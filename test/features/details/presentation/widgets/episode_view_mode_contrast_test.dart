import 'dart:math' as math;

import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_view_mode.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/apple_liquid_glass.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/memory_storage_service.dart';

import '../../../../support/arabic_surface_capture.dart';

const _boundary = ValueKey('episode-view-mode-fixture');
const _icons = [
  Icons.view_list_rounded,
  Icons.view_carousel_rounded,
  Icons.grid_view_rounded,
];

double _contrast(Color a, Color b) {
  final left = a.computeLuminance();
  final right = b.computeLuminance();
  return (math.max(left, right) + .05) / (math.min(left, right) + .05);
}

void main() {
  setUpAll(loadArabicSurfaceFonts);

  for (final light in [true, false]) {
    for (final arabic in [true, false]) {
      final name = '${light ? 'light' : 'ocean'}-${arabic ? 'ar' : 'en'}';
      testWidgets('episode view mode is distinguishable in $name', (t) async {
        t.view
          ..physicalSize = const Size(320, 180)
          ..devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final theme = light
            ? AppTheme.createLightTheme(null)
            : AppTheme.createPaletteTheme(AppTheme.oceanPalette);
        await t.pumpWidget(
          ProviderScope(
            overrides: [
              storageServiceProvider.overrideWithValue(MemoryStorageService()),
            ],
            child: MaterialApp(
              theme: theme,
              locale: Locale(arabic ? 'ar' : 'en'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              home: const RepaintBoundary(
                key: _boundary,
                child: Scaffold(body: Center(child: EpisodeViewModeToggle())),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();

        final capsule = t.widget<AppleLiquidGlassSurface>(
          find.byType(AppleLiquidGlassSurface),
        );
        final surface = Color.alphaBlend(
          capsule.fallbackColor,
          theme.scaffoldBackgroundColor,
        );
        final controls = _icons.map(find.byIcon).toList(growable: false);

        List<double> ratios(int active) {
          return [
            for (var i = 0; i < controls.length; i++)
              _contrast(
                t.widget<Icon>(controls[i]).color!,
                i == active
                    ? t
                          .widget<Material>(
                            find
                                .ancestor(
                                  of: controls[i],
                                  matching: find.byType(Material),
                                )
                                .first,
                          )
                          .color!
                    : surface,
              ),
          ];
        }

        final startingRatios = ratios(0);
        await captureArabicSurface(t, _boundary, 'episode-view-mode-$name');
        expect(capsule.fallbackBlur, isFalse);
        final centers = controls.map((f) => t.getCenter(f).dx).toList();
        final segmentStep = arabic ? -38.0 : 38.0;
        expect(centers[1] - centers[0], segmentStep);
        expect(centers[2] - centers[1], segmentStep);
        expect(
          t.getSize(find.byType(EpisodeViewModeToggle)),
          const Size(114, 38),
        );

        // Check visibility again with a different selected segment. Swapping
        // the fill must not hide the newly unselected List control.
        await t.tap(controls[2]);
        await t.pumpAndSettle();
        expect(
          ProviderScope.containerOf(
            t.element(find.byType(EpisodeViewModeToggle)),
          ).read(episodeViewModeProvider),
          EpisodeViewMode.grid,
        );
        final gridRatios = ratios(2);
        // Log measured ratios in the isolated visual acceptance fixture.
        debugPrint(
          'DETAILS_EPISODE_MODE $name list=$startingRatios grid=$gridRatios',
        );
        expect([
          ...startingRatios,
          ...gridRatios,
        ], everyElement(greaterThanOrEqualTo(3.0)));
      });
    }
  }
}
