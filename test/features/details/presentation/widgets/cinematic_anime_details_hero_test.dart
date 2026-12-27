import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/features/details/presentation/widgets/cinematic_anime_details_hero.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_hero_synopsis.dart';
import 'package:animewitcher/features/details/presentation/widgets/premium_details_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _hero = ValueKey<String>('cinematic-anime-details-hero');
const _banner = ValueKey<String>('cinematic-anime-banner');
const _title = ValueKey<String>('cinematic-anime-title');
const _logo = ValueKey<String>('cinematic-anime-logo');
const _more = ValueKey<String>('cinematic-anime-more');
const _fade = ValueKey<String>('cinematic-anime-synopsis-fade');
const _shade = ValueKey<String>('cinematic-anime-parallax-gradient');
const _scroll = PageStorageKey<String>('cinematic-anime-details-scroll');
const _metadata = ValueKey<String>('cinematic-anime-metadata');
const _synopsis = ValueKey<String>('cinematic-anime-synopsis');
const _actions = ValueKey<String>('cinematic-anime-actions');
const _rating = ValueKey<String>('cinematic-anime-rating');
const _year = ValueKey<String>('cinematic-anime-meta-year');
const _type = ValueKey<String>('cinematic-anime-meta-type');
const _status = ValueKey<String>('cinematic-anime-meta-status');

const _viewportCases = [
  (size: Size(390, 844), locale: Locale('ar'), compact: true),
  (size: Size(844, 390), locale: Locale('ar'), compact: true),
  (size: Size(1440, 900), locale: Locale('en'), compact: false),
];

