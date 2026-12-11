import 'dart:collection';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_instant_results.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

MultimediaItem _item(
  String title, {
  MultimediaContentType type = MultimediaContentType.series,
  int? year,
  double? score,
  String? description,
}) => MultimediaItem(
  title: title,
  url: 'https://example.test/${Uri.encodeComponent(title)}',
  posterUrl: '',
  contentType: type,
  year: year,
  score: score,
  description: description,
);

Widget _app(Widget child) => ProviderScope(
  child: MaterialApp(
    locale: const Locale('ar'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: child),
  ),
);

class _ReadCountedItems extends ListBase<MultimediaItem> {
  _ReadCountedItems(this._items);

  final List<MultimediaItem> _items;
  int reads = 0;

  @override
  int get length => _items.length;

  @override
  MultimediaItem operator [](int index) {
    reads++;
    return _items[index];
  }

  @override
  set length(int value) => throw UnsupportedError('read-only');

  @override
  void operator []=(int index, MultimediaItem value) =>
      throw UnsupportedError('read-only');
}

void main() {
  testWidgets('a loading-only overlay update reuses the visible projection', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final items = _ReadCountedItems(
      List.generate(30, (index) => _item('Series $index')),
    );
    Widget overlay(List<MultimediaItem> results, {required bool loading}) =>
        _app(
          SearchInstantResults(
            items: results,
            loading: loading,
            onOpen: (_) {},
            onSeeAll: () {},
          ),
        );

    await tester.pumpWidget(overlay(items, loading: false));
    final initialReads = items.reads;
    expect(initialReads, greaterThanOrEqualTo(30));

    await tester.pumpWidget(overlay(items, loading: true));
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(items.reads, initialReads);

    final replacement = _ReadCountedItems([_item('A different show')]);
    await tester.pumpWidget(overlay(replacement, loading: false));
    expect(replacement.reads, greaterThan(0));
    expect(find.text('A different show'), findsOneWidget);
  });

  testWidgets('changing preview tabs does not reclassify the anime results', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final items = _ReadCountedItems(
      List.generate(
        30,
        (index) => _item(
          'Hit $index',
          type: index.isEven
              ? MultimediaContentType.series
              : MultimediaContentType.movie,
        ),
      ),
    );
    final replacement = _ReadCountedItems([
      _item('New movie', type: MultimediaContentType.movie),
    ]);
    Widget overlay(List<MultimediaItem> results) => _app(
      SearchInstantResults(
        items: results,
        loading: false,
        onOpen: (_) {},
        onSeeAll: () {},
      ),
    );
    Finder topMatch(String label) => find.descendant(
      of: find.byKey(const ValueKey('search-instant-top')),
      matching: find.text(label),
    );

    await tester.pumpWidget(overlay(items));
    final initialReads = items.reads;
    await tester.tap(find.byKey(const ValueKey('search-instant-tab-movies')));
    await tester.pumpAndSettle();
    expect(topMatch('Hit 1'), findsOneWidget);
    expect(find.text('أفلام  15'), findsOneWidget);
    final movieReads = items.reads - initialReads;
    await tester.tap(find.byKey(const ValueKey('search-instant-tab-series')));
    await tester.pumpAndSettle();
    expect(topMatch('Hit 0'), findsOneWidget);
    expect(find.text('مسلسلات  15'), findsOneWidget);
    final seriesReads = items.reads - initialReads - movieReads;
    debugPrint('NAV0669 movie_reads=$movieReads series_reads=$seriesReads');
    expect(movieReads + seriesReads, 0);

    await tester.tap(find.byKey(const ValueKey('search-instant-tab-movies')));
    await tester.pumpAndSettle();
    await tester.pumpWidget(overlay(replacement));
    expect(topMatch('New movie'), findsOneWidget);
    expect(find.text('أفلام  1'), findsOneWidget);
    expect(replacement.reads, greaterThan(0));
  });

  testWidgets('returning to All reuses the settled anime-only preview', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final items = _ReadCountedItems([
      _item('Classic Franchise: TV'),
      _item('Classic Franchise Season 2'),
      _item('Classic Franchise Film', type: MultimediaContentType.movie),
      for (var index = 0; index < 27; index++)
        _item(
          'Other Title $index',
          type: index.isEven
              ? MultimediaContentType.series
              : MultimediaContentType.movie,
        ),
    ]);
    MultimediaItem? opened;
    Widget overlay(List<MultimediaItem> results) => _app(
      SearchInstantResults(
        items: results,
        loading: false,
        onOpen: (item) => opened = item,
        onSeeAll: () {},
      ),
    );
    final top = find.byKey(const ValueKey('search-instant-top'));
    final related = find.byKey(const ValueKey('search-instant-related'));
    Future<void> choose(String kind) async {
      await tester.tap(find.byKey(ValueKey('search-instant-tab-$kind')));
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(overlay(items));
    final firstReads = items.reads;
    expect(firstReads, lessThanOrEqualTo(61));
    for (var index = 0; index < 3; index++) {
      await choose(index.isEven ? 'movies' : 'series');
      expect(related, findsNothing);
      await choose('all');
      expect(
        find.descendant(of: top, matching: find.text('Classic Franchise: TV')),
        findsOneWidget,
      );
      expect(
        tester
            .widgetList<Text>(
              find.descendant(of: related, matching: find.byType(Text)),
            )
            .map((text) => text.data)
            .where((text) => text?.startsWith('Classic Franchise') == true),
        orderedEquals(['Classic Franchise Season 2', 'Classic Franchise Film']),
      );
    }
    final revisitReads = items.reads - firstReads;

    // Replacement can arrive while a different tab is selected.
    await choose('movies');
    final newTop = _item('New Franchise: TV');
    await tester.pumpWidget(
      overlay(
        _ReadCountedItems([
          newTop,
          _item('New Franchise Film', type: MultimediaContentType.movie),
        ]),
      ),
    );
    await choose('all');
    expect(
      find.descendant(of: top, matching: find.text(newTop.title)),
      findsOne,
    );
    expect(related, findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('search-instant-open')));
    expect(opened, same(newTop));
    debugPrint('NAV_PREVIEW_REVISIT initial=$firstReads revisit=$revisitReads');
    expect(revisitReads, 0);
  });

  final items = <MultimediaItem>[
    _item('Naruto', year: 2002, score: 8.4, description: 'A young ninja.'),
    _item('Naruto: Shippuuden', year: 2007, score: 8.5),
    _item(
      'The Last: Naruto the Movie',
      type: MultimediaContentType.movie,
      year: 2014,
    ),
    _item('Bleach', year: 2004),
  ];

  test('a series is known by the name before its colon or season', () {
    expect(SearchInstantResults.seriesNameOf('Naruto: Shippuuden'), 'naruto');
    expect(
      SearchInstantResults.seriesNameOf('Jujutsu Kaisen Season 2'),
      'jujutsu kaisen',
    );
    expect(
      SearchInstantResults.sameSeries(items.first, items).map((i) => i.title),
      ['Naruto: Shippuuden', 'The Last: Naruto the Movie'],
    );
  });

  testWidgets('the best match leads, with its series and the rest grouped', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    MultimediaItem? opened;
    var seeAll = false;
    await tester.pumpWidget(
      _app(
        SearchInstantResults(
          items: items,
          loading: false,
          onOpen: (item) => opened = item,
          onSeeAll: () => seeAll = true,
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('search-instant-top')), findsOneWidget);
    expect(find.text('أفضل نتيجة'), findsOneWidget);
    // Synopses are left out to keep the panel small.
    expect(find.text('A young ninja.'), findsNothing);
    expect(
      find.byKey(const ValueKey('search-instant-related')),
      findsOneWidget,
    );
    expect(find.text('مسلسلات'), findsWidgets);
    expect(find.text('أفلام'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('search-instant-open')));
    expect(opened?.title, 'Naruto');

    await tester.tap(find.byKey(const ValueKey('search-instant-see-all')));
    expect(seeAll, isTrue);

    // The films tab: only films, the film now the best match.
    await tester.tap(find.byKey(const ValueKey('search-instant-tab-movies')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('search-instant-open')));
    expect(opened?.title, 'The Last: Naruto the Movie');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'caps preview rows after excluding the top URL without capping counts',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final top = _item('First Choice');
      final remainder = List.generate(9, (index) => _item('Entry $index'));
      MultimediaItem? opened;
      await tester.pumpWidget(
        _app(
          SearchInstantResults(
            items: [top, top, ...remainder],
            loading: false,
            onOpen: (item) => opened = item,
            onSeeAll: () {},
          ),
        ),
      );

      final seriesTab = find.byKey(const ValueKey('search-instant-tab-series'));
      expect(
        find.descendant(of: seriesTab, matching: find.text('مسلسلات  11')),
        findsOneWidget,
      );
      await tester.tap(seriesTab);
      await tester.pumpAndSettle();

      Finder row(MultimediaItem item) =>
          find.byKey(ValueKey('search-instant-row-${item.url}'));
      expect(row(top), findsNothing);
      for (final item in remainder.take(6)) {
        expect(row(item), findsOneWidget);
      }
      expect(row(remainder[6]), findsNothing);
      await tester.tap(row(remainder[5]));
      expect(opened, remainder[5]);
    },
  );

  testWidgets('searching everything shows manga and characters too', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Actor? character;
    final manga = _item('Naruto (manga)', type: MultimediaContentType.manga);
    await tester.pumpWidget(
      _app(
        SearchInstantResults(
          items: items,
          manga: [manga],
          characters: [Actor(id: 'c1', name: 'Uzumaki Naruto')],
          onOpenCharacter: (hit) => character = hit,
          loading: false,
          onOpen: (_) {},
          onSeeAll: () {},
        ),
      ),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('search-instant-tab-manga')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('search-instant-tab-characters')),
      findsOneWidget,
    );
    final mangaCard = find.byKey(ValueKey('search-instant-row-${manga.url}'));
    expect(mangaCard, findsOneWidget);
    final mangaLabel = find.text('مانجا');
    final meta = find.descendant(of: mangaCard, matching: mangaLabel);
    expect(meta, findsOneWidget);
    // The All section heading is still present independently of its card's
    // corrected media type. Neither occurrence satisfies the other's check.
    final outsideCard = mangaLabel.evaluate().toSet()
      ..removeAll(meta.evaluate());
    expect(outsideCard, hasLength(1));
    await tester.tap(find.byKey(const ValueKey('search-instant-character-c1')));
    expect(character?.name, 'Uzumaki Naruto');
    expect(tester.takeException(), isNull);
  });
}
