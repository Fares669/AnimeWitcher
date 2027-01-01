import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/item_provider_resolution.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/core/providers/episode_sort_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/details_screen.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/cinematic_anime_details_hero.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_desktop_hero.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_rotating_arrow.dart';
import 'package:animewitcher/features/home/presentation/view_all_screen.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:animewitcher/shared/widgets/catalog_page.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/memory_storage_service.dart';

final class _Storage extends MemoryStorageService {
  int playPosition = 0;
  int playPositionReads = 0;
  int playDurationReads = 0;

  @override
  Future<Map<String, Map<String, dynamic>>> getAllDownloadMetadata() async =>
      const <String, Map<String, dynamic>>{};

  @override
  String? getString(String key) => settings[key] as String?;

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async {
    settings[key] = value;
  }

  @override
  int getPosition(String url) => 0;

  @override
  List<Map<String, dynamic>> getWatchHistory() =>
      const <Map<String, dynamic>>[];

  @override
  int getEpisodePosition(
    String epUrl, {
    String? mainUrl,
    int? season,
    int? episode,
  }) {
    playPositionReads++;
    return playPosition;
  }

  @override
  int getEpisodeDuration(
    String epUrl, {
    String? mainUrl,
    int? season,
    int? episode,
  }) {
    playDurationReads++;
    return playPosition == 0 ? 0 : 90000;
  }
}

final class _EmptyLibrary extends Library {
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

final class _EmptyDownloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => const <DownloadItem>[];
}

final class _ReadyDetailsController extends DetailsController {
  _ReadyDetailsController(this.item);

  final MultimediaItem item;

  @override
  DetailsState build(String itemUrl) => DetailsState(
    details: AsyncData<MultimediaItem?>(item),
    episodes: AsyncData<List<Episode>>(item.episodes ?? const <Episode>[]),
    cast: const AsyncData<List<Actor>>(<Actor>[]),
    trailers: const AsyncData<List<Trailer>>(<Trailer>[]),
    related: const AsyncData<List<MultimediaItem>>(<MultimediaItem>[]),
    recommendations: const AsyncData<List<MultimediaItem>>(<MultimediaItem>[]),
    seasonMap: <int, List<Episode>>{1: item.episodes ?? const <Episode>[]},
    item: item,
    isMovie: item.contentType == MultimediaContentType.movie,
    basicDetailsResolved: true,
    nextAiringResolved: true,
  );

  @override
  Future<void> loadDetails(
    MultimediaItem item, {
    bool autoPlay = false,
  }) async {}

  @override
  Future<void> loadEpisodesOnDemand({bool forceReload = false}) async {}
}

final class _ProjectionFiles extends DownloadedFiles {
  @override
  Map<String, File?> build() => {};
  @override
  Future<void> checkFile(MultimediaItem item, {Episode? episode}) async {}
}

final class _ProjectionSort extends EpisodeSortAscendingNotifier {
  @override
  bool build() => true;
  @override
  void setAscending(bool value) => state = value;
}

final class _ProjectionWatch extends Fake implements EpisodeWatchRepository {
  final watched = <String>{};
  @override
  bool isWatched(String mainUrl, Episode episode) =>
      watched.contains(episode.url);
  @override
  bool? getExplicitState(String mainUrl, Episode episode) =>
      watched.contains(episode.url) ? true : null;
}

final class _PendingEpisodeDetails extends _ReadyDetailsController {
  _PendingEpisodeDetails(super.item);

  final response = Completer<List<Episode>>();
  var requests = 0;

  @override
  DetailsState build(String itemUrl) => super
      .build(itemUrl)
      .copyWith(episodes: const AsyncLoading<List<Episode>>());

  @override
  Future<void> loadEpisodesOnDemand({bool forceReload = false}) async {
    requests++;
    final episodes = await response.future;
    state = state.copyWith(
      episodes: AsyncData(episodes),
      seasonMap: {1: episodes},
    );
  }
}

