import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/network/home_hero_logo_disk_cache.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/services/animap_service.dart';
import 'package:animewitcher/core/services/anime_clear_logo_candidates.dart';
import 'package:animewitcher/core/services/anime_logo_settings.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/services/external_clear_logo_service.dart';
import 'package:animewitcher/core/services/home_hero_logo_cache.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/details/presentation/widgets/cinematic_anime_details_hero.dart';
import 'package:animewitcher/features/home/presentation/home_screen.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_hero_carousel.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_hero_cinematic_title.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/search/data/mal_rankings.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/cinematic_logo_sequence.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:file/local.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:octo_image/octo_image.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../../support/debug_shots.dart';
import '../../../../support/memory_storage_service.dart';

const _title = 'حارس الشفق';
const _genre = 'فانتازيا';
const _imdbId = 'tt48276204';
const _cover = 'https://hero-cinematic.fixture.invalid/cover.png';
const _nativePoster =
    'https://hero-cinematic.fixture.invalid/native-poster.png';
const _outsidePoster =
    'https://s4.anilist.co/file/anilistcdn/media/anime/banner/test-fixture.jpg';
const _logo = 'https://hero-cinematic.fixture.invalid/clearlogo.png';
const _oldLogo = 'https://hero-cinematic.fixture.invalid/old-anizip.png';
const _accent = Color(0xff9eeffc);
const _frameKey = ValueKey('home-cinematic-frame');
final _logoFinder = find.byKey(const ValueKey('home-hero-clear-logo'));
final _revealFinder = find.byKey(const ValueKey('home-hero-caption-reveal'));
final _fallbackFinder = find.byKey(
  const ValueKey('home-hero-clear-logo-fallback'),
);

final class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

// A fallback already warmed by the ordinary Home route must not override
// the optional native-only backdrop, even if the global setting stays on.
final class _CachedOutsideArtwork extends Fake
    implements ArtworkFallbackService {
  int cachedReads = 0;
  int networkReads = 0;

  @override
  String? cachedAnimeResolution(int malId, {required bool preferBanner}) {
    cachedReads++;
    return _outsidePoster;
  }

  @override
  Future<String?> bannerFor(int malId) async {
    networkReads++;
    return _outsidePoster;
  }
}

final class _FixtureLogoSettings extends AnimeLogoSettingsController {
  _FixtureLogoSettings(this.initial);

  final AnimeLogoSettings initial;

  @override
  Future<AnimeLogoSettings> build() async => initial;

  void replace(AnimeLogoSettings settings) => state = AsyncData(settings);
}

final class _Storage extends MemoryStorageService {
  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) {
    final value = settings[key];
    return value is T ? value : defaultValue;
  }

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async {
    settings[key] = value;
  }
}

final class _SignedOut extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

final class _History extends ContinueWatchingNotifier {
  @override
  List<HistoryItem> build() => const [];

  @override
  Future<void> refreshFromServer() async {}
}

final class _NativeSource extends AnimeWitcherNativeProvider {
  _NativeSource(Dio dio, _Storage storage)
    : super(dio, SettingsRepository(storage));

  @override
  Future<ProviderNewsPage> getHomeNewsPage({int offset = 0, int limit = 10}) =>
      Future.value(
        const ProviderNewsPage(items: [], nextOffset: 0, hasMore: false),
      );

  @override
  Future<MangaLatestChapterPage> getLatestMangaPage({
    int offset = 0,
    int limit = 30,
  }) => Future.value(
    const MangaLatestChapterPage(items: [], nextOffset: 0, hasMore: false),
  );
}

void _prepare(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  final visibility = VisibilityDetectorController.instance;
  final oldInterval = visibility.updateInterval;
  final oldQuality = highQualityArtwork.value;
  final oldLookup = artworkFallbackEnabled.value;
  visibility.updateInterval = Duration.zero;
  highQualityArtwork.value = false;
  artworkFallbackEnabled.value = false;
  addTearDown(() {
    tester.view.reset();
    visibility.notifyNow();
    visibility.updateInterval = oldInterval;
    highQualityArtwork.value = oldQuality;
    artworkFallbackEnabled.value = oldLookup;
    imageCache
      ..clear()
      ..clearLiveImages();
  });
}

Widget _app(Widget child, {bool reducedMotion = false}) => MaterialApp(
  builder: reducedMotion
      ? (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        )
      : null,
  locale: const Locale('ar'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
  home: RepaintBoundary(key: _frameKey, child: child),
);

Future<void> _seed(String url, int width, Future<ImageInfo> frame) async {
  final provider = ResizeImage.resizeIfNeeded(
    width,
    null,
    CachedNetworkImageProvider(url, cacheManager: posterCacheManager),
  );
  final key = await provider.obtainKey(ImageConfiguration.empty);
  imageCache.putIfAbsent(key, () => OneFrameImageStreamCompleter(frame));
}

ImageInfo _image(int width, int height, void Function(ui.Canvas) draw) {
  final recorder = ui.PictureRecorder();
  draw(ui.Canvas(recorder));
  final picture = recorder.endRecording();
  final frame = ImageInfo(image: picture.toImageSync(width, height));
  picture.dispose();
  return frame;
}

ImageInfo _backdropFrame() => _image(390, 630, (canvas) {
  const art = Rect.fromLTWH(0, 0, 390, 630);
  canvas.drawRect(
    art,
    Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xff402b75), Color(0xff5178b1), Color(0xffc28c98)],
      ).createShader(art),
  );
  canvas.drawCircle(
    const Offset(290, 209),
    72,
    Paint()..color = const Color(0xfff8cec9),
  );
  final ridge = Path()
    ..moveTo(0, 410)
    ..lineTo(126, 238)
    ..lineTo(254, 403)
    ..lineTo(335, 299)
    ..lineTo(390, 370)
    ..lineTo(390, 630)
    ..lineTo(0, 630)
    ..close();
  canvas.drawPath(ridge, Paint()..color = const Color(0xff171c42));
});

