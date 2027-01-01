import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/network/dio_client_provider.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/anime_logo_settings.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/services/external_clear_logo_service.dart';
import 'package:animewitcher/features/details/presentation/widgets/cinematic_anime_details_hero.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_hero_synopsis.dart';
import 'package:animewitcher/features/details/presentation/widgets/premium_details_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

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

const _aniListCover = 'https://s4.anilist.co/file/test-cover.png';
const _aniListBanner = 'https://s4.anilist.co/file/test-banner.png';
const _nativeBanner = 'https://artwork.fixture.invalid/native-banner.png';
const _localPoster = 'https://artwork.fixture.invalid/local-poster.png';

ImageInfo _frame({required bool portrait}) {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(Colors.teal, ui.BlendMode.src);
  final picture = recorder.endRecording();
  final result = ImageInfo(
    image: picture.toImageSync(portrait ? 12 : 20, portrait ? 20 : 12),
  );
  picture.dispose();
  return result;
}

Future<void> _seedBackdrop(
  String url,
  int? width,
  Future<ImageInfo> frame,
) async {
  final provider = ResizeImage.resizeIfNeeded(
    width,
    null,
    CachedNetworkImageProvider(url, cacheManager: posterCacheManager),
  );
  final key = await provider.obtainKey(ImageConfiguration.empty);
  imageCache.putIfAbsent(key, () => OneFrameImageStreamCompleter(frame));
}

Finder _backdropImage(String url) =>
    find.byKey(ValueKey<String>('cinematic-anime-image:$url'));

Finder _decodedBackdrop(String url) => find.descendant(
  of: _backdropImage(url),
  matching: find.byWidgetPredicate(
    (widget) => widget is RawImage && widget.image != null,
  ),
);

class _LogoSettings extends AnimeLogoSettingsController {
  _LogoSettings([this.settings = const AnimeLogoSettings()]);

  final AnimeLogoSettings settings;

  @override
  Future<AnimeLogoSettings> build() async => settings;
}

class _CinematicArtworkPaths extends PathProviderPlatform {
  _CinematicArtworkPaths(this.root);
  final String root;
  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory cacheDirectory;
  late PathProviderPlatform originalPaths;
  setUpAll(() async {
    cacheDirectory = await Directory.systemTemp.createTemp(
      'cinematic-artwork-widget-',
    );
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _CinematicArtworkPaths(cacheDirectory.path);
    // Keep cache startup outside widget FakeAsync even though image frames
    // are injected through the real decoded image cache.
    await posterCacheManager.getFileFromCache('cinematic-widget-init');
    await CachedNetworkImageProvider.defaultCacheManager.getFileFromCache(
      'cinematic-widget-init',
    );
  });
  tearDownAll(() async {
    try {
      await posterCacheManager.dispose();
      await CachedNetworkImageProvider.defaultCacheManager.dispose();
      await cacheDirectory.delete(recursive: true);
    } finally {
      PathProviderPlatform.instance = originalPaths;
    }
  });

