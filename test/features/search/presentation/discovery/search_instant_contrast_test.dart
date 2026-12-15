import 'dart:math' as math;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_instant_results.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../home/presentation/discovery/phone_render.dart';

final _anime = MultimediaItem(
  title: 'رحلة إلى القمر',
  url: '/fixture/series',
  posterUrl: '',
  contentType: MultimediaContentType.series,
);
final _movie = MultimediaItem(
  title: 'أضواء بعيدة',
  url: '/fixture/movie',
  posterUrl: '',
  contentType: MultimediaContentType.movie,
);
final _all = find.byKey(const ValueKey('search-instant-tab-all'));
final _series = find.byKey(const ValueKey('search-instant-tab-series'));
final _top = find.byKey(const ValueKey('search-instant-top'));
final _topLabel = find.text('أفضل نتيجة');

Future<ThemeData> _show(WidgetTester tester, {bool dark = false}) async {
  final artwork = artworkFallbackEnabled.value;
  final unreachable = malArtworkUnreachable.value;
  artworkFallbackEnabled.value = false;
  malArtworkUnreachable.value = false;
  tester.view.physicalSize = const Size(960, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    artworkFallbackEnabled.value = artwork;
    malArtworkUnreachable.value = unreachable;
    tester.view.reset();
  });
  await useDiscoveryFonts(tester);
  final base = dark
      ? AppTheme.createDarkTheme(null)
      : AppTheme.createLightTheme(null);
  // Headless Flutter must use the installed app family even when the
  // Material chip style supplies just a weight and color.
  final theme = base.copyWith(
    chipTheme: base.chipTheme.copyWith(
      labelStyle: base.chipTheme.labelStyle?.copyWith(
        fontFamily: AppTheme.appFontFamily,
      ),
      secondaryLabelStyle: base.chipTheme.secondaryLabelStyle?.copyWith(
        fontFamily: AppTheme.appFontFamily,
      ),
    ),
  );
  await tester.pumpWidget(
    RepaintBoundary(
      key: phoneRegion,
      child: ProviderScope(
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: theme,
          debugShowCheckedModeBanner: false,
          home: Scaffold(
            body: SearchInstantResults(
              items: [_anime, _movie],
              onOpen: (_) {},
              loading: false,
              onSeeAll: () {},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return theme;
}

Color _ink(WidgetTester tester, Finder label) =>
    tester.renderObject<RenderParagraph>(label).text.style!.color!;

Color _chipText(WidgetTester tester, Finder chip) =>
    _ink(tester, find.descendant(of: chip, matching: find.byType(RichText)));

Color _chipFill(WidgetTester tester, Finder chip) =>
    (tester
                .widget<Ink>(
                  find.descendant(of: chip, matching: find.byType(Ink)),
                )
                .decoration!
            as ShapeDecoration)
        .color!;

Color _blend(Color overlay, ThemeData theme) =>
    Color.alphaBlend(overlay, theme.scaffoldBackgroundColor);

double _contrast(String context, Color foreground, Color background) {
  final ink = Color.alphaBlend(foreground, background);
  final fg = ink.computeLuminance();
  final bg = background.computeLuminance();
  final ratio = (math.max(fg, bg) + .05) / (math.min(fg, bg) + .05);
  String hex(Color c) => c.toARGB32().toRadixString(16);
  debugPrint(
    '$context: #${hex(ink)} on #${hex(background)} = ${ratio.toStringAsFixed(3)}:1',
  );
  return ratio;
}

void main() {
  testWidgets(
    'Search preview contrast: The selected category is readable on its unchanged gold tint',
    (tester) async {
      final theme = await _show(tester);
      await captureDiscovery(tester, 'search-preview-contrast-light');
      expect(tester.widget<ChoiceChip>(_all).selected, isTrue);
      final allFill = _chipFill(tester, _all);
      expect(allFill, theme.chipTheme.secondarySelectedColor);
      final allContrast = _contrast(
        'Selected All',
        _chipText(tester, _all),
        _blend(allFill, theme),
      );
      await tester.tap(_series.hitTestable());
      await tester.pumpAndSettle();
      expect(tester.widget<ChoiceChip>(_series).selected, isTrue);
      expect(tester.widget<ChoiceChip>(_all).selected, isFalse);
      expect(_chipFill(tester, _series), allFill);
      expect(_chipText(tester, _all), theme.colorScheme.onSurface);
      final seriesContrast = _contrast(
        'Selected Series after tap',
        _chipText(tester, _series),
        _blend(_chipFill(tester, _series), theme),
      );
      expect([
        allContrast,
        seriesContrast,
      ], everyElement(greaterThanOrEqualTo(4.5)));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Search preview contrast: The best-match label is readable on its unchanged cream card',
    (tester) async {
      final theme = await _show(tester);
      final card = tester.widget<Material>(_top).color!;
      expect(
        card,
        theme.colorScheme.surfaceContainerHighest.withValues(alpha: .45),
      );
      expect(
        _contrast(
          'Best match badge',
          _ink(tester, _topLabel),
          _blend(card, theme),
        ),
        greaterThanOrEqualTo(4.5),
      );
    },
  );

  testWidgets(
    'Search preview contrast: Dark mode keeps the gold text and accessible contrast',
    (tester) async {
      final theme = await _show(tester, dark: true);
      final chipText = _chipText(tester, _all);
      final badgeText = _ink(tester, _topLabel);
      final card = _blend(tester.widget<Material>(_top).color!, theme);
      expect(chipText, theme.colorScheme.primary);
      expect(badgeText, theme.colorScheme.primary);
      expect(
        _contrast(
          'Dark selected All',
          chipText,
          _blend(_chipFill(tester, _all), theme),
        ),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrast('Dark best match badge', badgeText, card),
        greaterThanOrEqualTo(4.5),
      );
      expect(tester.takeException(), isNull);
    },
  );
}
