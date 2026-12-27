import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/features/details/presentation/widgets/cinematic_anime_details_hero.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_hero_synopsis.dart';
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
      final fade = tester.getRect(find.byKey(_fade));
      final action = tester.getRect(find.byKey(_more));
      // Three lines are visible; the fade belongs only to the last one.
      expect(fade.top, greaterThan(paragraph.top + paragraph.height * 0.5));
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
}
