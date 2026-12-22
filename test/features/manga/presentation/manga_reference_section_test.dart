import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_manga_mapping.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/widgets/m3_feedback_pill.dart';
import 'package:animewitcher/core/widgets/m3_toast_overlay.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_information_section.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_reference_section.dart';
import 'package:animewitcher/features/details/presentation/details_ratings.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_ratings_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(
  Map<String, String> data, {
  Future<bool> Function(Uri)? openLink,
  double width = 375,
  double textScale = 1,
  String id = 'reference',
  ThemeData? theme,
  bool showInformation = false,
}) {
  final item = MultimediaItem(
    title: 'عنوان',
    url: 'https://example.test/manga/$id',
    posterUrl: '',
    contentType: MultimediaContentType.manga,
    syncData: data,
  );
  final app = MaterialApp(
    theme: theme,
    builder: (_, child) => M3ToastOverlay(child: child!),
    home: Scaffold(
      body: Directionality(
        textDirection: TextDirection.rtl,
        child: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
          child: SingleChildScrollView(
            child: SizedBox(
              width: width,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DetailsRatingsSummary(
                    ratings: AnimeDetailsRatings.fromItem(item),
                    openLink: openLink,
                  ),
                  if (showInformation) MangaInformationSection(item: item),
                  MangaReferenceSection(item: item),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  return ProviderScope(
    overrides: [
      deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
    ],
    child: app,
  );
}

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

  testWidgets('poster badges keep both native scales and exact manga links', (
    tester,
  ) async {
    final opened = <Uri>[];
    await tester.pumpWidget(
      _app(
        {
          'malId': '42',
          'anilistId': '84',
          'awMalScore': '8.72',
          'awAniListScore': '86',
          'awScore': '7.9',
          'awMalScoringUsers': '12345',
          'awAniListRank': '31',
        },
        openLink: (uri) async {
          opened.add(uri);
          return true;
        },
      ),
    );
    expect(find.text('7.9'), findsOneWidget);
    expect(find.text('8.72'), findsOneWidget);
    expect(find.text('86%'), findsOneWidget);
    expect(find.textContaining('عدد المصوّتين'), findsNothing);
    expect(find.textContaining('الترتيب'), findsNothing);
    final mal = tester.getRect(find.byKey(_mal));
    final aniList = tester.getRect(find.byKey(_aniList));
    expect(mal.overlaps(aniList), isFalse);
    expect(mal.center.dy, closeTo(aniList.center.dy, 1));
    expect(opened, isEmpty);
    await tester.tap(find.byKey(_mal));
    await tester.tap(find.byKey(_aniList));
    await tester.pumpAndSettle();
    expect(opened, [
      Uri.parse('https://myanimelist.net/manga/42'),
      Uri.parse('https://anilist.co/manga/84'),
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'narrow large-text header wraps without overlapping or clipping',
    (tester) async {
      await tester.pumpWidget(
        _app(
          {'awMalScore': '٨٫٧', 'awAniListScore': '86', 'awScore': '8.23'},
          width: 130,
          textScale: 1.8,
        ),
      );
      final mal = tester.getRect(find.byKey(_mal));
      final aniList = tester.getRect(find.byKey(_aniList));
      final native = tester.getRect(
        find.byKey(kDetailsRatingsCompactWitcherKey),
      );
      final header = tester.getRect(find.byType(DetailsRatingsSummary));
      for (final rect in [mal, aniList, native]) {
        expect(rect.left, greaterThanOrEqualTo(header.left - 0.01));
        expect(rect.right, lessThanOrEqualTo(header.right + 0.01));
      }
      expect(mal.overlaps(aniList), isFalse);
      expect(native.overlaps(mal), isFalse);
      expect(aniList.top, greaterThanOrEqualTo(mal.bottom));
      expect(find.text('8.7'), findsOneWidget);
      expect(find.byType(InkWell), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('omits unavailable scores, even with a rank or reference ID', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app({
        'malId': '42',
        'anilistId': '84',
        'awMalRank': '10',
        'awAniListScoringUsers': '500',
        'awMalScore': '10.1',
        'awAniListScore': 'NaN',
        'awOtherNames': ' ',
      }),
    );
    expect(find.byKey(_mal), findsNothing);
    expect(find.byKey(_aniList), findsNothing);
    expect(find.byKey(kDetailsRatingsCompactKey), findsNothing);
    expect(find.byKey(_names), findsNothing);
    await tester.pumpWidget(
      _app({'awMalScore': '-8', 'awAniListScore': '100'}),
    );
    expect(find.byKey(_mal), findsNothing);
    expect(find.text('100%'), findsOneWidget);
    await tester.pumpWidget(
      _app({'awMalScore': '10', 'awAniListScore': '101'}),
    );
    expect(find.text('10'), findsOneWidget);
    expect(find.byKey(_aniList), findsNothing);
  });

  testWidgets(
    'names are open and copyable by default; collapse is saved per manga',
    (tester) async {
      const names = 'اسم بديل\nA title, with punctuation';
      final heading = find.text('أسماء أخرى');
      await tester.pumpWidget(_app({'awOtherNames': names}));
      expect(find.widgetWithText(SelectableText, names), findsOneWidget);
      await tester.tap(heading);
      await tester.pumpAndSettle();
      expect(find.text(names), findsNothing);

      // Another manga starts open even though the previous one was collapsed.
      await tester.pumpWidget(
        _app({'awOtherNames': 'عنوان مختلف'}, id: 'other'),
      );
      await tester.pumpAndSettle();
      expect(find.text('عنوان مختلف'), findsOneWidget);
      await tester.pumpWidget(_app({'awOtherNames': names}));
      await tester.pumpAndSettle();
      expect(find.text(names), findsNothing);
      await tester.tap(heading);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(SelectableText, names), findsOneWidget);
    },
  );

  for (final dark in [false, true]) {
    testWidgets(
      'names match manga information with a neutral chevron (dark=$dark)',
      (tester) async {
        final theme = dark
            ? AppTheme.createDarkTheme(null)
            : AppTheme.createLightTheme(null);
        const names = 'اسم بديل';
        const type = 'مانهوا';
        await tester.pumpWidget(
          _app(
            {'awOtherNames': names, 'awType': type},
            theme: theme,
            showInformation: true,
          ),
        );

        final heading = find.text('أسماء أخرى');
        expect(
          tester.widget<Text>(heading).style,
          tester.widget<Text>(find.text('النوع')).style,
        );
        final infoStyle = tester.widget<Text>(find.text(type)).style!;
        final namesStyle = tester
            .widget<SelectableText>(find.widgetWithText(SelectableText, names))
            .style!;
        expect(namesStyle.fontSize, infoStyle.fontSize);
        expect(namesStyle.color, infoStyle.color);

        final chevron = find.byIcon(Icons.expand_more);
        Color? chevronColor() => IconTheme.of(tester.element(chevron)).color;
        expect(chevronColor(), theme.colorScheme.onSurfaceVariant);
        await tester.tap(heading);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(chevronColor(), theme.colorScheme.onSurfaceVariant);
        await tester.pumpAndSettle();
        expect(chevronColor(), theme.colorScheme.onSurfaceVariant);
        expect(find.text(names), findsNothing);
      },
    );
  }

  testWidgets(
    'scored MAL badge reports launch failure; bad references stay inert',
    (tester) async {
      await tester.pumpWidget(
        _app({
          'malId': '42',
          'awMalScore': '7',
        }, openLink: (uri) async => false),
      );
      await tester.tap(find.byKey(_mal));
      await tester.pumpAndSettle();
      final failure = find.text('تعذّر فتح MyAnimeList');
      expect(failure.hitTestable(), findsOneWidget);
      expect(
        find.ancestor(of: failure, matching: find.byType(M3FeedbackPill)),
        findsOneWidget,
      );
      expect(find.byType(SnackBar), findsNothing);
      expect(find.byKey(_aniList), findsNothing);
      await tester.pumpWidget(
        _app({'malId': '42/../anime/1', 'awMalScore': '7'}),
      );
      expect(find.byKey(_mal), findsOneWidget);
      expect(find.byTooltip('فتح صفحة المانغا في MyAnimeList'), findsNothing);
    },
  );
}