ImageInfo _logoFrame() => _image(300, 100, (canvas) {
  canvas.drawRect(
    const Rect.fromLTWH(110, 50, 80, 5),
    Paint()..color = _accent,
  );
  final text = TextPainter(
    text: const TextSpan(
      text: 'TWILIGHT GUARD',
      style: TextStyle(
        fontFamily: AppTheme.appFontFamily,
        fontSize: 28,
        fontWeight: FontWeight.w700,
        letterSpacing: 1.1,
        color: Colors.white,
      ),
    ),
    maxLines: 1,
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: 300);
  text.paint(canvas, Offset((300 - text.width) / 2, 60));
  text.dispose();
});

Future<ByteData> _frame(WidgetTester tester, {String? captureName}) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_frameKey),
  );
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final directory = captureName == null ? null : debugShotDirectory();
      if (directory != null) {
        final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        await File('${directory.path}/$captureName.png')
            .writeAsBytes(Uint8List.sublistView(png));
      }
      return (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    } finally {
      image.dispose();
    }
  }))!;
}

int _pixel(ByteData frame, Offset point) =>
    frame.getUint32((point.dy.round() * 390 + point.dx.round()) * 4);

final class _LogoDiskDelegate extends Fake implements BaseCacheManager {
  FileInfo? hit;
  int rawReads = 0;
  int refreshes = 0;

  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) async {
    rawReads++;
    return hit;
  }

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) async* {
    refreshes++;
    if (hit != null) yield hit!;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform originalPaths;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('aw-home-cinematic-');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    // Initialize the actual cache repository outside the widget FakeAsync
    // zone, even when the displayed frames are preseeded in memory.
    await posterCacheManager.getFileFromCache(_cover);
    if (debugShotDirectory() != null) {
      final loader = FontLoader(AppTheme.appFontFamily);
      for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
        loader.addFont(
          rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
        );
      }
      await loader.load();
    }
  });
  tearDownAll(() async {
    try {
      await posterCacheManager.dispose();
      await directory.delete(recursive: true);
    } finally {
      PathProviderPlatform.instance = originalPaths;
    }
  });

  test('decoded Hero winners persist for 30 days, misses for only five minutes', () async {
    var now = DateTime.utc(2027, 1, 1);
    String? persisted;
    HomeHeroLogoCache open() => HomeHeroLogoCache(
      read: () => persisted,
      write: (value) async {
        persisted = value;
      },
      now: () => now,
    );
    final item = MultimediaItem(
      title: _title,
      url: 'https://hero-cinematic.fixture.invalid/cache',
      posterUrl: '',
      imdbId: _imdbId,
      contentType: MultimediaContentType.anime,
    );
    final work = animeClearLogoWork(item);
    final hitKey = homeHeroLogoCacheKey(work, [AnimeLogoSource.cinemeta]);
    final missKey = homeHeroLogoCacheKey(work, [
      AnimeLogoSource.tmdb,
      AnimeLogoSource.cinemeta,
    ]);
    expect(hitKey, isNot(missKey));
    const logo = 'https://images.metahub.space/logo/medium/tt48276204/img';
    var cache = open();
    cache.remember(hitKey, logo);
    cache.remember(hitKey, null); // racing failure must not overwrite a hit.
    cache.remember(missKey, null);
    await Future<void>.delayed(Duration.zero);
    cache = open(); // process restart, no live provider state.
    expect(cache.lookup(hitKey)?.url, logo);
    expect(cache.lookup(missKey), isNotNull);
    expect(cache.lookup(missKey)?.url, isNull);
    now = now.add(const Duration(minutes: 6));
    expect(cache.lookup(missKey), isNull);
    expect(cache.lookup(hitKey)?.url, logo);
    now = now.add(const Duration(days: 29));
    expect(cache.lookup(hitKey)?.url, logo);
    cache.remember(hitKey, logo); // repaint cannot renew the 30-day TTL.
    now = now.add(const Duration(days: 1));
    expect(cache.lookup(hitKey), isNull);
    cache.remember(missKey, 'https://image.tmdb.org/t/p/w500/x.png?api_key=no');
    expect(cache.lookup(missKey), isNull);
    cache.remember(hitKey, logo);
    cache.forget(hitKey, logo);
    expect(cache.lookup(hitKey), isNull);
    cache.remember(hitKey, logo);
    cache.clear();
    await Future<void>.delayed(Duration.zero);
    expect(open().lookup(hitKey), isNull);
  });

  test('Hero logo disk hits bypass short CDN expiry, but old files refresh', () async {
    final now = DateTime.now();
    const logo = 'https://images.metahub.space/logo/medium/tt48276204/img';
    final file = const LocalFileSystem().file('${directory.path}/ttl-logo.png');
    await file.writeAsBytes([1, 2, 3]);
    await file.setLastModified(now.subtract(const Duration(days: 29)));
    final delegate = _LogoDiskDelegate()
      ..hit = FileInfo(
        file,
        FileSource.Cache,
        now.subtract(const Duration(hours: 1)),
        logo,
      );
    final cache = HomeHeroLogoDiskCache(delegate, now: () => now);
    expect(await cache.getFileStream(logo).toList(), [delegate.hit]);
    expect(delegate.rawReads, 1);
    expect(delegate.refreshes, 0);
    await file.setLastModified(now.subtract(const Duration(days: 31)));
    await cache.getFileStream(logo).toList();
    expect(delegate.refreshes, 1);
    delegate.hit = null;
    await cache.getFileStream(logo).toList();
    expect(delegate.refreshes, 2);
    // Ordinary posters and custom/authenticated keys keep original semantics.
    await cache.getFileStream(_cover).toList();
    await cache.getFileStream(logo, key: 'different').toList();
    expect(delegate.rawReads, 3);
    expect(delegate.refreshes, 4);
  });

  testWidgets('a decoded Home winner is reused after remount and a missing logo retries after its TTL', (tester) async {
    _prepare(tester);
    const logo = 'https://images.metahub.space/logo/medium/tt48276204/img';
    await _seed(logo, 300, Future.value(_logoFrame()));
    var now = DateTime.utc(2027, 1, 1);
    var requests = 0;
    var available = true;
    final cache = HomeHeroLogoCache(
      read: () => null,
      write: (_) async {},
      now: () => now,
    );
    MultimediaItem item(String id) => MultimediaItem(
      title: _title,
      url: 'https://hero-cinematic.fixture.invalid/$id',
      imdbId: id,
      posterUrl: '',
      contentType: MultimediaContentType.anime,
    );
    final loaded = item(_imdbId);
    final missing = item('tt48276205');
    ProviderContainer newContainer() => ProviderContainer(
      overrides: [
        animeLogoSettingsProvider.overrideWith(
          () => _FixtureLogoSettings(const AnimeLogoSettings()),
        ),
        homeHeroLogoCacheProvider.overrideWithValue(cache),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
        animeHeroArtworkProvider.overrideWith((_, _) {
          requests++;
          return (logoUrl: available ? logo : null, bannerUrl: null);
        }),
      ],
    );
    ProviderContainer? container;
    Future<void> mount(MultimediaItem value) async {
      final current = newContainer();
      container = current;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: current,
          child: _app(
            Scaffold(
              body: HomeHeroCinematicTitle(
                item: value,
                title: _title,
                height: 100,
                logoHeight: 100,
                maxLogoWidth: 300,
                alignment: Alignment.center,
                fallback: const Text(_title),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }
    Future<void> unmount() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      container?.dispose();
      container = null;
    }
    try {
      await mount(loaded);
      expect(requests, 1);
      expect(_logoFinder, findsOneWidget);
      await unmount();
      await mount(loaded);
      expect(requests, 1);
      expect(_logoFinder, findsOneWidget);
      await unmount();
      available = false;
      await mount(missing);
      expect(requests, 2);
      expect(_fallbackFinder, findsOneWidget);
      await unmount();
      await mount(missing);
      expect(requests, 2);
      expect(_fallbackFinder, findsOneWidget);
      await unmount();
      now = now.add(const Duration(minutes: 6));
      expect(cache.lookup(homeHeroLogoCacheKey(
        animeClearLogoWork(missing), [AnimeLogoSource.cinemeta],
      )), isNull);
      available = true;
      await mount(missing);
      expect(requests, 3);
      expect(_logoFinder, findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await unmount();
    }
  });

  testWidgets(
    'native Home gets IDs with the banner in one request and paints the logo without waiting for details',
    (tester) async {
      _prepare(tester);
      final storage = _Storage();
      final heldSeed = Completer<void>();
      final heldLogo = Completer<AnimeHeroArtwork>();
      final heldImage = Completer<ImageInfo>();
      await _seed(_cover, 390, Future.value(_backdropFrame()));
      await _seed(_logo, 300, heldImage.future);
      var homeRequests = 0;
      final batches = <List<String>>[];
      final requests = <AnimeHeroArtworkRequest>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (request, handler) async {
              final path = request.uri.path;
              Object response;
              if (path.endsWith('/Settings/home_sections2')) {
                response = {
                  'fields': FirestoreValueCodec.encodeFields({
                    'sections': [
                      {
                        'title': 'مميز هذا الموسم',
                        'type': 'carousel',
                        'index_name': 'series_fav_count_desc',
                        'order': 1,
                        'hits_per_page': 10,
                        'enabled': true,
                      },
                    ],
                  }),
                };
              } else if (path.endsWith('/Settings/constants')) {
                response = {
                  'fields': FirestoreValueCodec.encodeFields({
                    'search_settings': {
                      'app_id_v3': 'FIXTURE',
                      'api_key': 'fixture-search-key',
                      'is_search_active': true,
                    },
                  }),
                };
              } else if (path.endsWith('/series_fav_count_desc/query')) {
                homeRequests++;
                final data = request.data as Map<String, dynamic>;
                final params = Uri.splitQueryString(data['params'] as String);
                final fields = (jsonDecode(
                  params['attributesToRetrieve']!,
                ) as List<Object?>).cast<String>();
                expect(
                  fields,
                  containsAll([
                    'cover_uri',
                    'mal_id',
                    'malId',
                    'malID',
                    'aniList_id',
                    'imdb_id',
                    'details',
                  ]),
                );
                // Honor the actual Algolia mask: an ID omitted from the wire
                // request cannot appear in the response even in a fixture.
                final hit = {
                  'objectID': 'hero',
                  'name': _title,
                  'type': 'مسلسل',
                  'cover_uri': _cover,
                  'tags': [_genre],
                  'mal_id': 62978,
                  'details': {'anilistId': '202503'},
                };
                response = {
                  'hits': [
                    Map.fromEntries(
                      hit.entries.where((entry) => fields.contains(entry.key)),
                    ),
                  ],
                  'nbPages': 1,
                };
              } else if (path.endsWith('documents:batchGet')) {
                final data = request.data as Map<String, dynamic>;
                final mask = data['mask'] as Map<String, dynamic>;
                expect(mask['fieldPaths'], contains('imdb_id'));
                final documents = (data['documents'] as List<Object?>)
                    .cast<String>();
                batches.add(documents);
                await heldSeed.future;
                response = [
                  for (final document in documents)
                    {
                      'found': {
                        'name': document,
                        'fields': FirestoreValueCodec.encodeFields({
                          'name': _title,
                          'type': 'مسلسل',
                          'cover_uri': _cover,
                          'imdb_id': _imdbId,
                          'mal_id': 62978,
                        }),
                      },
                    },
                ];
              } else {
                fail('Unexpected Home request: ${request.method} $path');
              }
              handler.resolve(
                Response<Object>(
                  requestOptions: request,
                  statusCode: 200,
                  data: response,
                ),
              );
            },
          ),
        );
      addTearDown(dio.close);
      final source = _NativeSource(dio, storage);
      final container = ProviderContainer(
        overrides: [
          animeLogoSettingsProvider.overrideWith(
            () => _FixtureLogoSettings(const AnimeLogoSettings()),
          ),
          storageServiceProvider.overrideWithValue(storage),
          activeProviderProvider.overrideWithValue(source),
          extensionManagerProvider.overrideWithValue([source]),
          deviceProfileProvider.overrideWith(
            (_) async => const DeviceProfile(),
          ),
          continueWatchingProvider.overrideWith(_History.new),
          animeWitcherAccountControllerProvider.overrideWith(_SignedOut.new),
          homeMalRankingPageProvider.overrideWith(
            (_, _) async => const ProviderMediaPage(
              items: [],
              nextOffset: 0,
              hasMore: false,
            ),
          ),
          animeHeroArtworkProvider.overrideWith((_, request) {
            requests.add(request);
            return heldLogo.future;
          }),
        ],
      );
      addTearDown(container.dispose);
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: _app(const HomeScreen()),
          ),
        );
        for (var i = 0; i < 10 && batches.isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 60));
        }
        final carousel = find.byType(HomeHeroCarousel);
        final poster = find.descendant(
          of: carousel,
          matching: find.byType(FallbackPosterImage),
        );
        expect(
          tester.widget<HomeHeroCarousel>(carousel).movies.single.imdbId,
          isNull,
        );
        expect(
          tester
              .widget<HomeHeroCarousel>(carousel)
              .movies
              .single
              .artworkLookupMalId,
          62978,
        );
        expect(tester.widget<FallbackPosterImage>(poster).imageUrl, _cover);
        expect(tester.widget<FallbackPosterImage>(poster).malId, 62978);
        expect(find.text(_title), findsOneWidget);
        expect(find.text(_genre), findsOneWidget);
        expect(homeRequests, 1);
        expect(
          batches,
          hasLength(1),
        ); // Existing visible-card warmup, not the logo.
        expect(requests, isEmpty);

        final settings = container.read(generalSettingsProvider.notifier);
        await settings.setCinematicAnimeDetails(true);
        await tester.pump();
        await tester.pump();
        expect(find.text(_title), findsNothing); // Metadata is still pending.
        expect(find.text(_genre), findsNothing);
        expect(poster, findsNothing);
        final nativeBanner = find.descendant(
          of: carousel,
          matching: find.byKey(const ValueKey('hero-native-artwork:$_cover')),
        );
        expect(nativeBanner, findsOneWidget);
        final nativeBannerElement = tester.element(nativeBanner);
        expect(_fallbackFinder, findsNothing);
        expect(_logoFinder, findsNothing);
        expect(_revealFinder, findsNothing);
        expect(requests.single.imdbId, isNull);
        expect(requests.single.malId, 62978);
        expect(requests.single.aniListId, 202503);
        expect(requests.single.includeBanner, isFalse);
        expect(batches, hasLength(1));
        expect(
          heldSeed.isCompleted,
          isFalse,
        ); // Actual logo can start even with a held normal details warmup.
        final captionBottom = tester
            .getRect(find.byType(HomeHeroCinematicTitle))
            .bottom;
        expect(
          captionBottom,
          closeTo(tester.getRect(carousel).bottom - 30, .5),
        );

        expect(batches.single.single, endsWith('/anime_list/hero'));
        expect(_logoFinder, findsNothing);

        heldLogo.complete(const (logoUrl: _logo, bannerUrl: null));
        await tester.pump();
        await tester.pump();
        expect(_fallbackFinder, findsNothing);
        expect(find.text(_title), findsNothing);
        expect(_revealFinder, findsNothing);
        expect(_logoFinder, findsNothing); // A URL is not yet a painted image.
        final pending = await _frame(
          tester,
          captureName: 'home-hero-cinematic-title-loading-ar',
        );

        heldImage.complete(_logoFrame());
        await tester.pump();
        await tester.pump();
        expect(_logoFinder, findsOneWidget);
        expect(find.text(_title), findsNothing);
        expect(tester.widget<Opacity>(_revealFinder).opacity, lessThan(1.0));
        await tester.pump(const Duration(milliseconds: 80));
        final opacity = tester.widget<Opacity>(_revealFinder).opacity;
        expect(opacity, greaterThan(0.0));
        expect(opacity, lessThan(1.0));
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.widget<Opacity>(_revealFinder).opacity, 1.0);
        expect(find.bySemanticsLabel(_title), findsOneWidget);
        final raw = find.descendant(
          of: _logoFinder,
          matching: find.byType(RawImage),
        );
        final image = tester.widget<RawImage>(raw).image!;
        final sourceSize = Size(
          image.width.toDouble(),
          image.height.toDouble(),
        );
        final slot = tester.getRect(raw);
        final fitted = Alignment.bottomCenter.inscribe(
          applyBoxFit(BoxFit.contain, sourceSize, slot.size).destination,
          slot,
        );
        final point =
            fitted.topLeft + Offset(fitted.width * .5, fitted.height * .52);
        final ready = await _frame(
          tester,
          captureName: 'home-hero-cinematic-cinemeta-ar',
        );
        expect(
          _pixel(ready, point),
          0x9eeffcff,
        ); // Real logo accent in the frame.
        expect(_pixel(pending, point), isNot(_pixel(ready, point)));
        expect(tester.element(nativeBanner), same(nativeBannerElement));

        await settings.setCinematicAnimeDetails(false);
        await tester.pump();
        expect(_logoFinder, findsNothing);
        expect(find.text(_title), findsOneWidget);
        expect(find.text(_genre), findsOneWidget);
        expect(tester.widget<FallbackPosterImage>(poster).malId, 62978);
        expect(homeRequests, 1);
        expect(requests, hasLength(1));
        expect(batches, hasLength(1));
        heldSeed.complete();
        await tester.pump();
        await tester.pump();
        expect(requests, hasLength(1));
        expect(batches, hasLength(1));
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
        // Release deliberately held work even if an assertion fails, then
        // unmount before the fixture container and mock transports close.
        if (!heldSeed.isCompleted) heldSeed.complete();
        if (!heldLogo.isCompleted) {
          heldLogo.complete(const (logoUrl: null, bannerUrl: null));
        }
        if (!heldImage.isCompleted) heldImage.complete(_logoFrame());
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }
    },
  );

  for (final malBlocked in [false, true]) {
    testWidgets(
      'cinematic Home discards cached outside art and falls back to native artwork only (MAL blocked=$malBlocked)',
      (tester) async {
        _prepare(tester);
        artworkFallbackEnabled.value = true;
        final wasMalBlocked = malArtworkUnreachable.value;
        malArtworkUnreachable.value = malBlocked;
        addTearDown(() => malArtworkUnreachable.value = wasMalBlocked);
        final nativeBanner = malBlocked
            ? 'https://cdn.myanimelist.net/images/anime/fixture.png'
            : _cover;
        final brokenCover = Completer<ImageInfo>();
        if (!malBlocked) await _seed(nativeBanner, 390, brokenCover.future);
        await _seed(_outsidePoster, 390, Future.value(_backdropFrame()));
        await _seed(_nativePoster, 390, Future.value(_backdropFrame()));
        final mode = ValueNotifier<bool>(false);
        final cached = _CachedOutsideArtwork();
        final item = MultimediaItem(
          title: _title,
          url: 'https://animewitcher.com/watch/native-art-fixture',
          provider: 'com.fares669.animewitcher.native',
          posterUrl: _outsidePoster,
          fullPosterUrl: _nativePoster,
          bannerUrl: nativeBanner,
          contentType: MultimediaContentType.anime,
          syncData: const {'malId': '62978'},
        );
        Finder artwork(String url) => find.byWidgetPredicate((widget) {
          if (widget is! OctoImage) return false;
          final provider = widget.image;
          final source = provider is ResizeImage
              ? provider.imageProvider
              : provider;
          return source is CachedNetworkImageProvider && source.url == url;
        });
        try {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                animeLogoSettingsProvider.overrideWith(
                  () => _FixtureLogoSettings(const AnimeLogoSettings()),
                ),
                deviceProfileProvider.overrideWith(
                  (_) async => const DeviceProfile(),
                ),
                artworkFallbackServiceProvider.overrideWith((_) => cached),
                animeHeroArtworkProvider.overrideWith(
                  (_, _) => const (logoUrl: null, bannerUrl: null),
                ),
              ],
              child: _app(
                Scaffold(
                  body: ValueListenableBuilder<bool>(
                    valueListenable: mode,
                    builder: (_, enabled, _) => HomeHeroCarousel(
                      movies: [item],
                      cinematicAnimeDetails: enabled,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          // Non-cinematic Home keeps its previous warmed fallback path.
          expect(artwork(_outsidePoster), findsOneWidget);
          expect(cached.cachedReads, greaterThan(0));
          final before = cached.cachedReads;
          mode.value = true;
          await tester.pump();
          await tester.pump();
          expect(artwork(_outsidePoster), findsNothing);
          expect(find.byType(FallbackPosterImage), findsNothing);
          if (malBlocked) {
            expect(artwork(nativeBanner), findsNothing);
          } else {
            expect(artwork(nativeBanner), findsOneWidget);
            brokenCover.completeError(
              StateError('Native banner cannot decode'),
            );
          }
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 150));
          expect(artwork(_outsidePoster), findsNothing);
          expect(artwork(_nativePoster), findsOneWidget);
          final fallback = find.descendant(
            of: artwork(_nativePoster),
            matching: find.byWidgetPredicate(
              (widget) => widget is RawImage && widget.image != null,
            ),
          );
          expect(fallback, findsOneWidget);
          expect(cached.cachedReads, before);
          expect(cached.networkReads, 0);
          expect(tester.takeException(), isNull);
        } finally {
          if (!brokenCover.isCompleted) {
            brokenCover.complete(_backdropFrame());
          }
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          mode.dispose();
        }
      },
    );
  }

  testWidgets(
    'invalid image leaves the title and never uses the old AniZip logo',
    (tester) async {
      _prepare(tester);
      final image = Completer<ImageInfo>();
      await _seed(_logo, 300, image.future);
      final item = MultimediaItem(
        title: _title,
        url: 'https://hero-cinematic.fixture.invalid/title/known',
        posterUrl: '',
        imdbId: _imdbId,
        logoUrl: _oldLogo,
        contentType: MultimediaContentType.anime,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            animeLogoSettingsProvider.overrideWith(
              () => _FixtureLogoSettings(const AnimeLogoSettings()),
            ),
            deviceProfileProvider.overrideWith(
              (_) async => const DeviceProfile(),
            ),
            animeHeroArtworkProvider.overrideWith((_, request) {
              expect(request.imdbId, _imdbId);
              return const (logoUrl: _logo, bannerUrl: null);
            }),
          ],
          child: _app(
            Scaffold(
              body: HomeHeroCarousel(
                movies: [item],
                cinematicAnimeDetails: true,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(_fallbackFinder, findsNothing);
      expect(find.text(_title), findsNothing);
      image.completeError(StateError('Corrupt Cinemeta logo fixture'));
      await tester.pump();
      await tester.pump();
      expect(_logoFinder, findsNothing);
      expect(find.text(_title), findsOneWidget);
      expect(tester.widget<Opacity>(_revealFinder).opacity, lessThan(1.0));
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.widget<Opacity>(_revealFinder).opacity, 1.0);
      expect(find.text(_title), findsOneWidget);
      expect(
        find.byWidgetPredicate((widget) {
          if (widget is! Image) return false;
          final provider = widget.image;
          final source = provider is ResizeImage
              ? provider.imageProvider
              : provider;
          return source is CachedNetworkImageProvider && source.url == _oldLogo;
        }),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final reducedMotion in [false, true]) {
    testWidgets(
      'missing logo reveals title only after a definitive result (reduced=$reducedMotion)',
      (tester) async {
        _prepare(tester);
        final held = Completer<AnimeHeroArtwork>();
        final item = MultimediaItem(
          title: _title,
          url: 'https://hero-cinematic.fixture.invalid/title/not-found',
          posterUrl: '',
          imdbId: _imdbId,
          contentType: MultimediaContentType.anime,
        );
        try {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                animeLogoSettingsProvider.overrideWith(
                  () => _FixtureLogoSettings(const AnimeLogoSettings()),
                ),
                deviceProfileProvider.overrideWith(
                  (_) async => const DeviceProfile(),
                ),
                animeHeroArtworkProvider.overrideWith((_, _) => held.future),
              ],
              child: _app(
                Scaffold(
                  body: HomeHeroCarousel(
                    movies: [item],
                    cinematicAnimeDetails: true,
                  ),
                ),
                reducedMotion: reducedMotion,
              ),
            ),
          );
          await tester.pump();
          expect(find.text(_title), findsNothing);
          expect(_fallbackFinder, findsNothing);
          expect(_revealFinder, findsNothing);

          held.complete(const (logoUrl: null, bannerUrl: null));
          await tester.pump();
          await tester.pump();
          expect(_logoFinder, findsNothing);
          expect(find.text(_title), findsOneWidget);
          if (reducedMotion) {
            expect(_revealFinder, findsNothing);
          } else {
            expect(
              tester.widget<Opacity>(_revealFinder).opacity,
              lessThan(1.0),
            );
            await tester.pump(const Duration(milliseconds: 400));
            expect(tester.widget<Opacity>(_revealFinder).opacity, 1.0);
          }
          expect(find.text(_title), findsOneWidget);
          expect(tester.takeException(), isNull);
        } finally {
          if (!held.isCompleted) {
            held.complete(const (logoUrl: null, bannerUrl: null));
          }
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        }
      },
    );
  }

  for (final waitForImage in [false, true]) {
    testWidgets(
      'caption timeout is terminal for the current request (image=$waitForImage)',
      (tester) async {
        _prepare(tester);
        final heldLookup = Completer<AnimeHeroArtwork>();
        final heldImage = Completer<ImageInfo>();
        await _seed(_logo, 300, heldImage.future);
        final item = MultimediaItem(
          title: _title,
          url: 'https://hero-cinematic.fixture.invalid/title/timeout',
          imdbId: _imdbId,
          posterUrl: '',
          contentType: MultimediaContentType.anime,
        );
        try {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                animeLogoSettingsProvider.overrideWith(
                  () => _FixtureLogoSettings(const AnimeLogoSettings()),
                ),
                deviceProfileProvider.overrideWith(
                  (_) async => const DeviceProfile(),
                ),
                animeHeroArtworkProvider.overrideWith(
                  (_, _) => waitForImage
                      ? const (logoUrl: _logo, bannerUrl: null)
                      : heldLookup.future,
                ),
              ],
              child: _app(
                Scaffold(
                  body: HomeHeroCarousel(
                    movies: [item],
                    cinematicAnimeDetails: true,
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.pump();
          await tester.pump(const Duration(seconds: 14));
          expect(find.text(_title), findsNothing);
          expect(_logoFinder, findsNothing);
          await tester.pump(const Duration(seconds: 2));
          await tester.pump(const Duration(milliseconds: 400));
          expect(find.text(_title), findsOneWidget);
          expect(_logoFinder, findsNothing);
          heldLookup.complete(const (logoUrl: _logo, bannerUrl: null));
          heldImage.complete(_logoFrame());
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          // An answer arriving after this request's terminal timeout cannot
          // flash a second title presentation over the one already shown.
          expect(find.text(_title), findsOneWidget);
          expect(_logoFinder, findsNothing);
          expect(tester.takeException(), isNull);
        } finally {
          if (!heldLookup.isCompleted) {
            heldLookup.complete(const (logoUrl: null, bannerUrl: null));
          }
          if (!heldImage.isCompleted) heldImage.complete(_logoFrame());
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        }
      },
    );
  }

  testWidgets('a late catalogue refresh does not replace a settled title', (
    tester,
  ) async {
    _prepare(tester);
    await _seed(_logo, 300, Future.value(_logoFrame()));
    final item = MultimediaItem(
      title: _title,
      url: 'https://hero-cinematic.fixture.invalid/title/late-refresh',
      posterUrl: '',
      imdbId: _imdbId,
      contentType: MultimediaContentType.anime,
    );
    var updated = false;
    final container = ProviderContainer(
      overrides: [
        animeLogoSettingsProvider.overrideWith(
          () => _FixtureLogoSettings(const AnimeLogoSettings()),
        ),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
        animeHeroArtworkProvider.overrideWith(
          (_, _) => (logoUrl: updated ? _logo : null, bannerUrl: null),
        ),
      ],
    );
    try {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _app(
            Scaffold(
              body: HomeHeroCarousel(
                movies: [item],
                cinematicAnimeDetails: true,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 270));
      expect(find.text(_title), findsOneWidget);
      expect(tester.widget<Opacity>(_revealFinder).opacity, 1);

      updated = true;
      final provider = animeHeroArtworkProvider(animeHeroArtworkRequest(item));
      final subscription = container.listen(provider, (_, _) {});
      try {
        container.invalidate(provider);
        expect((await container.read(provider.future)).logoUrl, _logo);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 270));
        expect(find.text(_title), findsOneWidget);
        expect(_logoFinder, findsNothing);
        expect(tester.widget<Opacity>(_revealFinder).opacity, 1);
      } finally {
        subscription.close();
      }
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
    }
  });

  testWidgets(
    'the actual Hero retries after decode failure and honors reordered sources',
    (tester) async {
      _prepare(tester);
      const tmdb = 'https://image.tmdb.org/t/p/w500/cinematic-fixture.png';
      const tvdb =
          'https://artworks.thetvdb.com/banners/v4/series/331753/clearlogo/fixture.png';
      const mal = 34572;
      const ani = 97940;
      const config = AnimeLogoSettings(
        tmdbCredential: 'fixture.read.token',
        tvdbApiKey: 'fixture-key',
      );
      final tmdbImage = Completer<ImageInfo>();
      final tvdbImage = Completer<ImageInfo>();
      await _seed(_cover, 390, Future.value(_backdropFrame()));
      await _seed(tmdb, 300, tmdbImage.future);
      await _seed(tvdb, 300, tvdbImage.future);
      await _seed(_logo, 300, Future.value(_logoFrame()));

      final mapDio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (request, handler) {
              expect(request.uri.host, 'animap.id');
              handler.resolve(
                Response<ResponseBody>(
                  requestOptions: request,
                  statusCode: 200,
                  data: ResponseBody.fromString(
                    jsonEncode([
                      {
                        'mal_id': mal,
                        'anilist_id': [ani],
                        'tmdb_id': [
                          {'type': 'tv', 'id': 73223},
                        ],
                        'tvdb_id': [331753],
                      },
                    ]),
                    200,
                  ),
                ),
              );
            },
          ),
        );
      final maps = AniMapService(
        dio: mapDio,
        directory: () async =>
            Directory('${directory.path}/external-logo-fixture').create(),
        minimumRows: 1,
      );
      await tester.runAsync(() async {
        await maps.refreshOnLaunch();
        expect((await maps.lookup(malId: mal, aniListId: ani))?.malId, mal);
      });
      final apiRequests = <String>[];
      final logoDio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (request, handler) {
              apiRequests.add(request.uri.path);
              final Object data = switch (request.uri.path) {
                '/3/tv/73223/images' => {
                  'id': 73223,
                  'logos': [
                    {'file_path': '/cinematic-fixture.png', 'iso_639_1': 'ar'},
                  ],
                },
                '/v4/login' => {
                  'status': 'success',
                  'data': {'token': 'fixture.tvdb.token'},
                },
                '/v4/artwork/types' => {
                  'status': 'success',
                  'data': [
                    {
                      'id': 5,
                      'name': 'ClearLogo',
                      'slug': 'clearlogo',
                      'recordType': 'series',
                    },
                  ],
                },
                '/v4/series/331753/artworks' => {
                  'status': 'success',
                  'data': {
                    'id': 331753,
                    'artworks': [
                      {'type': 5, 'image': tvdb, 'language': 'ara'},
                    ],
                  },
                },
                _ => throw StateError('Unexpected fixture metadata request'),
              };
              handler.resolve(
                Response<Object>(
                  requestOptions: request,
                  statusCode: 200,
                  data: data,
                ),
              );
            },
          ),
        );
      final external = ExternalClearLogoService(dio: logoDio);
      final settings = _FixtureLogoSettings(config);
      var cinemetaReads = 0;
      final cachedOutside = _CachedOutsideArtwork();
      final container = ProviderContainer(
        overrides: [
          animeLogoSettingsProvider.overrideWith(() => settings),
          aniMapServiceProvider.overrideWithValue(maps),
          externalClearLogoServiceProvider.overrideWithValue(external),
          animeHeroArtworkProvider.overrideWith((_, _) {
            cinemetaReads++;
            return (logoUrl: _logo, bannerUrl: null);
          }),
          artworkFallbackServiceProvider.overrideWithValue(cachedOutside),
          deviceProfileProvider.overrideWith(
            (_) async => const DeviceProfile(),
          ),
        ],
      );
      try {
        await container.read(animeLogoSettingsProvider.future);
        final item = MultimediaItem(
          title: _title,
          url: 'https://hero-cinematic.fixture.invalid/title/external',
          posterUrl: '',
          bannerUrl: _cover,
          provider: animeWitcherNativeProviderId,
          contentType: MultimediaContentType.anime,
          nativeCatalogueIds: (
            malId: mal,
            aniListId: ani,
            hasAmbiguousIds: false,
          ),
          syncData: {
            nativeAnimePosterSyncKey: '',
            nativeAnimeBannerSyncKey: _cover,
          },
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: _app(
              Scaffold(
                body: HomeHeroCarousel(
                  movies: [item],
                  cinematicAnimeDetails: true,
                ),
              ),
            ),
          ),
        );
        // Dio's interceptor pipeline queues Future/Timer events. A pump with
        // no Duration drains microtasks only in this FakeAsync widget test.
        // Advance a tiny, bounded amount of fake time to dispatch requests;
        // never pumpAndSettle through the actual held logo or its deadline.
        Future<void> drainWire() async {
          for (var i = 0; i < 20; i++) {
            await tester.pump(const Duration(milliseconds: 10));
          }
        }

        await drainWire();
        expect(find.byType(HomeHeroCinematicTitle), findsOneWidget);
        expect(find.byType(CinematicLogoSequence), findsOneWidget);
        expect(container.read(animeClearLogoPlanProvider).sources, [
          AnimeLogoSource.tmdb,
          AnimeLogoSource.tvdb,
          AnimeLogoSource.cinemeta,
        ]);
        final work = animeClearLogoWork(item).artwork;
        expect(work.malId, mal);
        expect(work.aniListId, ani);
        expect(cinemetaReads, 0);
        expect(_fallbackFinder, findsNothing);

        // The real AniMap restore was started in tester.runAsync above.
        // Its completed Future still schedules listener propagation in that
        // real zone, even when a mounted FakeAsync widget awaits lookup.
        // Queue a second lookup on the same restore Future as a real-zone
        // barrier: the earlier visible caption's listener is dispatched
        // before this one completes. This does not start the logo session
        // or request artwork on behalf of the widget.
        await tester.runAsync(() async {
          final row = await maps.lookup(
            malId: work.malId,
            aniListId: work.aniListId,
          );
          expect(row?.malId, mal);
          expect(row?.tmdb.single.id, 73223);
          expect(row?.tvdbIds, [331753]);
        });
        await drainWire();

        expect(apiRequests, ['/3/tv/73223/images']);
        expect(cinemetaReads, 0);
        expect(_fallbackFinder, findsNothing);
        expect(_logoFinder, findsNothing);
        final nativeImage = find.byWidgetPredicate((widget) {
          if (widget is! OctoImage) return false;
          final provider = widget.image;
          final source = provider is ResizeImage
              ? provider.imageProvider
              : provider;
          return source is CachedNetworkImageProvider && source.url == _cover;
        });
        expect(nativeImage, findsOneWidget);
        final nativeElement = tester.element(nativeImage);

        tmdbImage.completeError(StateError('Corrupt TMDB artwork fixture'));
        await drainWire();
        expect(apiRequests, [
          '/3/tv/73223/images',
          '/v4/login',
          '/v4/artwork/types',
          '/v4/series/331753/artworks',
        ]);
        expect(cinemetaReads, 0);
        expect(_fallbackFinder, findsNothing);
        expect(_logoFinder, findsNothing);

        Finder decodedLogoFrom(String url) => find.ancestor(
          of: _logoFinder,
          matching: find.byWidgetPredicate((widget) {
            if (widget is! Image) return false;
            final provider = widget.image;
            final source = provider is ResizeImage
                ? provider.imageProvider
                : provider;
            return source is CachedNetworkImageProvider && source.url == url;
          }),
        );

        tvdbImage.complete(_logoFrame());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(_logoFinder, findsOneWidget);
        expect(decodedLogoFrom(tvdb), findsOneWidget);
        expect(cinemetaReads, 0);
        // The actual TVDB logo remains decoded after the fade, without
        // a floating source badge, tooltip, or accessible overlay link.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 240));
        expect(find.text('TheTVDB'), findsNothing);
        expect(find.byTooltip('الشعار من TheTVDB'), findsNothing);
        expect(
          find.descendant(
            of: find.byType(HomeHeroCinematicTitle),
            matching: find.byWidgetPredicate(
              (widget) => widget is Semantics && widget.properties.link == true,
            ),
          ),
          findsNothing,
        );
        expect(decodedLogoFrom(tvdb), findsOneWidget);
        expect(tester.element(nativeImage), same(nativeElement));
        await _frame(tester, captureName: 'home-cinematic-tvdb-no-badge-ar');

        settings.replace(
          const AnimeLogoSettings(
            order: [
              AnimeLogoSource.cinemeta,
              AnimeLogoSource.tvdb,
              AnimeLogoSource.tmdb,
            ],
            tmdbCredential: 'fixture.read.token',
            tvdbApiKey: 'fixture-key',
          ),
        );
        await drainWire();
        await tester.pump(const Duration(milliseconds: 400));
        expect(cinemetaReads, 1);
        expect(apiRequests, hasLength(4));
        expect(find.text('TheTVDB'), findsNothing);
        expect(_logoFinder, findsOneWidget);
        expect(decodedLogoFrom(_logo), findsOneWidget);
        expect(decodedLogoFrom(tvdb), findsNothing);
        expect(_fallbackFinder, findsNothing);
        expect(tester.element(nativeImage), same(nativeElement));
        expect(cachedOutside.cachedReads, 0);
        expect(cachedOutside.networkReads, 0);
        expect(tester.takeException(), isNull);

        // Visit the actual cinematic Details hero with TVDB first. The same
        // working source and decoded logo must survive, without the floating
        // credit text, tooltip, or accessible link, just like Home.
        await _seed(_nativePoster, 390, Future.value(_backdropFrame()));
        final detailsLogoKey = await ResizeImage(
          const CachedNetworkImageProvider(tvdb),
          width: 359,
          height: 98,
          policy: ResizeImagePolicy.fit,
        ).obtainKey(ImageConfiguration.empty);
        imageCache.putIfAbsent(
          detailsLogoKey,
          () => OneFrameImageStreamCompleter(Future.value(_logoFrame())),
        );
        settings.replace(
          const AnimeLogoSettings(
            order: [
              AnimeLogoSource.tvdb,
              AnimeLogoSource.tmdb,
              AnimeLogoSource.cinemeta,
            ],
            tmdbCredential: 'fixture.read.token',
            tvdbApiKey: 'fixture-key',
          ),
        );
        final detailsItem = item.copyWith(
          posterUrl: _nativePoster,
          syncData: {
            nativeAnimePosterSyncKey: _nativePoster,
            nativeAnimeBannerSyncKey: _cover,
          },
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: _app(
              Scaffold(
                body: CinematicAnimeDetailsHero(
                  item: detailsItem,
                  compact: true,
                  onRefresh: () async {},
                  synopsis: const Text('قصة الأنمي'),
                  actions: const SizedBox(height: 44),
                  slivers: const [],
                ),
              ),
            ),
          ),
        );
        await drainWire();
        await tester.runAsync(() async {
          expect((await maps.lookup(malId: mal, aniListId: ani))?.malId, mal);
        });
        await drainWire();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump();
        final detailsSlot = find.byKey(
          const ValueKey('cinematic-anime-title-slot'),
        );
        final detailsLogo = find.byKey(
          const ValueKey('cinematic-anime-logo'),
        );
        expect(detailsLogo, findsOneWidget);
        expect(
          find.ancestor(
            of: detailsLogo,
            matching: find.byWidgetPredicate((widget) {
              if (widget is! Image) return false;
              final provider = widget.image;
              final source = provider is ResizeImage
                  ? provider.imageProvider
                  : provider;
              return source is CachedNetworkImageProvider &&
                  source.url == tvdb;
            }),
          ),
          findsOneWidget,
        );
        expect(find.text('TheTVDB'), findsNothing);
        expect(find.byTooltip('الشعار من TheTVDB'), findsNothing);
        expect(
          find.descendant(
            of: detailsSlot,
            matching: find.byWidgetPredicate(
              (widget) => widget is Semantics && widget.properties.link == true,
            ),
          ),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('cinematic-anime-title')),
          findsNothing,
        );
        expect(apiRequests, hasLength(4));
        expect(cinemetaReads, 1);
        expect(tester.takeException(), isNull);
        await _frame(tester, captureName: 'details-cinematic-tvdb-no-badge-ar');
      } finally {
        if (!tmdbImage.isCompleted) tmdbImage.complete(_logoFrame());
        if (!tvdbImage.isCompleted) tvdbImage.complete(_logoFrame());
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        container.dispose();
        external.dispose();
        mapDio.close(force: true);
      }
    },
  );

  testWidgets('only mounted anime captions request artwork across slides', (
    tester,
  ) async {
    _prepare(tester);
    final ids = <int?>[];
    final controller = Completer<HeroCarouselController>();
    MultimediaItem item(
      int id, {
      MultimediaContentType type = MultimediaContentType.anime,
    }) => MultimediaItem(
      title: 'Title $id',
      url: 'https://hero-cinematic.fixture.invalid/$id',
      posterUrl: '',
      contentType: type,
      tags: const [_genre],
      syncData: {'malId': '$id'},
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          animeLogoSettingsProvider.overrideWith(
            () => _FixtureLogoSettings(const AnimeLogoSettings()),
          ),
          deviceProfileProvider.overrideWith(
            (_) async => const DeviceProfile(),
          ),
          animeHeroArtworkProvider.overrideWith((_, request) {
            ids.add(request.malId);
            return const (logoUrl: null, bannerUrl: null);
          }),
        ],
        child: _app(
          Scaffold(
            body: HomeHeroCarousel(
              movies: [
                item(1),
                item(2, type: MultimediaContentType.manga),
                item(3),
                item(4),
              ],
              cinematicAnimeDetails: true,
              onControllerReady: controller.complete,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(ids, [1]);
    expect(find.text('Title 1'), findsOneWidget);
    expect(
      tester.getRect(_fallbackFinder).bottom,
      lessThan(tester.getRect(find.byKey(const ValueKey('hcd_0'))).top),
    );
    final controls = await controller.future;
    controls.nextPage();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 440));
    await tester.pump();
    expect(ids, [1]);
    expect(find.text('Title 2'), findsOneWidget);
    expect(find.text(_genre), findsOneWidget);
    controls.nextPage();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 440));
    await tester.pump();
    expect(ids, [1, 3]);
    expect(find.text('Title 3'), findsOneWidget);
    expect(_fallbackFinder, findsOneWidget);
    expect(_logoFinder, findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
