import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/widgets/anime_overview_sheet.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_extra_tabs.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_hero_synopsis.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _open = ValueKey('open-overview-test');
const _overview = ValueKey('cinematic-anime-overview');
const _scroll = ValueKey('cinematic-anime-overview-scroll');
const _close = ValueKey('cinematic-anime-overview-close');
const _synopsis =
    'A moonlit city wakes to find its train station missing. An apprentice '
    'mapmaker follows the last line on a midnight timetable into a valley '
    'that remembers everyone who has ever left it. The passengers must '
    'choose between the comfortable memories the valley offers and a real '
    'life waiting to be rebuilt on the other side of the mountains.';

MultimediaItem _fixture({String synopsis = _synopsis}) => MultimediaItem(
  title: 'The Midnight Timetable',
  url: 'test://overview-fixture',
  posterUrl: '',
  contentType: MultimediaContentType.anime,
  description: synopsis,
  year: 2024,
  catalogType: 'مسلسل',
  contentRating: 'PG-13',
  duration: 24,
  tags: const ['مغامرات, غموض', 'غموض'],
  syncData: const {'awStudio': 'Lantern', 'awCountry': 'اليابان'},
  trailers: [
    Trailer(url: ' https://example.com/a-trailer '),
    Trailer(url: 'https://example.com/a-trailer'),
    Trailer(url: 'javascript:ignored'),
  ],
);

class _LoadedDetails extends DetailsController {
  _LoadedDetails(this.item);

  final MultimediaItem item;

  @override
  DetailsState build(String itemUrl) => DetailsState(
    item: item,
    details: AsyncData(item),
    trailers: AsyncData(item.trailers!),
    basicDetailsResolved: true,
  );

  void replaceSynopsis(String synopsis) {
    final next = item.copyWith(description: synopsis);
    state = state.copyWith(item: next, details: AsyncData(next));
  }
}

Future<_LoadedDetails> _pumpHost(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  Locale locale = const Locale('en'),
  bool reducedMotion = false,
  double textScale = 1,
  ValueChanged<int>? onTabVisible,
  ValueChanged<String>? onGenreSelected,
  ThemeData? theme,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final item = _fixture();
  final controller = _LoadedDetails(item);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        detailsControllerProvider(detailsControllerKey(item))
            .overrideWith(() => controller),
      ],
      child: MaterialApp(
        theme: theme ?? ThemeData.dark(useMaterial3: true),
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: reducedMotion,
            textScaler: TextScaler.linear(textScale),
          ),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                key: _open,
                onPressed: () => unawaited(
                  showAnimeOverviewSheet(
                    context: context,
                    item: item,
                    entryItem: item,
                    onGenreTap: onGenreSelected == null
                        ? null
                        : (_, _, genre) => onGenreSelected(genre),
                    extraTabsBuilder: (_, _) => DetailsExtraTabs(
                      similar: const AsyncData([]),
                      related: const AsyncData([]),
                      relatedHasMore: false,
                      cast: const AsyncData([]),
                      initialIndex: detailsExtraRelatedTabIndex,
                      compactEmpty: true,
                      onTabBecameVisible: (index) => onTabVisible?.call(index),
                      onAnimeTap: (_) {},
                      onCharacterTap: (_) {},
                    ),
                  ),
                ),
                child: const Text('Open overview'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  return controller;
}

Finder _verticalOverviewScroll() => find
    .descendant(
      of: find.byKey(_scroll),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable && widget.axisDirection == AxisDirection.down,
      ),
    )
    .first;

