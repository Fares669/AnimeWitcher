import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/features/details/presentation/widgets/cinematic_anime_details_hero.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _hero = ValueKey<String>('cinematic-anime-details-hero');
const _banner = ValueKey<String>('cinematic-anime-banner');
const _title = ValueKey<String>('cinematic-anime-title');
const _logo = ValueKey<String>('cinematic-anime-logo');
const _more = ValueKey<String>('cinematic-anime-more');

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
                onMore: () => moreOpens++,
                synopsis: const Text(
                  'Short synopsis for the fiction test.',
                  textAlign: TextAlign.center,
                ),
                actions: const SizedBox(height: 44),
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
}