class _EpisodeCopyPaths extends PathProviderPlatform {
  _EpisodeCopyPaths(this.root);
  final String root;
  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

const _catalogOriginProvider = 'fixture.details-catalog-source';
const _catalogGenre = 'دراما';
const _catalogStudio = 'Fixture Animation Studio';

final class _DetailsCatalogProvider extends AnimeWitcherNativeProvider {
  _DetailsCatalogProvider(Dio dio, _Storage storage)
    : super(dio, SettingsRepository(storage));

  final requests = <({String facet, int offset})>[];

  @override
  Future<ProviderMediaPage> getStudioPage(
    String studio, {
    int offset = 0,
    int limit = 30,
  }) async {
    expect(studio, _catalogStudio);
    expect(limit, viewAllPageSize);
    return _page('studio', offset);
  }

  @override
  Future<ProviderMediaPage> searchPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async {
    expect(query, isEmpty);
    expect(filters.genres, {_catalogGenre});
    expect(filters.studios, isEmpty);
    expect(limit, searchPageSize);
    return _page('genre', offset);
  }

  ProviderMediaPage _page(String facet, int offset) {
    requests.add((facet: facet, offset: offset));
    final nextOffset = switch (offset) {
      0 => 37,
      37 => 91,
      91 => 121,
      _ => throw StateError('Unexpected fixture cursor: $offset'),
    };
    return ProviderMediaPage(
      items: [
        for (var index = 0; index < 24; index++)
          MultimediaItem(
            title: 'Result ${offset + index}',
            url: 'https://catalog.test/anime/${offset + index}',
            provider: _catalogOriginProvider,
            posterUrl: '',
            contentType: MultimediaContentType.anime,
          ),
      ],
      nextOffset: nextOffset,
      hasMore: offset != 91,
    );
  }
}

void main() {
  Directory? cinematicCacheRoot;
  tearDownAll(() => cinematicCacheRoot?.deleteSync(recursive: true));

  testWidgets(
    'cinematic setting switches the live Details route without losing episode intent',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      // Keep singleton disk cache setup confined to this dedicated test
      // isolate. Initialize it outside the fake timer zone.
      final cacheRoot = cinematicCacheRoot ??= Directory.systemTemp
          .createTempSync('cinematic-route-cache-');
      final oldPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _EpisodeCopyPaths(cacheRoot.path);
      const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
      const secureChannel = MethodChannel(
        'plugins.it_nomads.com/flutter_secure_storage',
      );
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        pathChannel,
        (_) async => cacheRoot.path,
      );
      messenger.setMockMethodCallHandler(secureChannel, (_) async => null);
      addTearDown(() {
        messenger.setMockMethodCallHandler(pathChannel, null);
        messenger.setMockMethodCallHandler(secureChannel, null);
        PathProviderPlatform.instance = oldPaths;
      });
      await tester.runAsync(() async {
        await posterCacheManager.getFileFromCache('cinematic-route-init');
        await CachedNetworkImageProvider.defaultCacheManager.getFileFromCache(
          'cinematic-route-init',
        );
      });
      final oldQuality = highQualityArtwork.value;
      highQualityArtwork.value = false;
      addTearDown(() => highQualityArtwork.value = oldQuality);
      await tester.runAsync(loadArabicSurfaceFonts);
      const cover = 'https://cinematic.test/portrait.jpg';
      const logo = 'https://cinematic.test/logo.png';
      const legacyLogo = 'https://cinematic.test/legacy-logo.png';
      final image = (await tester.runAsync(() async {
        final bytes = await rootBundle.load('assets/images/anime4k_sample.jpg');
        final codec = await ui.instantiateImageCodec(
          bytes.buffer.asUint8List(),
        );
        try {
          return (await codec.getNextFrame()).image;
        } finally {
          codec.dispose();
        }
      }))!;
      final coverKey = await ResizeImage.resizeIfNeeded(
        390,
        null,
        CachedNetworkImageProvider(cover, cacheManager: posterCacheManager),
      ).obtainKey(ImageConfiguration.empty);
      imageCache.putIfAbsent(
        coverKey,
        () => OneFrameImageStreamCompleter(
          SynchronousFuture(ImageInfo(image: image.clone())),
        ),
      );
      final logoRecorder = ui.PictureRecorder();
      final canvas = ui.Canvas(logoRecorder);
      final layout = TextPainter(
        text: const TextSpan(
          text: 'THE SEA',
          style: TextStyle(
            color: Colors.white,
            fontSize: 45,
            fontFamily: AppTheme.appFontFamily,
            fontWeight: FontWeight.w800,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      layout.paint(canvas, Offset.zero);
      layout.dispose();
      final picture = logoRecorder.endRecording();
      final logoImage = picture.toImageSync(320, 80);
      picture.dispose();
      // The title decode is exactly the production's 350 * .82 width,
      // multiplied by 1.25 for logo headroom. It lives in the same cache.
      for (final url in [logo, legacyLogo]) {
        final key = await ResizeImage(
          CachedNetworkImageProvider(url),
          width: 359,
          height: 98,
          policy: ResizeImagePolicy.fit,
        ).obtainKey(ImageConfiguration.empty);
        imageCache.putIfAbsent(
          key,
          () => OneFrameImageStreamCompleter(
            SynchronousFuture(ImageInfo(image: logoImage.clone())),
          ),
        );
        addTearDown(() => imageCache.evict(key));
      }
      final legacyKey = await ResizeImage.resizeIfNeeded(
        null,
        70,
        QueuedPosterImageProvider.defaultCacheDisk(legacyLogo),
      ).obtainKey(ImageConfiguration.empty);
      imageCache.putIfAbsent(
        legacyKey,
        () => OneFrameImageStreamCompleter(
          SynchronousFuture(ImageInfo(image: logoImage.clone())),
        ),
      );
      addTearDown(() => imageCache.evict(legacyKey));
      image.dispose();
      logoImage.dispose();
      addTearDown(() => imageCache.evict(coverKey));
      const boundary = ValueKey('cinematic-route-capture');
      final item = MultimediaItem(
        title: 'رحلة إلى البحر',
        url: 'https://example.test/cinematic-episodes',
        posterUrl: '',
        logoUrl: legacyLogo,
        description: 'تبدأ رحلة جديدة إلى البحر، حيث يبحث الأصدقاء عن أسرار الجزيرة الغامضة ويتعلمون الصبر والشجاعة.',
        contentType: MultimediaContentType.anime,
        year: 2027,
        catalogType: 'مسلسل',
        syncData: const {
          'awState': 'مستمر',
          'awYear': '2027',
          'awType': 'مسلسل',
          nativeAnimePosterSyncKey: cover,
          nativeAnimeBannerSyncKey: '',
        },
        score: 8.3,
      );
      final controller = _PendingEpisodeDetails(item);
      var logoRequests = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(_Storage()),
            detailsControllerProvider(item.url).overrideWith(() => controller),
            libraryProvider.overrideWith(_EmptyLibrary.new),
            episodeWatchRepositoryProvider.overrideWithValue(
              _ProjectionWatch(),
            ),
            episodeSortAscendingProvider.overrideWith(_ProjectionSort.new),
            logicalDownloadStoreV2Provider.overrideWithValue(
              InMemoryLogicalDownloadStoreV2(),
            ),
            downloadsProvider.overrideWith(_EmptyDownloads.new),
            downloadedFilesProvider.overrideWith(_ProjectionFiles.new),
            animeHeroArtworkProvider.overrideWith((_, _) {
              logoRequests++;
              return (logoUrl: logo, bannerUrl: null);
            }),
            ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette)
                .copyWith(platform: TargetPlatform.iOS),
            builder: (_, child) =>
                RepaintBoundary(key: boundary, child: child!),
            home: DetailsScreen(item: item),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(DetailsDesktopHero), findsOneWidget);
      expect(find.byType(CinematicAnimeDetailsHero), findsNothing);
      expect(controller.requests, 0);
      expect(logoRequests, 0);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(DetailsScreen)),
        listen: false,
      );
      final settings = container.read(generalSettingsProvider.notifier);
      await settings.setCinematicAnimeDetails(true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(CinematicAnimeDetailsHero), findsOneWidget);
      expect(find.byType(DetailsDesktopHero), findsNothing);
      expect(controller.requests, 1);
      expect(logoRequests, 1);
      controller.response.complete(const <Episode>[]);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('cinematic-anime-image:$cover')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('cinematic-anime-image:$cover')),
          matching: find.byWidgetPredicate(
            (widget) => widget is RawImage && widget.image != null,
          ),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey(logo)), findsOneWidget);
      expect(
        find.byKey(const ValueKey('cinematic-anime-logo')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey(legacyLogo)), findsNothing);
      final more = find.byKey(const ValueKey('cinematic-anime-more'));
      expect(more.hitTestable(), findsOneWidget);
      await captureArabicSurface(
        tester,
        boundary,
        'cinematic-anime-details-ar',
      );
      await tester.tap(more);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('cinematic-anime-overview')),
        findsOneWidget,
      );
      await captureArabicSurface(
        tester,
        boundary,
        'cinematic-anime-overview-ar',
      );
      await tester.tap(
        find.byKey(const ValueKey('cinematic-anime-overview-close')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(CinematicAnimeDetailsHero), findsOneWidget);
      bool expanded() => tester
          .widget<DetailsRotatingArrow>(
            find.descendant(
              of: find.byKey(const ValueKey('details-episodes-toggle')),
              matching: find.byType(DetailsRotatingArrow),
            ),
          )
          .flipped;
      expect(expanded(), isTrue);
      await settings.setCinematicAnimeDetails(false);
      await tester.pumpAndSettle();
      expect(find.byType(DetailsDesktopHero), findsOneWidget);
      expect(expanded(), isFalse);
      await settings.setCinematicAnimeDetails(true);
      await tester.pumpAndSettle();
      expect(expanded(), isTrue);
      expect(controller.requests, 1);
      final toggle = find.byKey(const ValueKey('details-episodes-toggle'));
      await Scrollable.ensureVisible(tester.element(toggle));
      await tester.pumpAndSettle();
      await tester.tap(toggle.hitTestable());
      await tester.pumpAndSettle();
      expect(expanded(), isFalse);
      await settings.setCinematicAnimeDetails(false);
      await tester.pumpAndSettle();
      expect(expanded(), isFalse);
      await settings.setCinematicAnimeDetails(true);
      await tester.pumpAndSettle();
      expect(expanded(), isFalse);
      expect(controller.requests, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  for (final (facet, label) in [
    ('studio', _catalogStudio),
    ('genre', 'Drama'),
  ]) {
    testWidgets('Details $facet preserves its loaded grid on a nested return', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(390, 844)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      final storage = _Storage();
      final source = _DetailsCatalogProvider(dio, storage);
      final origin = MultimediaItem(
        title: 'Browse from this anime',
        url: 'https://catalog.test/anime/origin',
        provider: _catalogOriginProvider,
        posterUrl: '',
        description: 'Episode one starts at sea.',
        contentType: MultimediaContentType.anime,
        tags: const [_catalogGenre],
        syncData: const {'awStudio': _catalogStudio},
      );

      const open = ValueKey('open-catalog-origin-details');
      const close = ValueKey('pop-catalog-result-details');
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (context, _) => Scaffold(
              body: TextButton(
                key: open,
                onPressed: () => origin.openDetails(context),
                child: const Text('Open'),
              ),
            ),
          ),
          GoRoute(
            path: '/details',
            pageBuilder: (context, state) {
              final extra = state.extra! as DetailsRouteExtra;
              final child = extra.item.url == origin.url
                  ? DetailsScreen(item: origin)
                  : Scaffold(
                      appBar: AppBar(
                        leading: const BackButton(key: close),
                        title: Text('Details: ${extra.item.title}'),
                      ),
                    );
              final flight = extra.flight;
              if (flight != null) {
                return CardFlightPage<void>(
                  key: state.pageKey,
                  flight: flight,
                  detailPage: true,
                  child: child,
                );
              }
              return MaterialPage<void>(key: state.pageKey, child: child);
            },
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            detailsControllerProvider(origin.url)
                .overrideWith(() => _ReadyDetailsController(origin)),
            itemSourceProvider(_catalogOriginProvider).overrideWithValue(source),
            libraryProvider.overrideWith(_EmptyLibrary.new),
            episodeWatchRepositoryProvider.overrideWithValue(_ProjectionWatch()),
            episodeSortAscendingProvider.overrideWith(_ProjectionSort.new),
            logicalDownloadStoreV2Provider.overrideWithValue(
              InMemoryLogicalDownloadStoreV2(),
            ),
            downloadsProvider.overrideWith(_EmptyDownloads.new),
            downloadedFilesProvider.overrideWith(_ProjectionFiles.new),
          ],
          child: MaterialApp.router(
            routerConfig: router,
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette)
                .copyWith(platform: TargetPlatform.iOS),
          ),
        ),
      );
      await tester.tap(find.byKey(open));
      await tester.pumpAndSettle();

      final chip = find.text(label);
      final detailsScroll = find.descendant(
        of: find.byKey(const PageStorageKey<String>('desktop-details-info-tab')),
        matching: find.byType(Scrollable),
      );
      Future<void> tapFacet() async {
        if (chip.evaluate().isEmpty) {
          await tester.scrollUntilVisible(chip, 260, scrollable: detailsScroll);
        }
        await Scrollable.ensureVisible(tester.element(chip), alignment: 0.4);
        await tester.pumpAndSettle();
        await tester.tap(chip.hitTestable());
        await tester.pumpAndSettle();
      }

      await tapFacet();
      final catalog = find.byType(ViewAllScreen);
      expect(tester.widget<ViewAllScreen>(catalog).title, label);
      final catalogBody = find.descendant(
        of: catalog,
        matching: find.byType(CatalogBody),
      );
      CatalogBody body() => tester.widget<CatalogBody>(catalogBody);
      expect(source.requests, [(facet: facet, offset: 0)]);
      expect(body().itemCount, 24);

      final controller = body().scrollController!;
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      final beforeReturn = controller.position.pixels;
      expect(beforeReturn, greaterThan(0));
      expect(body().itemCount, 48);
      final loaded = [(facet: facet, offset: 0), (facet: facet, offset: 37)];
      expect(source.requests, loaded);
      final catalogState = tester.state(catalog);

      final card = find
          .descendant(of: catalog, matching: find.byType(MultimediaCard))
          .hitTestable()
          .first;
      final title = tester.widget<MultimediaCard>(card).title;
      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(find.text('Details: $title'), findsOneWidget);
      expect(source.requests, loaded);

      await tester.tap(find.byKey(close));
      await tester.pumpAndSettle();
      expect(tester.state(catalog), same(catalogState));
      expect(body().scrollController, same(controller));
      expect(controller.position.pixels, closeTo(beforeReturn, 0.01));
      expect(body().itemCount, 48);
      expect(body().isLoading, isFalse);
      expect(source.requests, loaded);

      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(source.requests, [...loaded, (facet: facet, offset: 91)]);
      expect(body().itemCount, 72);

      // Closing the whole catalog still opens an independent, fresh browse.
      Navigator.of(tester.element(catalog)).pop();
      await tester.pumpAndSettle();
      await tapFacet();
      expect(tester.state(catalog), isNot(same(catalogState)));
      expect(body().itemCount, 24);
      expect(source.requests, [
        ...loaded,
        (facet: facet, offset: 91),
        (facet: facet, offset: 0),
      ]);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}