void main() {
  testWidgets('overview rises from below and dismisses downward', (
    tester,
  ) async {
    final selectedGenres = <String>[];
    final controller = await _pumpHost(
      tester,
      onGenreSelected: selectedGenres.add,
    );
    expect(find.byKey(_overview), findsNothing);
    await tester.tap(find.byKey(_open));
    await tester.pump();
    final overview = find.byKey(_overview);
    final start = tester.getTopLeft(overview).dy;
    expect(start, greaterThanOrEqualTo(844));
    await tester.pump(const Duration(milliseconds: 145));
    final opening = tester.getTopLeft(overview).dy;
    await tester.pumpAndSettle();
    final settled = tester.getTopLeft(overview).dy;
    expect(settled, greaterThanOrEqualTo(0));
    expect(opening, allOf(greaterThan(settled), lessThan(start)));
    expect(find.text('Anime details'), findsOneWidget);
    expect(find.text('Synopsis'), findsOneWidget);
    expect(tester.widget<Text>(find.text(_synopsis)).maxLines, isNull);
    expect(find.byType(DetailsHeroSynopsis), findsOneWidget);
    expect(find.text('Information'), findsOneWidget);
    expect(find.text('Lantern'), findsOneWidget);
    expect(find.text('Show more'), findsNothing);
    final mystery = find.widgetWithText(ActionChip, 'Mystery');
    await tester.scrollUntilVisible(
      mystery,
      180,
      scrollable: _verticalOverviewScroll(),
    );
    await tester.pumpAndSettle();
    expect(mystery.hitTestable(), findsOneWidget);
    await tester.tap(mystery.hitTestable());
    expect(selectedGenres, ['غموض']);

    tester.state<ScrollableState>(_verticalOverviewScroll()).position.jumpTo(0);
    await tester.pumpAndSettle();
    const refreshed = 'An updated plot arrives from the same title provider.';
    controller.replaceSynopsis(refreshed);
    await tester.pumpAndSettle();
    expect(find.text(refreshed), findsOneWidget);
    await tester.tap(find.byKey(_close));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 145));
    expect(
      tester.getTopLeft(overview).dy,
      allOf(greaterThan(settled), lessThan(start)),
    );
    await tester.pumpAndSettle();
    expect(overview, findsNothing);
    expect(find.byKey(_open), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('explore and news have independent sections and lazy tabs', (
    tester,
  ) async {
    final openedTabs = <int>[];
    await _pumpHost(
      tester,
      size: const Size(390, 600),
      onTabVisible: openedTabs.add,
    );
    await tester.tap(find.byKey(_open));
    await tester.pumpAndSettle();
    expect(openedTabs, isEmpty);
    await tester.scrollUntilVisible(
      find.text('Watch trailer'),
      170,
      scrollable: _verticalOverviewScroll(),
    );
    expect(find.text('Watch trailer'), findsOneWidget);
    expect(find.text('Trailer 1'), findsNothing);

    await tester.scrollUntilVisible(
      find.text('Related works'),
      140,
      scrollable: _verticalOverviewScroll(),
    );
    await tester.pumpAndSettle();
    expect(openedTabs, [detailsExtraRelatedTabIndex]);
    await tester.tap(find.text('Characters'));
    await tester.pumpAndSettle();
    expect(openedTabs, [
      detailsExtraRelatedTabIndex,
      detailsExtraCharactersTabIndex,
    ]);
    await tester.scrollUntilVisible(
      find.text('Anime News'),
      135,
      scrollable: _verticalOverviewScroll(),
    );
    expect(
      find.text('This source has no news feed for this anime.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Arabic overview remains scrollable at enlarged landscape type', (
    tester,
  ) async {
    await _pumpHost(
      tester,
      size: const Size(844, 390),
      locale: const Locale('ar'),
      reducedMotion: true,
      textScale: 1.9,
    );
    await tester.tap(find.byKey(_open));
    await tester.pump();
    final overview = find.byKey(_overview);
    final initialTop = tester.getTopLeft(overview).dy;
    expect(initialTop, inInclusiveRange(0.0, 20.0));
    final route = ModalRoute.of(tester.element(overview))!;
    expect(route.transitionDuration, Duration.zero);
    expect(route.reverseTransitionDuration, Duration.zero);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(overview).dy, initialTop);
    expect(find.text('تفاصيل الأنمي'), findsOneWidget);
    final close = tester.getCenter(find.byKey(_close));
    final title = tester.getCenter(find.text('The Midnight Timetable'));
    expect(close.dx, lessThan(title.dx));
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await tester.pumpAndSettle();
    expect(
      tester.state<ScrollableState>(_verticalOverviewScroll()).position.pixels,
      greaterThan(0),
    );
    await tester.scrollUntilVisible(
      find.text('العروض الدعائية'),
      160,
      scrollable: _verticalOverviewScroll(),
    );
    expect(tester.takeException(), isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(_overview), findsNothing);
  });

  testWidgets('Arabic genre actions use the bundled application typeface', (
    tester,
  ) async {
    final selected = <String>[];
    await _pumpHost(
      tester,
      locale: const Locale('ar'),
      theme: AppTheme.createDarkTheme(null),
      onGenreSelected: selected.add,
    );
    await tester.tap(find.byKey(_open));
    await tester.pumpAndSettle();
    final chip = find.widgetWithText(ActionChip, 'غموض');
    await tester.scrollUntilVisible(
      chip,
      180,
      scrollable: _verticalOverviewScroll(),
    );
    await tester.pumpAndSettle();
    final widget = tester.widget<ActionChip>(chip);
    expect(widget.labelStyle?.fontFamily, AppTheme.appFontFamily);
    expect((widget.label as Text).style?.fontFamily, AppTheme.appFontFamily);
    expect(chip.hitTestable(), findsOneWidget);
    await tester.tap(chip.hitTestable());
    expect(selected, ['غموض']);
    expect(tester.takeException(), isNull);
  });
}
