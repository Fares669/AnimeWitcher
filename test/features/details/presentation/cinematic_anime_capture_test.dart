// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/details_screen.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_character_rails.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_extra_tabs.dart';
import 'package:animewitcher/features/home/presentation/home_provider.dart';
import 'package:animewitcher/features/home/presentation/home_screen.dart';
import 'package:animewitcher/features/home/presentation/home_state.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_hero_carousel.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/features/onboarding/first_run_setup_screen.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../support/arabic_surface_capture.dart' show loadArabicSurfaceFonts;
import '../../../support/memory_storage_service.dart';

const _phone = Size(390, 844);
const _landscape = Size(844, 390);
const _canvas = ValueKey('cinematic-preview-surface');
const _homeLogo = ValueKey('home-hero-clear-logo');
const _hero = ValueKey('cinematic-anime-details-hero');
const _banner = ValueKey('cinematic-anime-banner');
const _logo = ValueKey('cinematic-anime-logo');
const _gradient = ValueKey('cinematic-anime-parallax-gradient');
const _metadata = ValueKey('cinematic-anime-metadata');
const _synopsisKey = ValueKey('cinematic-anime-synopsis');
const _actions = ValueKey('cinematic-anime-actions');
const _rating = ValueKey('cinematic-anime-rating');
const _metaYear = ValueKey('cinematic-anime-meta-year');
const _metaType = ValueKey('cinematic-anime-meta-type');
const _metaStatus = ValueKey('cinematic-anime-meta-status');
const _more = ValueKey('cinematic-anime-more');
const _overview = ValueKey('cinematic-anime-overview');
const _close = ValueKey('cinematic-anime-overview-close');
const _detailsScroll = PageStorageKey<String>('cinematic-anime-details-scroll');
const _overviewScroll = ValueKey('cinematic-anime-overview-scroll');
const _setting = ValueKey('settings-cinematic-anime-details');
const _site = 'https://cinematic.fixture.invalid';
const _sourceId = 'preview.catalogue';
const _title = 'بلاك كلوفر';
const _synopsis =
    'في مملكة يشكّل فيها السحر كل شيء، ينشأ آستا ويونو معاً ويحلمان بأن يصبح '
    'أحدهما إمبراطور السحر. يمتلك يونو موهبة استثنائية، فيما يبدأ آستا رحلته '
    'من دون أي قدرة سحرية. حين يحين موعد اختيار كتب التعاويذ، يحصل آستا '
    'على كتاب غامض يحمل ورقة نفل سوداء، ويكتشف قوة تغيّر مستقبل منافستهما. '
    'ينضم إلى فرقة الثيران السوداء ويواجه مع رفاقه خصوماً من داخل المملكة وخارجها.';

const _artKeys = [
  'banner',
  'poster',
  'anilist-portrait',
  'anilist-banner',
  'logo',
  'episode-1',
  'episode-2',
  'episode-3',
  'episode-4',
  'episode-5',
  'episode-6',
  'episode-7',
  'episode-8',
  'asta',
  'yuno',
  'noelle',
  'film',
  'sequel',
  'spinoff',
];

String _art(String name) => '$_site/art/$name.png';

final _works = [
  MultimediaItem(
    title: 'بلاك كلوفر: سيف إمبراطور السحر',
    url: '$_site/anime/sword-of-the-wizard-king',
    posterUrl: _art('film'),
    contentType: MultimediaContentType.movie,
    provider: _sourceId,
    relationType: 'SIDE_STORY',
    year: 2023,
  ),
  MultimediaItem(
    title: 'بلاك كلوفر: الموسم الثاني',
    url: '$_site/anime/black-clover-2',
    posterUrl: _art('sequel'),
    contentType: MultimediaContentType.anime,
    provider: _sourceId,
    relationType: 'SEQUEL',
  ),
  MultimediaItem(
    title: 'بلاك كلوفر: الحكايات القصيرة',
    url: '$_site/anime/squishy-black-clover',
    posterUrl: _art('spinoff'),
    contentType: MultimediaContentType.anime,
    provider: _sourceId,
    relationType: 'SPIN_OFF',
    year: 2019,
  ),
];

