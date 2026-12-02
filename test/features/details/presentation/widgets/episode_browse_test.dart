import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_browse.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

List<Episode> _episodes(int count, {bool newestFirst = false}) {
  final list = <Episode>[
    for (var i = 1; i <= count; i++)
      Episode(name: 'الحلقة $i', url: 'ep://$i', season: 1, episode: i),
  ];
  return newestFirst ? list.reversed.toList() : list;
}

void main() {
  setUp(resetEpisodeBrowse);

  group('blocks', () {
    test('a short series has no blocks', () {
      expect(episodeRangesApply(100), isFalse);
      expect(episodeRangesApply(101), isTrue);
    });

    test('a hundred to a block, numbered from the first episode', () {
      final ranges = episodeRanges(_episodes(1122, newestFirst: true));
      expect(ranges, hasLength(12));
      expect(episodeRangeLabel(ranges.first), '1–100');
      expect(episodeRangeLabel(ranges[8]), '801–900');
      expect(episodeRangeLabel(ranges.last), '1101–1122');
    });

    test('monotonic catalogs and duplicate-number fallbacks retain rows', () {
      final ascending = _episodes(202);
      final alias = ascending[99].copyWith(url: 'ep://alternate');
      final irregular = [
        ...ascending.skip(100),
        alias,
        ...ascending.sublist(0, 100).reversed,
      ];
      for (final source in [
        ascending,
        ascending.reversed.toList(),
        irregular,
      ]) {
        final expected = List<Episode>.of(source)
          ..sort((left, right) => left.episode.compareTo(right.episode));
        final ranges = episodeRanges(source);
        expect(ranges.map((range) => range.length), [
          100,
          100,
          source.length - 200,
        ]);
        expect(ranges.expand((range) => range), orderedEquals(expected));
      }
    });

    test(
      'owned monotonic range views preserve all row identities and bounds',
      () {
        for (final descending in [false, true]) {
          final source = _episodes(1122, newestFirst: descending);
          final expected = episodeRanges(source);
          final views = episodeRanges(source, borrowUnchangedRows: true);
          expect(views, hasLength(12));
          for (var i = 0; i < views.length; i++) {
            final view = views[i];
            expect(view, hasLength(expected[i].length));
            expect(episodeRangeLabel(view), episodeRangeLabel(expected[i]));
            for (var j = 0; j < view.length; j++) {
              expect(identical(view[j], expected[i][j]), isTrue);
            }
            expect(() => view[-1], throwsRangeError);
            expect(() => view[view.length], throwsRangeError);
            expect(() => view[0] = source[0], throwsUnsupportedError);
          }
          expect(() => views[-1], throwsRangeError);
          expect(() => views[views.length], throwsRangeError);
          expect(() => views[0] = expected[0], throwsUnsupportedError);
        }
      },
    );

    test(
      'borrowing does not change irregular sort order or default ownership',
      () {
        final source = _episodes(202);
        source[201] = source[100].copyWith(url: 'ep://alias');
        final snapshot = episodeRanges(source);
        final guarded = episodeRanges(source, borrowUnchangedRows: true);
        expect(
          guarded.expand((range) => range),
          orderedEquals(snapshot.expand((range) => range)),
        );
        final originalFirst = snapshot.first.first;
        source[0] = source[1];
        expect(identical(snapshot.first.first, originalFirst), isTrue);
        expect(identical(guarded.first.first, originalFirst), isTrue);
      },
    );

    test('a block keeps the list in its own order', () {
      final ordered = _episodes(1122, newestFirst: true);
      final shown = browseEpisodes(
        ordered: ordered,
        rangeIndex: 8,
        filter: EpisodeListFilter.all,
        isWatched: (_) => false,
        isDownloaded: (_) => false,
      );
      expect(shown, hasLength(100));
      expect(shown.first.episode, 900);
      expect(shown.last.episode, 801);
    });

    test('a block includes URL aliases outside its numeric span', () {
      final ordered = _episodes(202, newestFirst: true);
      final match = ordered.singleWhere((episode) => episode.episode == 160);
      final index = ordered.indexOf(match);
      ordered[index] = match.copyWith(url: 'ep://60');
      final shown = browseEpisodes(
        ordered: ordered,
        rangeIndex: 0,
        filter: EpisodeListFilter.all,
        isWatched: (_) => false,
        isDownloaded: (_) => false,
      );
      expect(shown.map((episode) => episode.episode), [
        160,
        for (var n = 100; n >= 1; n--) n,
      ]);
    });

    test('a block past the end shows every episode', () {
      final ordered = _episodes(150);
      final shown = browseEpisodes(
        ordered: ordered,
        rangeIndex: 7,
        filter: EpisodeListFilter.all,
        isWatched: (_) => false,
        isDownloaded: (_) => false,
      );
      expect(shown, hasLength(150));
    });
  });

  group('filters', () {
    test('unwatched and downloaded, inside the chosen block', () {
      final ordered = _episodes(300);
      bool watched(Episode e) => e.episode <= 150;
      bool downloaded(Episode e) => e.episode % 50 == 0;

      final unwatched = browseEpisodes(
        ordered: ordered,
        rangeIndex: 1,
        filter: EpisodeListFilter.unwatched,
        isWatched: watched,
        isDownloaded: downloaded,
      );
      expect(unwatched.first.episode, 151);
      expect(unwatched, hasLength(50));

      final saved = browseEpisodes(
        ordered: ordered,
        rangeIndex: null,
        filter: EpisodeListFilter.downloaded,
        isWatched: watched,
        isDownloaded: downloaded,
      );
      expect(saved.map((e) => e.episode), <int>[50, 100, 150, 200, 250, 300]);
    });
  });

  group('bar', () {
    Future<void> pump(WidgetTester tester, int count) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: EpisodeBrowseBar(episodes: _episodes(count))),
      ),
    );

    testWidgets('no block menu for a short series', (tester) async {
      await pump(tester, 24);
      expect(
        find.byKey(const ValueKey<String>('episode-range-menu')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('episode-filter-unwatched')),
        findsOneWidget,
      );
    });

    testWidgets('trailing episode control stays at physical left in RTL', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: EpisodeBrowseBar(
                episodes: _episodes(24),
                trailing: const SizedBox(
                  key: ValueKey<String>('episode-sort-probe'),
                  width: 40,
                  height: 40,
                ),
              ),
            ),
          ),
        ),
      );

      final filter = tester.getCenter(
        find.byKey(const ValueKey<String>('episode-filter-all')),
      );
      final trailing = tester.getCenter(
        find.byKey(const ValueKey<String>('episode-sort-probe')),
      );

      expect((filter.dy - trailing.dy).abs(), lessThan(12));
      expect(trailing.dx, lessThan(filter.dx));
    });

    testWidgets('a block and a filter picked from the bar', (tester) async {
      await pump(tester, 1122);
      await tester.tap(
        find.byKey(const ValueKey<String>('episode-range-menu')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('episode-range-8')));
      await tester.pumpAndSettle();
      expect(episodeRangeIndex.value, 8);
      expect(find.text('الحلقات 801–900'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey<String>('episode-filter-downloaded')),
      );
      await tester.pump();
      expect(episodeListFilter.value, EpisodeListFilter.downloaded);
    });
  });
}
