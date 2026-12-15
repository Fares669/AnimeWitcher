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

final _top = MultimediaItem(
  title: 'ضوء: البداية',
  url: '/fixture/start',
  posterUrl: '',
  contentType: MultimediaContentType.series,
);
final _next = MultimediaItem(
  title: 'ضوء ٢',
  url: '/fixture/sequel',
  posterUrl: '',
  contentType: MultimediaContentType.series,
  year: 2026,
);
const _meta = 'مسلسل  •  2026';
final _rail = find.byKey(const ValueKey('search-instant-related'));
final _title = find.descendant(of: _rail, matching: find.text(_next.title));
final _subtitle = find.descendant(of: _rail, matching: find.text(_meta));
final _poster = find.descendant(of: _rail, matching: find.byType(ClipRRect));

Future<List<MultimediaItem>> _show(
  WidgetTester tester, {
  double scale = 1,
  bool dark = false,
  List<MultimediaItem>? items,
}) async {
  final oldArtwork = artworkFallbackEnabled.value;
  final oldUnreachable = malArtworkUnreachable.value;
  artworkFallbackEnabled.value = false;
  malArtworkUnreachable.value = false;
  tester.view.physicalSize = const Size(960, 840);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    artworkFallbackEnabled.value = oldArtwork;
    malArtworkUnreachable.value = oldUnreachable;
    tester.view.reset();
  });
  await useDiscoveryFonts(tester);
  final base = dark
      ? AppTheme.createDarkTheme(null)
      : AppTheme.createLightTheme(null);
  // The headless engine has no OS Arabic fallback when a Material chip
  // supplies its own label weight; retain the app's loaded family here.
  final themed = base.copyWith(
    chipTheme: base.chipTheme.copyWith(
      labelStyle: (base.chipTheme.labelStyle ?? const TextStyle()).copyWith(
        fontFamily: AppTheme.appFontFamily,
      ),
    ),
  );
  final opened = <MultimediaItem>[];
  await tester.pumpWidget(
    RepaintBoundary(
      key: phoneRegion,
      child: ProviderScope(
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          debugShowCheckedModeBanner: false,
          theme: themed,
          builder: (context, navigator) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: navigator!,
          ),
          home: Scaffold(
            body: SearchInstantResults(
              items: items ?? [_top, _next],
              onOpen: opened.add,
              loading: false,
              onSeeAll: () {},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return opened;
}

bool _lastGlyphIsPainted(WidgetTester tester, Finder target) {
  final paragraph = tester.renderObject<RenderParagraph>(target);
  final end = paragraph.text.toPlainText().length;
  final glyphs = paragraph.getBoxesForSelection(
    TextSelection(baseOffset: end - 1, extentOffset: end),
  );
  // Rect.contains excludes the right/bottom edge; glyph boxes aligned
  // exactly to the RTL rail edge are still visible.
  final clip = tester.getRect(_rail).inflate(.1);
  return !paragraph.didExceedMaxLines &&
      glyphs.any((glyph) {
        final rect = glyph.toRect();
        return clip.contains(paragraph.localToGlobal(rect.topLeft)) &&
            clip.contains(paragraph.localToGlobal(rect.bottomRight));
      });
}

void main() {
  testWidgets(
    'Search related rail: Enlarged RTL titles and metadata stay inside the poster rail',
    (tester) async {
      final opened = await _show(tester, scale: 53 / 17);
      final overflow = tester.takeException();
      await captureDiscovery(tester, 'search-related-rail-large-arabic');
      final titleVisible = _lastGlyphIsPainted(tester, _title);
      final metaVisible = _lastGlyphIsPainted(tester, _subtitle);
      debugPrint(
        'Related rail large type: height=${tester.getSize(_rail).height}dp, '
        'title visible=$titleVisible, metadata visible=$metaVisible, '
        'overflow=${overflow != null}',
      );
      final title = tester.renderObject<RenderParagraph>(_title);
      expect(title.textScaler.scale(13), 13 * (53 / 17));
      expect([titleVisible, metaVisible, overflow == null], [true, true, true]);
      expect(tester.getSize(_poster).width, 92);
      await tester.tap(_subtitle.hitTestable());
      expect(opened, [_next]);
    },
  );

  testWidgets(
    'Search related rail: Ordinary dark-mode text keeps compact posters and their real action',
    (tester) async {
      final opened = await _show(tester, dark: true);
      final poster = tester.getSize(_poster);
      expect(tester.getSize(_rail).height, 176);
      expect(poster.width, 92);
      expect(poster.height, closeTo(92 * 1.45, .01));
      expect(_lastGlyphIsPainted(tester, _title), isTrue);
      await tester.tap(_poster.hitTestable());
      expect(opened, [_next]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Search related words: Mere pieces of other titles do not appear in the same-series rail',
    (tester) async {
      final top = _synthetic('Monster', 'anchor');
      final falseSuffix = _synthetic('Pocket Monsters', 'suffix');
      final falsePrefix = _synthetic('SeaMonster', 'prefix');
      final sequel = _synthetic('Monster: Part 2', 'sequel-alias');
      final film = _synthetic('Return of Monster: The Movie', 'film-alias');
      final opened = await _show(
        tester,
        items: [top, falseSuffix, falsePrefix, sequel, film],
      );
      Finder inRail(MultimediaItem item) =>
          find.descendant(of: _rail, matching: find.text(item.title));
      final actual = tester
          .widgetList<Text>(
            find.descendant(of: _rail, matching: find.byType(Text)),
          )
          .map((text) => text.data)
          .where((title) => title != 'مسلسل')
          .toList();
      debugPrint('Related word candidates painted: $actual');
      for (final item in [falseSuffix, falsePrefix]) {
        expect(
          find.byKey(ValueKey('search-instant-row-${item.url}')),
          findsOneWidget,
        );
      }
      expect(actual, [sequel.title, film.title]);
      await tester.tap(inRail(film).hitTestable());
      expect(opened, [film]);
      expect(tester.takeException(), isNull);
    },
  );

  test('Search related words: Joined numbers and non-Latin names keep their matches', () {
    final title = _synthetic('Monster', 'anchor');
    final joinedNumber = _synthetic('Monster2', 'number');
    final japanese = _synthetic('物語シリーズ', 'japanese');
    final japaneseSequel = _synthetic('物語シリーズ第二期', 'japanese-sequel');
    expect(SearchInstantResults.sameSeries(title, [joinedNumber]), [
      joinedNumber,
    ]);
    expect(SearchInstantResults.sameSeries(japanese, [japaneseSequel]), [
      japaneseSequel,
    ]);
  });
}

MultimediaItem _synthetic(String title, String id) => MultimediaItem(
  title: title,
  url: '/fixture/$id',
  posterUrl: '',
  contentType: MultimediaContentType.series,
);
