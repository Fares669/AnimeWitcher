import 'dart:math' as math;

import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_search.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_view_mode.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/apple_liquid_glass.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/memory_storage_service.dart';

import '../../../home/presentation/discovery/phone_render.dart';

double _contrast(Color ink, Color fill) {
  final first = Color.alphaBlend(ink, fill).computeLuminance();
  final second = fill.computeLuminance();
  return (math.max(first, second) + .05) / (math.min(first, second) + .05);
}

void main() {
  for (final (name, language, dark, size, scale) in [
    ('en-light', 'en', false, const Size(840, 360), 1.0),
    ('ar-light', 'ar', false, const Size(320, 400), 2.0),
    ('ar-dark', 'ar', true, const Size(320, 400), 2.0),
  ]) {
    testWidgets('Details episode search colors: $name', (tester) async {
      final query = ValueNotifier('');
      addTearDown(query.dispose);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await useDiscoveryFonts(tester);

      final theme =
          (dark
                  ? AppTheme.createDarkTheme(null)
                  : AppTheme.createLightTheme(null))
              .copyWith(platform: TargetPlatform.linux);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(MemoryStorageService()),
          ],
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: theme,
            locale: Locale(language),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(scale),
                disableAnimations: true,
              ),
              child: child!,
            ),
            home: RepaintBoundary(
              key: phoneRegion,
              child: Scaffold(
                body: Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      alignment: WrapAlignment.center,
                      children: [
                        EpisodeSearchButton(query: query),
                        const EpisodeViewModeToggle(),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final search = find.byType(EpisodeSearchButton);
      Finder within(Finder match) =>
          find.descendant(of: search, matching: match);
      final surface = within(find.byType(AppleLiquidGlassSurface));
      Color fill() => Color.alphaBlend(
        tester.widget<AppleLiquidGlassSurface>(surface).fallbackColor,
        theme.scaffoldBackgroundColor,
      );
      final magnifier = within(find.byIcon(Icons.search_rounded));
      final label = language == 'ar' ? 'ابحث عن حلقة' : 'Find an episode';
      final collapsed = within(find.byTooltip(label));
      expect(collapsed.hitTestable(), findsOneWidget);
      expect(tester.getSize(collapsed), const Size(44, 44));
      expect(within(find.byType(BackdropFilter)), findsNothing);
      final closedRatio = _contrast(
        tester.widget<Icon>(magnifier).color!,
        fill(),
      );
      debugPrint('$name closed=${tester.getRect(surface)}');
      await captureDiscovery(tester, '$name-closed');

      await tester.tap(collapsed);
      await tester.pumpAndSettle();
      final editorFinder = within(find.byType(TextField));
      expect(editorFinder.hitTestable(), findsOneWidget);
      final editor = tester.widget<TextField>(editorFinder);
      expect(editor.decoration!.hintText, label);
      expect(editor.focusNode!.hasFocus, isTrue);
      final clear = within(find.byIcon(Icons.close_rounded));
      expect(clear.hitTestable(), findsOneWidget);
      final openRatio = _contrast(
        tester.widget<Icon>(magnifier).color!,
        fill(),
      );
      final clearRatio = _contrast(tester.widget<Icon>(clear).color!, fill());
      // The outer capsule owns the fill and focus indicator. Default
      // full-width input chrome would put a second box inside the search.
      final decoration = tester
          .widget<InputDecorator>(within(find.byType(InputDecorator)))
          .decoration;
      expect(decoration.filled, isFalse);
      expect(decoration.focusedBorder, InputBorder.none);
      expect(decoration.enabledBorder, InputBorder.none);
      expect(
        decoration.contentPadding!
            .resolve(Directionality.of(tester.element(search)))
            .horizontal,
        0,
      );
      expect(
        tester.widget<AppleLiquidGlassSurface>(surface).fallbackBorder?.color,
        theme.colorScheme.primary,
      );
      final hintRatio = _contrast(decoration.hintStyle!.color!, fill());
      final inputRatio = _contrast(editor.style!.color!, fill());
      debugPrint('$name open=${tester.getRect(surface)}');
      await captureDiscovery(tester, '$name-open');
      debugPrint(
        '$name ratios: closed=${closedRatio.toStringAsFixed(3)} '
        'open=${openRatio.toStringAsFixed(3)} '
        'clear=${clearRatio.toStringAsFixed(3)} '
        'hint=${hintRatio.toStringAsFixed(3)} '
        'input=${inputRatio.toStringAsFixed(3)}',
      );

      await tester.enterText(editorFinder, '18');
      await tester.pumpAndSettle();
      expect(query.value, '18');
      await tester.tap(clear);
      await tester.pumpAndSettle();
      expect(query.value, isEmpty);
      expect(collapsed.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());

      expect(
        [
          closedRatio >= 3,
          openRatio >= 3,
          clearRatio >= 3,
          hintRatio >= 4.5,
          inputRatio >= 4.5,
        ],
        everyElement(isTrue),
        reason: 'Episode Search contrast for icon controls and small text',
      );
    });
  }
}