final _series = MultimediaItem(
  url: '$_site/anime/black-clover',
  title: _title,
  description: _synopsis,
  posterUrl: _art('poster'),
  bannerUrl: _art('banner'),
  logoUrl: _art('logo'),
  contentType: MultimediaContentType.anime,
  provider: _sourceId,
  catalogType: 'مسلسل',
  source: 'مانجا',
  year: 2017,
  duration: 24,
  score: 8.15,
  status: ShowStatus.completed,
  contentRating: '+13',
  tags: const ['أكشن', 'مغامرات', 'خيال'],
  syncData: const {
    'englishTitle': 'Black Clover',
    // Fixed representative MAL snapshot from public catalogue mirrors
    // checked 2026-12-27; this is not a live rating source.
    'mal_id': '34572',
    'anilistId': '97940',
    'awMalScore': '8.15',
    'awStudio': 'Pierrot',
    'awCountry': 'اليابان',
    'awStartDate': '2017-10-03',
    'awEndDate': '2021-03-30',
  },
  episodes: [
    for (final (index, name) in [
      'آستا ويونو',
      'وعد الصديقين',
      'إلى العاصمة',
      'اختبار قبول فرسان السحر',
      'الطريق إلى إمبراطور السحر',
      'الثيران السوداء',
      'المجند الجديد الآخر',
      'المهمة الأولى',
    ].indexed)
      Episode(
        name: name,
        url: '$_site/watch/black-clover/${index + 1}',
        episode: index + 1,
        season: 1,
        dubStatus: DubStatus.subbed,
        runtime: 24,
        posterUrl: _art('episode-${index + 1}'),
      ),
  ],
  cast: [
    Actor(name: 'آستا', id: '123285', image: _art('asta'), role: 'main'),
    Actor(name: 'يونو', id: '123284', image: _art('yuno'), role: 'main'),
    Actor(name: 'نويل سيلفا', id: '123283', image: _art('noelle'), role: 'main'),
  ],
  // A fixture play target only. The capture never launches YouTube.
  trailers: [Trailer(url: '$_site/trailer/black-clover')],
  related: _works,
);

Map<String, List<MultimediaItem>> _fixtureShelves() => {
  'Trending': [_series],
  'الأعمال المترابطة': _works,
};

class _Catalog extends AnimeWitcherProvider {
  @override
  String get packageName => _sourceId;
  @override
  String get name => 'Preview';
  @override
  String get mainUrl => _site;
  @override
  String get version => '1';
  @override
  List<String> get languages => const ['ar'];
  @override
  Set<ProviderType> get supportedTypes => const {ProviderType.anime};

  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async => _fixtureShelves();

  @override
  Future<MultimediaItem> getDetails(String url) async => _series;

  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async => const [];

  @override
  Future<List<StreamResult>> loadStreams(String url) async => const [];
}

class _Home extends HomeData {
  @override
  HomeState build() => HomeSuccess(_fixtureShelves());
}

class _Details extends DetailsController {
  int refreshCalls = 0;

  @override
  Future<void> refreshDetails() async {
    refreshCalls++;
  }

  @override
  DetailsState build(String itemUrl) => DetailsState(
    details: AsyncData(_series),
    episodes: AsyncData(_series.episodes!),
    cast: AsyncData(_series.cast!),
    trailers: AsyncData(_series.trailers!),
    related: AsyncData(_works),
    recommendations: const AsyncData(<MultimediaItem>[]),
    seasonMap: {1: _series.episodes!},
    targetEpisode: _series.episodes!.first,
    item: _series,
    basicDetailsResolved: true,
    nextAiringResolved: true,
  );

  @override
  Future<void> loadDetails(MultimediaItem item, {bool autoPlay = false}) async {}

  @override
  Future<void> loadEpisodesOnDemand({bool forceReload = false}) async {}
}

class _Preferences extends MemoryStorageService {
  @override
  List<Map<String, dynamic>> getWatchHistory() => const [];

  @override
  int getPosition(String url) => 0;

  @override
  int getDuration(String url) => 0;