  // The generic item fields deliberately contain legacy AniList artwork.
  // Native provenance, including explicit absence, must override them.
  for (final scenario in [
    'native',
    'native banner decode failure',
    'native poster decode failure',
    'missing native banner',
    'missing native poster',
    'missing both native images',
  ]) {
    testWidgets('orientation chooses only decoded native artwork: $scenario', (
      tester,
    ) async {
      final quality = highQualityArtwork.value;
      highQualityArtwork.value = true;
      // The large physical-pixel budget uses the original encoded image
      // provider directly in both orientations, so fixed in-memory frames
      // exercise the real fallback chain without any remote image reads.
      tester.view.physicalSize = const Size(1950, 4220);
      tester.view.devicePixelRatio = 5;
      addTearDown(() {
        tester.view.reset();
        highQualityArtwork.value = quality;
        imageCache
          ..clear()
          ..clearLiveImages();
      });

      final bothMissing = scenario == 'missing both native images';
      final posterMissing = bothMissing || scenario == 'missing native poster';
      final bannerMissing = bothMissing || scenario == 'missing native banner';
      final posterFails = scenario == 'native poster decode failure';
      final bannerFails = scenario == 'native banner decode failure';
      final item = MultimediaItem(
        title: 'Responsive native artwork',
        url: 'https://example.test/works/responsive',
        provider: 'animewitcher',
        posterUrl: _aniListCover,
        fullPosterUrl: _aniListCover,
        bannerUrl: _aniListBanner,
        contentType: MultimediaContentType.anime,
        syncData: {
          'anilistId': '97940',
          nativeAnimePosterSyncKey: posterMissing ? '' : _localPoster,
          nativeAnimeBannerSyncKey: bannerMissing ? '' : _nativeBanner,
        },
      );
      // Both stale AniList images could decode, but should never mount.
      await _seedBackdrop(
        _aniListCover,
        null,
        SynchronousFuture(_frame(portrait: true)),
      );
      await _seedBackdrop(
        _aniListBanner,
        null,
        SynchronousFuture(_frame(portrait: false)),
      );
      final posterFrame = Completer<ImageInfo>();
      await _seedBackdrop(
        _localPoster,
        null,
        posterFails
            ? posterFrame.future
            : SynchronousFuture(_frame(portrait: true)),
      );
      final bannerFrame = Completer<ImageInfo>();
      await _seedBackdrop(
        _nativeBanner,
        null,
        bannerFails
            ? bannerFrame.future
            : SynchronousFuture(_frame(portrait: false)),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            animeLogoSettingsProvider.overrideWith(_LogoSettings.new),
            animeHeroArtworkProvider.overrideWith(
              (_, _) => (logoUrl: null, bannerUrl: null),
            ),
            dioClientProvider.overrideWith(
              (_) => throw StateError('Native artwork needs no metadata API'),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: CinematicAnimeDetailsHero(
                item: item,
                compact: true,
                onRefresh: () async {},
                synopsis: const SizedBox(height: 20),
                actions: const SizedBox(height: 44),
                slivers: const [],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (posterFails) {
        expect(_backdropImage(_localPoster), findsOneWidget);
        posterFrame.completeError(StateError('Native poster decode failed'));
        await tester.pumpAndSettle();
      }

      if (bothMissing) {
        expect(_backdropImage(_localPoster), findsNothing);
        expect(_backdropImage(_nativeBanner), findsNothing);
      } else {
        final portraitUrl = posterMissing || posterFails
            ? _nativeBanner
            : _localPoster;
        expect(_decodedBackdrop(portraitUrl), findsOneWidget);
        expect(
          tester.widget<Image>(_backdropImage(portraitUrl)).alignment,
          portraitUrl == _localPoster
              ? Alignment.topCenter
              : const Alignment(0, -0.12),
        );
      }
      expect(_backdropImage(_aniListCover), findsNothing);
      expect(_backdropImage(_aniListBanner), findsNothing);
      tester.view.physicalSize = const Size(4220, 1950);
      await tester.pumpAndSettle();

      if (bannerFails) {
        expect(_backdropImage(_nativeBanner), findsOneWidget);
        bannerFrame.completeError(StateError('Native banner decode failed'));
        await tester.pumpAndSettle();
      }
      if (bothMissing) {
        expect(_backdropImage(_localPoster), findsNothing);
        expect(_backdropImage(_nativeBanner), findsNothing);
      } else {
        final landscapeUrl = bannerMissing || bannerFails
            ? _localPoster
            : _nativeBanner;
        expect(_decodedBackdrop(landscapeUrl), findsOneWidget);
        expect(
          tester.widget<Image>(_backdropImage(landscapeUrl)).alignment,
          landscapeUrl == _localPoster
              ? const Alignment(0, -0.64)
              : const Alignment(0, -0.12),
        );
      }
      expect(_backdropImage(_aniListCover), findsNothing);
      expect(_backdropImage(_aniListBanner), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final result in [
    'decoded logo',
    'configured Cinemeta first',
    'no logo',
    'absent then late logo',
    'decode failure',
    'lookup timeout',
    'decode timeout',
    'reduced motion',
  ]) {
    testWidgets('cinematic title stays blank then reveals once: $result', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.reset();
        imageCache
          ..clear()
          ..clearLiveImages();
      });
      const logoUrl = 'https://artwork.fixture.invalid/cinemeta-logo.png';
      final lookup = Completer<AnimeHeroArtwork>();
      var lookupResult = lookup.future;
      final configured = result == 'configured Cinemeta first';
      final decoded = Completer<ImageInfo>();
      final item = MultimediaItem(
        title: 'The long title of this anime occupies multiple lines',
        url: 'https://example.test/works/title-reveal',
        posterUrl: '',
        imdbId: configured ? 'tt48276204' : null,
        contentType: MultimediaContentType.anime,
      );
      // 350 logical px is the available title width; the logo itself uses
      // 82 percent of it and requests 25 percent extra decoded pixels.
      final key = await ResizeImage(
        const CachedNetworkImageProvider(logoUrl),
        width: 359,
        height: 98,
        policy: ResizeImagePolicy.fit,
      ).obtainKey(ImageConfiguration.empty);
      imageCache.putIfAbsent(
        key,
        () => OneFrameImageStreamCompleter(decoded.future),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            animeLogoSettingsProvider.overrideWith(
              () => _LogoSettings(
                configured
                    ? const AnimeLogoSettings(
                        order: [
                          AnimeLogoSource.cinemeta,
                          AnimeLogoSource.tmdb,
                          AnimeLogoSource.tvdb,
                        ],
                        tmdbCredential: 'fixture.read.token',
                      )
                    : const AnimeLogoSettings(),
              ),
            ),
            externalClearLogoServiceProvider.overrideWith(
              (_) => throw StateError('Cinemeta wins before external lookup'),
            ),
            animeHeroArtworkProvider.overrideWith((_, _) => lookupResult),
          ],
          child: MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(disableAnimations: result == 'reduced motion'),
              child: child!,
            ),
            home: Scaffold(
              body: CinematicAnimeDetailsHero(
                item: item,
                compact: true,
                onRefresh: () async {},
                synopsis: const SizedBox(height: 20),
                actions: const SizedBox(height: 44),
                slivers: const [],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final slot = find.byKey(const ValueKey('cinematic-anime-title-slot'));
      final opacityKey = find.byKey(
        const ValueKey('cinematic-anime-reveal-opacity'),
      );
      final initialSlot = tester.getRect(slot);
      final initialSynopsis = tester.getRect(find.byKey(_synopsis));
      expect(find.byKey(_title), findsNothing);
      expect(find.byKey(_logo), findsNothing);
      expect(opacityKey, findsNothing);

      final absent = result == 'no logo' || result == 'absent then late logo';
      if (result == 'lookup timeout') {
        await tester.pump(const Duration(seconds: 15));
        await tester.pump();
      } else {
        lookup.complete((logoUrl: absent ? null : logoUrl, bannerUrl: null));
        await tester.pump();
        await tester.pump();
        if (!absent) {
          // A URL is not a decoded image: the original title must stay
          // invisible throughout the second, independent loading stage.
          expect(find.byKey(_title), findsNothing);
          expect(find.byKey(_logo), findsNothing);
          expect(opacityKey, findsNothing);
          expect(tester.getRect(slot), initialSlot);
          expect(tester.getRect(find.byKey(_synopsis)), initialSynopsis);
          if (result == 'decode failure') {
            decoded.completeError(StateError('logo decode failed'));
          } else if (result == 'decode timeout') {
            await tester.pump(const Duration(seconds: 15));
          } else {
            decoded.complete(_frame(portrait: false));
          }
          await tester.pump();
          await tester.pump();
        }
      }

      final showsLogo =
          configured || result == 'decoded logo' || result == 'reduced motion';
      expect(find.byKey(_logo), showsLogo ? findsOneWidget : findsNothing);
      expect(find.byKey(_title), showsLogo ? findsNothing : findsOneWidget);
      expect(tester.getRect(slot), initialSlot);
      expect(tester.getRect(find.byKey(_synopsis)), initialSynopsis);

      double opacity() => tester.widget<Opacity>(opacityKey).opacity;
      if (result == 'reduced motion') {
        expect(opacity(), 1);
      } else {
        expect(opacity(), lessThan(0.1));
        await tester.pump(const Duration(milliseconds: 110));
        expect(opacity(), allOf(greaterThan(0), lessThan(1)));
      }
      await tester.pumpAndSettle();
      expect(opacity(), 1);
      expect(tester.getRect(slot), initialSlot);
      expect(tester.getRect(find.byKey(_synopsis)), initialSynopsis);

      if (result == 'lookup timeout' || result == 'decode timeout') {
        if (result == 'lookup timeout') {
          lookup.complete((logoUrl: logoUrl, bannerUrl: null));
        }
        decoded.complete(_frame(portrait: false));
        await tester.pump();
        expect(find.byKey(_title), findsOneWidget);
        expect(find.byKey(_logo), findsNothing);
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byKey(_title), findsOneWidget);
        expect(find.byKey(_logo), findsNothing);
        expect(opacity(), 1);
      }
      if (result == 'absent then late logo') {
        final container = ProviderScope.containerOf(
          tester.element(slot),
          listen: false,
        );
        final provider = animeHeroArtworkProvider(
          animeHeroArtworkRequest(item),
        );
        lookupResult = Future.value((logoUrl: logoUrl, bannerUrl: null));
        decoded.complete(_frame(portrait: false));
        container.invalidate(provider);
        expect((await container.read(provider.future)).logoUrl, logoUrl);
        await tester.pump();
        expect(find.byKey(_title), findsOneWidget);
        expect(find.byKey(_logo), findsNothing);
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byKey(_title), findsOneWidget);
        expect(find.byKey(_logo), findsNothing);
        expect(opacity(), 1);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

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
            animeLogoSettingsProvider.overrideWith(_LogoSettings.new),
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
      final x = [
        _year,
        _type,
        _status,
        _rating,
      ].map((key) => tester.getCenter(find.byKey(key)).dx).toList();
      for (var i = 1; i < x.length; i++) {
        expect(isRtl ? x[i] < x[i - 1] : x[i] > x[i - 1], isTrue);
      }
      expect(
        tester.getTopLeft(find.byKey(_synopsis)).dy,
        greaterThanOrEqualTo(tester.getRect(find.byKey(_title)).bottom),
      );
      expect(tester.getRect(find.byKey(_synopsis)).bottom, lessThan(meta.top));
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
    testWidgets(
      'More fades only the trailing final line in ${locale.languageCode}',
      (tester) async {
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
        expect(fade.top, closeTo(paragraph.top + paragraph.height * 0.5, 2));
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
      },
    );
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
    testWidgets(
      'cinematic artwork follows scroll and rebound (reduced=$reduceMotion)',
      (tester) async {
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
              animeLogoSettingsProvider.overrideWith(_LogoSettings.new),
              animeHeroArtworkProvider.overrideWith(
                (_, _) => (logoUrl: null, bannerUrl: null),
              ),
            ],
            child: MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(disableAnimations: reduceMotion),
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
        expect(
          tester.getTopLeft(find.byKey(_title)).dy,
          closeTo(initialTitle.dy - 140, 1),
        );
        expect(
          tester.getTopLeft(find.byKey(_shade)).dy,
          closeTo(initialShade.dy - 140, 1),
        );
        expect(
          tester.getTopLeft(find.byKey(_banner)).dy,
          closeTo(initialArtwork.top - (reduceMotion ? 140 : 70), 1),
        );
        expect(
          tester.getRect(find.byKey(_banner)).width,
          closeTo(initialArtwork.width, 1),
        );
        controller.jumpTo(0);
        await tester.pumpAndSettle();
        final pull = await tester.startGesture(const Offset(195, 130));
        await pull.moveBy(const Offset(0, 60));
        await tester.pump(const Duration(milliseconds: 16));
        final overscroll = -controller.offset;
        if (reduceMotion) {
          expect(overscroll, closeTo(0, 1));
          expect(
            tester.getRect(find.byKey(_banner)).width,
            closeTo(initialArtwork.width, 1),
          );
        } else {
          expect(overscroll, greaterThan(0));
          final stretched = tester.getRect(find.byKey(_banner));
          expect(stretched.width, greaterThan(initialArtwork.width));
          expect(
            stretched.width,
            lessThanOrEqualTo(initialArtwork.width * 1.10),
          );
          expect(stretched.top, closeTo(initialArtwork.top, 1));
          expect(
            tester.getTopLeft(find.byKey(_title)).dy,
            closeTo(initialTitle.dy + overscroll, 1),
          );
        }
        await pull.up();
        await tester.pumpAndSettle();
        expect(controller.offset, closeTo(0, 1));
        expect(
          tester.getRect(find.byKey(_banner)).width,
          closeTo(initialArtwork.width, 1),
        );
        expect(
          tester.getTopLeft(find.byKey(_title)).dy,
          closeTo(initialTitle.dy, 1),
        );
        expect(tester.takeException(), isNull);
      },
    );
  }
}
