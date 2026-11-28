import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_manga_mapping.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_reference_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(
  Map<String, String> data, {
  Future<bool> Function(Uri)? openLink,
  double width = 375,
  double textScale = 1,
  String id = 'reference',
}) => MaterialApp(
  home: Scaffold(
    body: Directionality(
      textDirection: TextDirection.rtl,
      child: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
        child: SingleChildScrollView(
          child: SizedBox(
            width: width,
            child: MangaReferenceSection(
              item: MultimediaItem(
                title: 'عنوان',
                url: 'https://example.test/manga/$id',
                posterUrl: '',
                contentType: MultimediaContentType.manga,
                syncData: data,
              ),
              openLink: openLink,
            ),
          ),
        ),
      ),
    ),
  ),
);

const _mal = ValueKey('manga-rating-mal');
const _aniList = ValueKey('manga-rating-anilist');
const _names = ValueKey('manga-other-names');

void main() {
  test('does not attach detail-only fields to catalog or shelf items', () {
    final hit = mapAnimeWitcherMangaHit({
      'name': 'Title',
      'objectID': 'm1',
      'other_names': ['Another'],
      'details': {'aniList_mean': 84, 'mal_rank': 132},
    });
    expect(hit.syncData, isNot(contains('awOtherNames')));
    expect(hit.syncData, isNot(contains('awAniListScore')));
    expect(hit.syncData, isNot(contains('awMalRank')));
  });

  testWidgets('renders both ratings in RTL and opens the exact manga on MAL', (
    tester,
  ) async {
    final opened = <Uri>[];
    await tester.pumpWidget(
      _app(
        {
          'malId': '42',
          'awMalScore': '8.72',
          'awMalScoringUsers': '12345',
          'awMalRank': '27',
          'awAniListScore': '86',
          'awAniListScoringUsers': '6789',
          'awAniListRank': '31',
        },
        openLink: (uri) async {
          opened.add(uri);
          return true;
        },
      ),
    );
    expect(find.text('8.72'), findsOneWidget);
    expect(find.text('86'), findsOneWidget);
    expect(find.text('عدد المصوّتين: 12,345'), findsOneWidget);
    expect(find.text('عدد المصوّتين: 6,789'), findsOneWidget);
    expect(find.text('الترتيب: #31'), findsOneWidget);
    final mal = tester.getTopRight(find.byKey(_mal));
    final anilist = tester.getTopRight(find.byKey(_aniList));
    expect(mal.dy, anilist.dy);
    expect(mal.dx, greaterThan(anilist.dx));
    expect(opened, isEmpty);
    await tester.tap(find.byKey(_mal));
    await tester.pumpAndSettle();
    expect(opened, [Uri.parse('https://myanimelist.net/manga/42')]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'narrow, large-text layout stacks cards and keeps partial stats',
    (tester) async {
      await tester.pumpWidget(
        _app(
          {
            'awMalRank': '27',
            'awAniListScore': '8.3',
            'awAniListRank': '-2',
            'awAniListScoringUsers': '0',
          },
          width: 280,
          textScale: 1.7,
        ),
      );
      expect(
        tester.getTopLeft(find.byKey(_aniList)).dy,
        greaterThan(tester.getTopLeft(find.byKey(_mal)).dy),
      );
      expect(find.text('الترتيب: #27'), findsOneWidget);
      expect(find.text('عدد المصوّتين: 0'), findsOneWidget);
      expect(find.text('8.3'), findsOneWidget);
      expect(find.byIcon(Icons.open_in_new_rounded), findsNothing);
      expect(find.textContaining('#-2'), findsNothing);
      expect(find.byKey(_names), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('empty/invalid data produces no cards, links or title section', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app({
        'malId': '42/../anime/1',
        'anilistId': '84',
        'awMalScore': '-1',
        'awMalRank': '0',
        'awAniListScore': 'NaN',
        'awAniListScoringUsers': '-14',
        'awAniListRank': 'invalid',
        'awOtherNames': '   ',
      }),
    );
    expect(find.byKey(_mal), findsNothing);
    expect(find.byKey(_aniList), findsNothing);
    expect(find.byKey(_names), findsNothing);
    expect(find.byIcon(Icons.open_in_new_rounded), findsNothing);
  });

  testWidgets('names are expandable, copyable and reset on another manga', (
    tester,
  ) async {
    const names = 'اسم بديل\nA title, with punctuation';
    await tester.pumpWidget(_app({'awOtherNames': names}));
    expect(find.text(names), findsNothing);
    await tester.tap(find.byKey(_names));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(SelectableText, names), findsOneWidget);
    // A new item must not inherit the expanded state.
    await tester.pumpWidget(_app({'awOtherNames': 'عنوان مختلف'}, id: 'other'));
    await tester.pumpAndSettle();
    expect(find.text('عنوان مختلف'), findsNothing);
    await tester.tap(find.byKey(_names));
    await tester.pumpAndSettle();
    expect(find.text('عنوان مختلف'), findsOneWidget);
    await tester.tap(find.byKey(_names));
    await tester.pumpAndSettle();
    expect(find.text('عنوان مختلف'), findsNothing);
  });

  testWidgets(
    'MAL link still works without scores and reports launch failure',
    (tester) async {
      await tester.pumpWidget(
        _app({'malId': '42'}, openLink: (uri) async => false),
      );
      await tester.tap(find.byKey(_mal));
      await tester.pump();
      expect(find.text('تعذّر فتح MyAnimeList'), findsOneWidget);
      expect(find.byKey(_aniList), findsNothing);
    },
  );
}