void main() {
  for (final scenario in _viewportCases) {
    testWidgets('cinematic fallback and More fit ${scenario.size}', (
      tester,
    ) async {
      tester.view.physicalSize = scenario.size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var moreOpens = 0;
      var reports = 0;
      final item = MultimediaItem(
        title: 'Fixture anime title',
        url: 'https://example.test/works/fixture',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
        year: 2017,
        catalogType: 'مسلسل',
        status: ShowStatus.completed,
        score: 8.2,
        contentRating: '13+',
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            animeHeroArtworkProvider.overrideWith(
              (_, _) => (logoUrl: null, bannerUrl: null),
            ),
          ],
          child: MaterialApp(
            locale: scenario.locale,
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Scaffold(
              body: CinematicAnimeDetailsHero(
                key: _hero,
                item: item,
                compact: scenario.compact,
                onRefresh: () async {},
                synopsis: DetailsHeroSynopsis(
                  original: 'Short synopsis for the fiction test.',
                  resolved: null,
                  mode: DetailsHeroSynopsisMode.excerpt,
                  onMore: () => moreOpens++,
                ),
                actions: const SizedBox(height: 44),
                reportAction: IconButton(
                  icon: const Icon(Icons.flag_outlined),
                  onPressed: () => reports++,
                ),
                slivers: const [
                  SliverToBoxAdapter(child: Text('Existing episode section')),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(_hero), findsOneWidget);
      expect(find.byKey(_banner), findsOneWidget);
      expect(tester.getSize(find.byKey(_banner)).width, scenario.size.width);
      expect(find.byKey(_logo), findsNothing);
      expect(find.byKey(_title), findsOneWidget);
      expect(find.byKey(_metadata), findsOneWidget);
      expect(find.byKey(_rating), findsOneWidget);
      expect(find.text('8.2'), findsOneWidget);
      final meta = tester.getRect(find.byKey(_metadata));
      for (final key in [_year, _type, _status, _rating]) {
        expect(
          tester.getCenter(find.byKey(key)).dy,
          closeTo(meta.center.dy, 1),
        );
      }
      final isRtl = scenario.locale.languageCode == 'ar';
      final x = [_year, _type, _status, _rating]
          .map((key) => tester.getCenter(find.byKey(key)).dx)
          .toList();
      for (var i = 1; i < x.length; i++) {
        expect(isRtl ? x[i] < x[i - 1] : x[i] > x[i - 1], isTrue);
      }
      expect(
        tester.getTopLeft(find.byKey(_synopsis)).dy,
        greaterThanOrEqualTo(tester.getRect(find.byKey(_title)).bottom),
      );
      expect(
        tester.getRect(find.byKey(_synopsis)).bottom,
        lessThan(meta.top),
      );
      expect(
        tester.getTopLeft(find.byKey(_actions)).dy,
        greaterThan(meta.bottom),
      );
      expect(find.byIcon(Icons.fullscreen_rounded), findsNothing);
      await tester.tap(find.byIcon(Icons.flag_outlined));
      expect(reports, 1);
      expect(
        tester.getCenter(find.byKey(_title)).dx,
        closeTo(scenario.size.width / 2, 1),
      );
      expect(
        find.byKey(const ValueKey<String>('details-hero-poster')),
        findsNothing,
      );

      final more = find.byKey(_more);
      await tester.ensureVisible(more);
      await tester.pumpAndSettle();
      await tester.tap(more);
      expect(moreOpens, 1);
      expect(find.text('Existing episode section'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('cinematic metadata preserves real source rating from card', (
    tester,
  ) async {
    final resolved = MultimediaItem(
      title: 'Sparse details',
      url: 'https://example.test/details/sparse',
      posterUrl: '',
      contentType: MultimediaContentType.anime,
    );
    final card = resolved.copyWith(
      year: 2026,
      score: 8.15,
      syncData: const {'awMalScore': '8.15'},
    );
    Widget page(MultimediaItem? fallback) => ProviderScope(
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SizedBox(
            width: 340,
            child: MetadataBar(
              item: resolved,
              fallbackItem: fallback,
              cinematic: true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpWidget(page(card));
    expect(find.byKey(_rating), findsOneWidget);
    expect(find.text('MAL'), findsOneWidget);
    expect(find.text('8.15'), findsOneWidget);
    expect(find.text('2026'), findsOneWidget);
    await tester.pumpWidget(page(null));
    expect(find.byKey(_rating), findsNothing);
    expect(find.byKey(_year), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final locale in const [Locale('en'), Locale('ar')]) {
    testWidgets('More fades only the trailing final line in ${locale.languageCode}', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var opens = 0;
      final rtl = locale.languageCode == 'ar';
      final story = List.filled(
        10,
        rtl
            ? 'في مملكة بعيدة يبدأ الأصدقاء رحلة مليئة بالمغامرات والتحديات.'
            : 'In a distant kingdom, the friends set out on an extraordinary adventure.',
      ).join(' ');
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            locale: locale,
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 340,
                  child: DetailsHeroSynopsis(
                    original: story,
                    resolved: null,
                    mode: DetailsHeroSynopsisMode.excerpt,
                    onMore: () => opens++,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final paragraph = tester.getRect(find.text(story));
      final mask = tester.widget<SynopsisTailFade>(find.byKey(_fade));
      final fade = mask.fadeRect.shift(tester.getTopLeft(find.byKey(_fade)));
      final action = tester.getRect(find.byKey(_more));
      // Two lines are visible; the fade belongs only to the second one.
      expect(tester.widget<Text>(find.text(story)).maxLines, 2);
      expect(
        fade.top,
        closeTo(paragraph.top + paragraph.height * 0.5, 2),
      );
      expect(fade.bottom, closeTo(paragraph.bottom, 1));
      expect(fade.width, lessThan(paragraph.width / 2));
      expect(
        rtl ? action.left : action.right,
        closeTo(rtl ? paragraph.left : paragraph.right, 1),
      );
      expect(tester.widget(find.byKey(_more)), isA<TextButton>());
      await tester.tap(find.byKey(_more));
      expect(opens, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('More stays available without a synopsis', (tester) async {
    var opens = 0;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: SizedBox(
              width: 300,
              child: DetailsHeroSynopsis(
                original: null,
                resolved: null,
                mode: DetailsHeroSynopsisMode.excerpt,
                onMore: () => opens++,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(_fade), findsNothing);
    await tester.tap(find.byKey(_more));
    expect(opens, 1);
  });

  for (final reduceMotion in [false, true]) {
    testWidgets('cinematic artwork follows scroll and rebound (reduced=$reduceMotion)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final item = MultimediaItem(
        title: 'Parallax title',
        url: 'https://example.test/works/parallax',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            animeHeroArtworkProvider.overrideWith(
              (_, _) => (logoUrl: null, bannerUrl: null),
            ),
          ],
          child: MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
              child: child!,
            ),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: CinematicAnimeDetailsHero(
                key: _hero,
                item: item,
                compact: true,
                onRefresh: () async {},
                synopsis: DetailsHeroSynopsis(
                  original: 'A test story over the moving picture.',
                  resolved: null,
                  mode: DetailsHeroSynopsisMode.excerpt,
                  onMore: () {},
                ),
                actions: const SizedBox(height: 44),
                slivers: const [
                  SliverToBoxAdapter(child: SizedBox(height: 1600)),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final controller = PrimaryScrollController.of(
        tester.element(find.byKey(_scroll)),
      );
      final initialArtwork = tester.getRect(find.byKey(_banner));
      final initialTitle = tester.getTopLeft(find.byKey(_title));
      final initialShade = tester.getTopLeft(find.byKey(_shade));
      controller.jumpTo(140);
      await tester.pump();
      expect(tester.getTopLeft(find.byKey(_title)).dy, closeTo(initialTitle.dy - 140, 1));
      expect(tester.getTopLeft(find.byKey(_shade)).dy, closeTo(initialShade.dy - 140, 1));
      expect(tester.getTopLeft(find.byKey(_banner)).dy, closeTo(initialArtwork.top - (reduceMotion ? 140 : 70), 1));
      expect(tester.getRect(find.byKey(_banner)).width, closeTo(initialArtwork.width, 1));
      controller.jumpTo(0);
      await tester.pumpAndSettle();
      final pull = await tester.startGesture(const Offset(195, 130));
      await pull.moveBy(const Offset(0, 60));
      await tester.pump(const Duration(milliseconds: 16));
      final overscroll = -controller.offset;
      if (reduceMotion) {
        expect(overscroll, closeTo(0, 1));
        expect(tester.getRect(find.byKey(_banner)).width, closeTo(initialArtwork.width, 1));
      } else {
        expect(overscroll, greaterThan(0));
        final stretched = tester.getRect(find.byKey(_banner));
        expect(stretched.width, greaterThan(initialArtwork.width));
        expect(stretched.width, lessThanOrEqualTo(initialArtwork.width * 1.10));
        expect(stretched.top, closeTo(initialArtwork.top, 1));
        expect(tester.getTopLeft(find.byKey(_title)).dy, closeTo(initialTitle.dy + overscroll, 1));
      }
      await pull.up();
      await tester.pumpAndSettle();
      expect(controller.offset, closeTo(0, 1));
      expect(tester.getRect(find.byKey(_banner)).width, closeTo(initialArtwork.width, 1));
      expect(tester.getTopLeft(find.byKey(_title)).dy, closeTo(initialTitle.dy, 1));
      expect(tester.takeException(), isNull);
    });
  }
}