  @override
  int getEpisodePosition(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;

  @override
  int getEpisodeDuration(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;

  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      settings[key] as T? ?? defaultValue;

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async {
    settings[key] = value;
  }
}

class _Library extends Library {
  @override
  LibraryState build() =>
      const LibraryEmpty(LibraryCategory.favorite, LibraryMediaKind.anime);

  @override
  bool isFavorite(String url, {String? providerId}) => false;

  @override
  LibraryCategory? itemCategory(
    String url, {
    String? providerId,
    bool manga = false,
  }) => null;
}

class _Downloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => const [];
}

class _DownloadedFiles extends DownloadedFiles {
  @override
  Map<String, File?> build() => const {};

  @override
  Future<void> checkFile(MultimediaItem item, {Episode? episode}) async {}
}

class _SignedOut extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

class _EmptyHistory extends ContinueWatchingNotifier {
  @override
  List<HistoryItem> build() => const [];

  @override
  Future<void> refreshFromServer() async {}
}

class _CachePaths extends PathProviderPlatform {
  _CachePaths(this.path);
  final String path;

  @override
  Future<String?> getTemporaryPath() async => path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

Finder _decodedWithin(Finder root) => find.descendant(
  of: root,
  matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null),
  matchRoot: true,
);

Finder _decodedInside(Key key) => _decodedWithin(find.byKey(key));

// The new production hero keys the actual image candidate by source URL.
Finder _cinematicArtwork(String name) => find.byKey(
  ValueKey<String>('cinematic-anime-image:${_art(name)}'),
);

Finder _decodedCinematicArtwork(String name) =>
    _decodedWithin(_cinematicArtwork(name));

Finder _outerScrollable(Key key) =>
    find.descendant(of: find.byKey(key), matching: find.byType(Scrollable)).first;

Future<void> _scrollTo(
  WidgetTester tester,
  Key scroll,
  Finder target, {
  double alignment = 0.16,
}) async {
  await tester.scrollUntilVisible(
    target,
    200,
    scrollable: _outerScrollable(scroll),
    maxScrolls: 16,
  );
  await Scrollable.ensureVisible(tester.element(target), alignment: alignment);
  await tester.pump(const Duration(milliseconds: 350));
}

Future<void> _jumpToTop(WidgetTester tester, Key scroll) async {
  tester.state<ScrollableState>(_outerScrollable(scroll)).position.jumpTo(0);
  await tester.pump(const Duration(milliseconds: 350));
}

Future<void> _waitFor(WidgetTester tester, List<Finder> targets) async {
  // Disk cache and image codecs finish in real time, not the test fake clock.
  for (var i = 0; i < 400; i++) {
    if (targets.every((finder) => finder.evaluate().isNotEmpty)) {
      // Advance the image fade without waiting on other off-screen loads.
      await tester.pump(const Duration(milliseconds: 700));
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  for (final target in targets) {
    expect(target, findsWidgets);
  }
}

// Allow actual disk/image work to complete while driving finite navigation
// animations. A visible image shimmer can keep pumpAndSettle running while
// its disk cache is waiting in real time, so don't settle blindly on a route.
Future<void> _settleRoute(WidgetTester tester) async {
  await tester.pump();
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 80));
  }
}

Future<void> _showAppearance(WidgetTester tester, GoRouter router) async {
  unawaited(router.push<void>('/settings'));
  await tester.pumpAndSettle();
  final appearance = find.byKey(const ValueKey(SettingsSection.appearance));
  await tester.ensureVisible(appearance);
  await tester.tap(appearance);
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.byKey(_setting));
  await tester.pumpAndSettle();
}

void main() {
  final path = Platform.environment['AW_ANIME_PREVIEW_DIR'];
  final fixtures = Platform.environment['AW_ANIME_PREVIEW_ARTWORK_DIR'];
  late Directory cachePath;
  late PathProviderPlatform originalPaths;
  late BaseCacheManager originalDefaultCache;
  late DefaultCacheManager cache;

  if (path != null) {
    TestWidgetsFlutterBinding.ensureInitialized();
    setUpAll(() async {
      expect(fixtures, isNotNull, reason: 'Prepare the preview art first.');
      await loadArabicSurfaceFonts();
      cachePath = await Directory.systemTemp.createTemp('anime-preview-cache-');
      originalPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _CachePaths(cachePath.path);
      originalDefaultCache = CachedNetworkImageProvider.defaultCacheManager;
      cache = DefaultCacheManager();
      CachedNetworkImageProvider.defaultCacheManager = cache;

      for (final name in _artKeys) {
        final bytes = await File('$fixtures/$name.png').readAsBytes();
        final url = _art(name);
        for (final manager in [posterCacheManager, cache]) {
          await manager.putFile(
            url,
            bytes,
            fileExtension: 'png',
            maxAge: const Duration(days: 1),
          );
        }
      }
    });

    tearDownAll(() async {
      CachedNetworkImageProvider.defaultCacheManager = originalDefaultCache;
      await posterCacheManager.dispose();
      if (!identical(cache, originalDefaultCache)) await cache.dispose();
      PathProviderPlatform.instance = originalPaths;
      await cachePath.delete(recursive: true);
    });
  }

  testWidgets(
    'capture the real cinematic anime journey from the Settings switch',
    (tester) async {
      final output = Directory(path!)..createSync(recursive: true);
      final files = <Map<String, Object>>[];
      final seamSamples = <Map<String, Object>>[];
      Map<String, Object>? parallax;
      Future<void> screenshot(
        String name, {
        bool settle = true,
        bool checkSeam = false,
      }) async {
        if (settle) await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(_canvas),
        );
        final edge = checkSeam
            ? (tester.getRect(find.byKey(_gradient)).bottom -
                tester.getRect(find.byKey(_canvas)).top) * 2
            : null;
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 2);
          try {
            if (edge != null) {
              // The gradient is fully opaque at the hero clip boundary.
              // Probe actual rendered pixels in empty outer gutters, not
              // in text/episode controls that could legitimately change.
              final raw = (await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              ))!;
              final row = edge.floor();
              expect(row, inExclusiveRange(4, image.height - 5));
              var maxDelta = 0;
              for (final x in [8, 16, image.width - 17, image.width - 9]) {
                for (var y = row - 3; y <= row + 3; y++) {
                  for (var c = 0; c < 3; c++) {
                    final pixel = (y * image.width + x) * 4 + c;
                    final backdrop = ((row + 4) * image.width + x) * 4 + c;
                    final delta = (raw.getUint8(pixel) - raw.getUint8(backdrop)).abs();
                    if (delta > maxDelta) maxDelta = delta;
                  }
                }
              }
              expect(
                maxDelta,
                lessThanOrEqualTo(4),
                reason: 'Unexpected boundary color spike in $name at y=$edge',
              );
              seamSamples.add({
                'screen': '$name.png',
                'boundaryY': edge,
                'maxRgbChannelDelta': maxDelta,
                'pixelRatio': 2,
              });
            }
            final png = (await image.toByteData(
              format: ui.ImageByteFormat.png,
            ))!;
            await File('${output.path}/$name.png').writeAsBytes(
              png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
            );
            files.add({
              'file': '$name.png',
              'width': image.width,
              'height': image.height,
            });
          } finally {
            image.dispose();
          }
        });
      }

      const phoneInsets = FakeViewPadding(top: 47, bottom: 34);
      tester.view
        ..physicalSize = _phone
        ..devicePixelRatio = 1
        ..padding = phoneInsets
        ..viewPadding = phoneInsets;
      addTearDown(tester.view.reset);
      final visibility = VisibilityDetectorController.instance;
      final interval = visibility.updateInterval;
      visibility.updateInterval = Duration.zero;
      final artworkFallback = artworkFallbackEnabled.value;
      artworkFallbackEnabled.value = false;
      const secureStorage = MethodChannel(
        'plugins.it_nomads.com/flutter_secure_storage',
      );
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(secureStorage, (_) async => null);
      addTearDown(() {
        visibility.updateInterval = interval;
        artworkFallbackEnabled.value = artworkFallback;
        messenger.setMockMethodCallHandler(secureStorage, null);
      });

      final prefs = _Preferences()..settings[FirstRunSetup.storageKey] = 'done';
      final source = _Catalog();
      final orientationRequests = <Map<String, Object?>>[];
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          storageServiceProvider.overrideWithValue(prefs),
          // Resolve the production portrait/landscape request using cached
          // fixture bytes from the verified AniList sources. This source is
          // deliberately not an AnimeWitcher-native account/provider; the
          // landscape screenshot therefore exercises the AniList fallback.
          animeCinematicImageProvider.overrideWith((_, request) {
            orientationRequests.add({
              'portrait': request.portrait,
              'nativeBannerUrl': request.nativeBannerUrl,
              'malId': request.malId,
              'aniListId': request.aniListId,
            });
            return request.portrait
                ? _art('anilist-portrait')
                : request.nativeBannerUrl ?? _art('anilist-banner');
          }),
          extensionManagerProvider.overrideWithValue([source]),
          activeProviderProvider.overrideWithValue(source),
          homeDataProvider.overrideWith(_Home.new),
          detailsControllerProvider(_series.url).overrideWith(_Details.new),
          animeWitcherAccountControllerProvider.overrideWith(_SignedOut.new),
          continueWatchingProvider.overrideWith(_EmptyHistory.new),
          mangaHasOwnTabProvider.overrideWithValue(false),
          deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
          libraryProvider.overrideWith(_Library.new),
          downloadsProvider.overrideWith(_Downloads.new),
          downloadedFilesProvider.overrideWith(_DownloadedFiles.new),
          logicalDownloadStoreV2Provider.overrideWithValue(
            InMemoryLogicalDownloadStoreV2(),
          ),
        ],
      );
      final router = GoRouter(
        initialLocation: '/home',
        routes: [
          GoRoute(
            path: '/home',
            builder: (_, __) => const HomeScreen(),
          ),
          GoRoute(
            path: '/settings',
            builder: (_, __) => const SettingsScreen(),
          ),
          GoRoute(
            path: '/details',
            pageBuilder: (context, state) =>
                DetailsRoute($extra: state.extra! as DetailsRouteExtra)
                    .buildPage(context, state),
          ),
        ],
      );
      addTearDown(() {
        router.dispose();
        container.dispose();
      });
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.createDarkTheme(null),
            routerConfig: router,
            builder: (_, child) => RepaintBoundary(key: _canvas, child: child!),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byKey(_homeLogo), findsNothing);

      await _showAppearance(tester, router);
      final settingsRow = find.byKey(_setting);
      final toggle = find.descendant(of: settingsRow, matching: find.byType(Switch));
      expect(toggle.hitTestable(), findsOneWidget);
      expect(tester.widget<Switch>(toggle).value, isFalse);
      await screenshot('settings-off');
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(toggle).value, isTrue);
      expect(container.read(generalSettingsProvider).cinematicAnimeDetails, isTrue);
      expect(prefs.settings['cinematic_anime_details'], isTrue);
      await screenshot('settings-on');

      // The appearance detail is a MaterialPageRoute on top of /settings.
      Navigator.of(tester.element(settingsRow)).pop();
      await tester.pumpAndSettle();
      router.pop();
      await tester.pumpAndSettle();

      await _waitFor(tester, [_decodedInside(_homeLogo)]);
      expect(find.byType(HomeHeroCarousel), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(HomeHeroCarousel),
          matching: find.textContaining('أكشن'),
        ),
        findsNothing,
      );
      await screenshot('home-clearlogo');

      // A genuine tap on the hero (outside its play and details buttons).
      final carousel = tester.getRect(find.byType(HomeHeroCarousel));
      await tester.tapAt(Offset(carousel.center.dx, carousel.top + 125));
      await _settleRoute(tester);
      expect(find.byType(DetailsScreen), findsOneWidget);
      expect(find.byKey(_hero), findsOneWidget);
      // A title with real cached artwork must not show the artwork viewer
      // button in the cinematic header. The traditional poster viewer remains.
      expect(
        find.descendant(
          of: find.byKey(_hero),
          matching: find.byIcon(Icons.fullscreen_rounded),
        ),
        findsNothing,
      );
      expect(
        Directionality.of(tester.element(find.byKey(_hero))),
        TextDirection.rtl,
      );
      await _waitFor(tester, [
        _decodedCinematicArtwork('anilist-portrait'),
        _decodedInside(_logo),
      ]);
      // The revised cinematic design opens Episodes by default. Finding a
      // real row without touching the toggle proves the default expansion.
      final firstEpisode = find.byKey(ValueKey(_series.episodes!.first.url));
      await _scrollTo(tester, _detailsScroll, firstEpisode, alignment: 0.28);
      expect(firstEpisode.hitTestable(), findsOneWidget);
      await _waitFor(tester, [_decodedWithin(firstEpisode)]);
      await screenshot('anime-episodes');

      // Capture the page top with the actual episode section still expanded.
      await _jumpToTop(tester, _detailsScroll);
      await _waitFor(tester, [
        _decodedCinematicArtwork('anilist-portrait'),
        _decodedInside(_logo),
      ]);
      final metadata = find.byKey(_metadata);
      final fields = <(Key, String)>[
        (_metaYear, '2017'),
        (_metaType, 'مسلسل'),
        (_metaStatus, 'مكتمل'),
        (_rating, '8.15'),
      ];
      expect(metadata, findsOneWidget);
      final metadataBounds = tester.getRect(metadata);
      expect(metadataBounds.top, greaterThanOrEqualTo(0));
      expect(metadataBounds.bottom, lessThanOrEqualTo(_phone.height));
      final synopsis = find.byKey(_synopsisKey);
      final synopsisBounds = tester.getRect(synopsis);
      expect(
        synopsisBounds.top,
        greaterThanOrEqualTo(tester.getRect(find.byKey(_logo)).bottom),
        reason: 'The synopsis follows the logo.',
      );
      expect(
        metadataBounds.top,
        greaterThanOrEqualTo(synopsisBounds.bottom),
        reason: 'Metadata follows the synopsis.',
      );
      final excerpt = find.descendant(
        of: synopsis,
        matching: find.text(_synopsis),
      );
      expect(excerpt, findsOneWidget);
      expect(tester.widget<Text>(excerpt).maxLines, 2);
      expect(tester.renderObject<RenderParagraph>(excerpt).didExceedMaxLines, isTrue);
      final baseline = tester.getCenter(find.byKey(_metaYear)).dy;
      for (final (key, text) in fields) {
        final finder = find.byKey(key);
        expect(finder, findsOneWidget);
        expect(
          find.descendant(
            of: finder,
            matching: find.text(text, findRichText: true),
            matchRoot: true,
          ),
          findsWidgets,
        );
        final box = tester.getRect(finder);
        expect(box.width, greaterThan(0));
        expect(box.left, greaterThanOrEqualTo(0));
        expect(box.right, lessThanOrEqualTo(_phone.width));
        expect(box.center.dy, closeTo(baseline, 3));
      }
      expect(
        tester.getTopLeft(find.byKey(_actions)).dy,
        greaterThanOrEqualTo(metadataBounds.bottom),
        reason: 'The full action row follows the metadata.',
      );
      await screenshot('anime-details');

      // Film the real touch-driven scroll, one Flutter render per 1/30 sec.
      // All artwork and content come from the production DetailsScreen.
      // No composited fake backgrounds or synthetic layer animation.
      final frameDirectory = Directory('${output.path}/parallax-frames')
        ..createSync(recursive: true);
      const frameTime = Duration(microseconds: 33333);
      final position = tester
          .state<ScrollableState>(_outerScrollable(_detailsScroll))
          .position;
      expect(position.pixels, closeTo(0, 0.5));
      expect(position.maxScrollExtent, greaterThan(400));
      final artworkTop = tester.getTopLeft(find.byKey(_banner)).dy;
      final artworkWidth = tester.getRect(find.byKey(_banner)).width;
      final logoTop = tester.getTopLeft(find.byKey(_logo)).dy;
      final offsets = <double>[];
      final phases = <Map<String, Object>>[];
      var frame = 0;
      Duration timestamp() => frameTime * (frame + 1);
      void mark(String phase) => phases.add({'frame': frame, 'phase': phase});

      Future<void> record(int frames) async {
        for (var i = 0; i < frames; i++) {
          await tester.pump(frameTime);
          final boundary = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(_canvas),
          );
          final file = File(
            '${frameDirectory.path}/frame_${frame.toString().padLeft(4, '0')}.png',
          );
          await tester.runAsync(() async {
            final image = await boundary.toImage(pixelRatio: 1);
            try {
              final png = (await image.toByteData(
                format: ui.ImageByteFormat.png,
              ))!;
              await file.writeAsBytes(
                png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
              );
            } finally {
              image.dispose();
            }
          });
          offsets.add(position.pixels);
          frame++;
        }
      }

      mark('top');
      await screenshot('anime-parallax-top', settle: false, checkSeam: true);
      await record(15);

      final down = await tester.createGesture();
      await down.down(const Offset(72, 730), timeStamp: timestamp());
      mark('scroll-down');
      for (var i = 0; i < 21; i++) {
        await down.moveBy(const Offset(0, -10), timeStamp: timestamp());
        await record(1);
      }
      final middleOffset = position.pixels;
      final artworkTravel = artworkTop - tester.getTopLeft(find.byKey(_banner)).dy;
      final logoTravel = logoTop - tester.getTopLeft(find.byKey(_logo)).dy;
      expect(middleOffset, inExclusiveRange(100, 250));
      expect(logoTravel, closeTo(middleOffset, 12));
      expect(artworkTravel / logoTravel, inExclusiveRange(0.30, 0.70));
      mark('middle');
      await screenshot('anime-parallax-mid', settle: false, checkSeam: true);

      for (var i = 0; i < 21; i++) {
        await down.moveBy(const Offset(0, -10), timeStamp: timestamp());
        await record(1);
      }
      mark('hold');
      for (var i = 0; i < 12; i++) {
        // Stationary touch samples remove any residual fling velocity.
        await down.moveBy(Offset.zero, timeStamp: timestamp());
        await record(1);
      }
      await down.up(timeStamp: timestamp());
      await record(10);
      final peakOffset = position.pixels;
      expect(peakOffset, inExclusiveRange(320, 470));

      final up = await tester.createGesture();
      await up.down(const Offset(72, 270), timeStamp: timestamp());
      mark('scroll-up');
      final returnStep = (peakOffset + 24) / 42;
      for (var i = 0; i < 42; i++) {
        // Account for touch slop and stop at the real scroll boundary.
        final remaining = position.pixels;
        final delta = i < 3
            ? returnStep
            : remaining.clamp(0.0, returnStep).toDouble();
        await up.moveBy(Offset(0, delta), timeStamp: timestamp());
        await record(1);
      }
      expect(position.pixels, closeTo(0, 4));
      // The very same returning finger continues past the top. A modest
      // 90dp touch movement is safely below a pull-to-refresh action.
      mark('top-overscroll');
      for (var i = 0; i < 15; i++) {
        await up.moveBy(const Offset(0, 6), timeStamp: timestamp());
        await record(1);
      }
      mark('stretch-hold');
      for (var i = 0; i < 12; i++) {
        await up.moveBy(Offset.zero, timeStamp: timestamp());
        await record(1);
      }
      final stretchOffset = position.pixels;
      final stretchedArtworkWidth = tester.getRect(find.byKey(_banner)).width;
      final stretchedLogoDown = tester.getTopLeft(find.byKey(_logo)).dy - logoTop;
      final stretchScale = stretchedArtworkWidth / artworkWidth;
      expect(stretchOffset, inExclusiveRange(-90, -20));
      expect(stretchScale, inExclusiveRange(1.005, 1.25));
      expect(stretchedLogoDown, closeTo(-stretchOffset, 8));
      await screenshot('anime-parallax-overscroll', settle: false);

      mark('spring-release');
      await up.up(timeStamp: timestamp());
      await record(38);
      expect(position.pixels, closeTo(0, 3));
      expect(tester.getRect(find.byKey(_banner)).width, closeTo(artworkWidth, 2));
      expect(tester.getTopLeft(find.byKey(_logo)).dy, closeTo(logoTop, 3));
      final fixture = container.read(detailsControllerProvider(_series.url).notifier)
          as _Details;
      expect(fixture.refreshCalls, 0, reason: 'A small stretch is not a refresh.');
      expect(frame, 186);
      expect(tester.takeException(), isNull);
      parallax = {
        'fps': 30,
        'frames': frame,
        'width': _phone.width.toInt(),
        'height': _phone.height.toInt(),
        'renderer': 'Actual touch gestures on the Flutter DetailsScreen',
        'middleScrollOffset': middleOffset,
        'peakScrollOffset': peakOffset,
        'finalScrollOffset': position.pixels,
        'topOverscrollOffset': stretchOffset,
        'overscrollArtworkScale': stretchScale,
        'overscrollLogoDown': stretchedLogoDown,
        'refreshCalls': fixture.refreshCalls,
        'middleArtworkTravel': artworkTravel,
        'middleLogoTravel': logoTravel,
        'phases': phases,
        'frameScrollOffsets': offsets,
      };
      // The following More screenshot starts at the original scroll position.
      await _jumpToTop(tester, _detailsScroll);

      final more = find.byKey(_more);
      await tester.ensureVisible(more);
      await _settleRoute(tester);
      expect(more.hitTestable(), findsOneWidget);
      await tester.tap(more);
      await _settleRoute(tester);
      final overview = find.byKey(_overview);
      expect(overview, findsOneWidget);
      expect(
        find.descendant(of: overview, matching: find.text(_synopsis)),
        findsOneWidget,
      );
      await screenshot('anime-more');

      final explore = find.descendant(
        of: overview,
        matching: find.text('استكشف الأنمي'),
      );
      await _scrollTo(tester, _overviewScroll, explore, alignment: 0.21);
      final tabs = find.descendant(
        of: overview,
        matching: find.byType(DetailsExtraTabs),
      );
      await _waitFor(tester, [_decodedWithin(tabs)]);
      await screenshot('anime-more-explore');

      final characters = find.descendant(
        of: tabs,
        matching: find.text('الشخصيات'),
      );
      await tester.ensureVisible(characters);
      await tester.pump(const Duration(milliseconds: 250));
      expect(characters.hitTestable(), findsOneWidget);
      await tester.tap(characters);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final rail = find.descendant(
        of: tabs,
        matching: find.byType(DetailsCharacterRails),
      );
      await _waitFor(tester, [_decodedWithin(rail)]);
      await screenshot('anime-more-characters');
      await tester.tap(find.byKey(_close));
      await _settleRoute(tester);
      expect(overview, findsNothing);
      expect(find.byType(DetailsScreen), findsOneWidget);

      const landscapeInsets = FakeViewPadding(left: 47, right: 47, bottom: 21);
      tester.view
        ..physicalSize = _landscape
        ..padding = landscapeInsets
        ..viewPadding = landscapeInsets;
      await _settleRoute(tester);
      await _jumpToTop(tester, _detailsScroll);
      await _waitFor(tester, [
        _decodedCinematicArtwork('anilist-banner'),
        _decodedInside(_logo),
      ]);
      expect(_cinematicArtwork('anilist-portrait'), findsNothing);
      await screenshot('anime-details-landscape');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        orientationRequests.any(
          (request) => request['portrait'] == true &&
              request['nativeBannerUrl'] == null &&
              request['aniListId'] == 97940,
        ),
        isTrue,
      );
      expect(
        orientationRequests.any(
          (request) => request['portrait'] == false &&
              request['nativeBannerUrl'] == null &&
              request['aniListId'] == 97940,
        ),
        isTrue,
        reason: 'Non-native fixture exercises the exact AniList wide fallback.',
      );
      expect(files, hasLength(12));
      expect(seamSamples, hasLength(2));
      expect(parallax, isNotNull);
      File('${output.path}/capture.json').writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert({
          'renderer': 'Flutter widget tester (Linux; not an iPhone recording)',
          'targetPlatform': 'iOS',
          'locale': 'ar',
          'fixture': 'Black Clover; catalogue, switching and artwork caches isolated',
          'characterArtwork': 'See artwork-sources.json for URLs and fallbacks.',
          'ratingFixture': {
            'malId': 34572,
            'score': 8.15,
            'kind': 'Frozen test example, not live MAL data',
            'snapshotDate': '2026-12-27',
            'catalogueMirrors': [
              'https://mal-nextjs.vercel.app/anime/34572',
              'https://www.anime-archived.com/anime/34572',
            ],
          },
          'seamSamples': seamSamples,
          'orientationArtwork': {
            'portrait': 'anilist-portrait',
            'landscape': 'anilist-banner',
            'landscapeReason': 'A non-native fixture exercises AniList fallback; native priority is covered by focused production tests.',
            'requests': orientationRequests,
            'sources': 'See artwork-sources.json for downloaded origins.',
          },
          'capturePixelRatio': 2,
          'screens': files,
          'parallax': parallax!,
        }),
      );
    },
    skip: path == null,
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
}
