import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/details_screen.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_desktop_hero.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:animewitcher/shared/widgets/thumbnail_error_placeholder.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:file/file.dart' as fs;
import 'package:flutter/foundation.dart';
// Match the route's Material compatibility API.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:octo_image/octo_image.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../../support/memory_storage_service.dart';

const _route = 'local://hero-artwork-fixture';
const _open = 'افتح التفاصيل';
const _item = 'عمل عربي في الاختبار';
const _cover = 'https://fixture.invalid/c14-hero-cover.png';
const _banner = 'https://fixture.invalid/c14-hero-banner.png';
const _alternateBanner = 'https://fixture.invalid/c14-hero-banner-fresh.png';
const _viewer = 'https://fixture.invalid/c14-hero-viewer-old.png';
const _freshViewer = 'https://fixture.invalid/c14-hero-viewer-fresh.png';
const _logo = 'https://fixture.invalid/0099-hero-logo.png';
const _revisedLogo = 'https://fixture.invalid/0099-revised-logo.png';
const _badLogo = 'https://fixture.invalid/0099-unusable-logo.png';
const _stockLogo = bool.fromEnvironment('STOCK_HERO_LOGO');
const _background = Color(0xff365aa4);
const _foreground = Color(0xffb75c27);
const _revised = Color(0xff298443);
const _frame = ValueKey<String>('c14-details-artwork-frame');
const _posterKey = ValueKey<String>('details-hero-poster');
const _scrollKey = PageStorageKey<String>('desktop-details-info-tab');
const _superseded = 'https://fixture.invalid/c27-old-cover.png';
const _switchedOff = 'https://fixture.invalid/c27-disabled-cover.png';
const _oldId = 961033;
const _disabledId = 961035;
const _stockArtwork = bool.fromEnvironment('C27_ARTWORK_STOCK');

class _DeferredArtwork extends ArtworkFallbackService {
  _DeferredArtwork() : super(Dio(), MemoryStorageService());

  final calls = <int>[];
  final pending = <int, Completer<String?>>{};
  final resolved = <int, String>{};

  @override
  bool hasResolved(int malId) => resolved.containsKey(malId);

  @override
  String? cached(int malId) => resolved[malId];

  // The mock has no wide fallback. Negative cache hits do not call Dio.
  @override
  bool hasResolvedBanner(int malId) => true;

  @override
  String? cachedBanner(int malId) => null;

  @override
  String? cachedAnimeResolution(int malId, {required bool preferBanner}) =>
      preferBanner ? '' : resolved[malId];

  @override
  bool hasResolvedTitle(String title) => false;

  @override
  Future<String?> posterFor(int malId) {
    calls.add(malId);
    return pending.putIfAbsent(malId, Completer<String?>.new).future;
  }

  void complete(int malId, String url) {
    resolved[malId] = url;
    pending.remove(malId)!.complete(url);
  }
}

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _HeldArtworkFiles implements FileSystem {
  _HeldArtworkFiles(this.delegate, this.names);

  final FileSystem delegate;
  final Set<String> names;
  final release = Completer<void>();
  final opened = <String>{};

  @override
  Future<fs.File> createFile(String name) async {
    if (names.contains(name)) {
      opened.add(name);
      await release.future;
    }
    return delegate.createFile(name);
  }
}

class _MissingMangaArtwork extends ArtworkFallbackService {
  _MissingMangaArtwork() : super(Dio(), MemoryStorageService());

  final pending = Completer<({String? cover, String? banner})>();
  int lookups = 0;

  @override
  ({String? cover, String? banner})? cachedManga(int? malId, String title) =>
      null;

  @override
  Future<({String? cover, String? banner})> mangaArtwork({
    int? malId,
    String title = '',
  }) {
    lookups++;
    return pending.future;
  }
}

class _Library extends Library {
  @override
  LibraryState build() =>
      const LibraryEmpty(LibraryCategory.favorite, LibraryMediaKind.anime);

  void refreshOtherTitles() =>
      state = LibraryEmpty(LibraryCategory.favorite, LibraryMediaKind.anime);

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

class _Details extends DetailsController {
  _Details(this.initial);
  final MultimediaItem initial;

  @override
  DetailsState build(String itemUrl) => DetailsState(
    details: AsyncData(initial),
    episodes: AsyncData(initial.episodes!),
    cast: const AsyncData(<Actor>[]),
    trailers: const AsyncData(<Trailer>[]),
    related: const AsyncData(<MultimediaItem>[]),
    recommendations: const AsyncData(<MultimediaItem>[]),
    seasonMap: {1: initial.episodes!},
    item: initial,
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

  void publishArtwork(MultimediaItem item) =>
      state = state.copyWith(item: item, details: AsyncData(item));
}

Future<Uint8List> _png(int width, int height, Color color) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)..drawColor(color, ui.BlendMode.src);
  // A visible second band catches unexpected crop or geometry changes.
  canvas.drawRect(
    Rect.fromLTWH(0, height * .75, width.toDouble(), height * .25),
    ui.Paint()..color = color.withValues(red: color.r / 2),
  );
  final picture = recorder.endRecording();
  final pixels = picture.toImageSync(width, height);
  picture.dispose();
  try {
    final rgba = (await pixels.toByteData(format: ui.ImageByteFormat.png))!;
    return rgba.buffer.asUint8List(rgba.offsetInBytes, rgba.lengthInBytes);
  } finally {
    pixels.dispose();
  }
}

Finder _art(String url) => find.byWidgetPredicate(
  (widget) => widget is FallbackPosterImage && widget.imageUrl == url,
);

Finder _raw(String url) => find.descendant(
  of: _art(url),
  matching: find.byWidgetPredicate(
    (widget) => widget is RawImage && widget.image != null,
  ),
);

Future<void> _pumpDecoded(WidgetTester tester, List<String> urls) async {
  for (var i = 0; i < 100; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 16));
    if (urls.every((url) => _raw(url).evaluate().length == 1)) {
      await tester.pumpAndSettle();
      return;
    }
  }
  fail('hero artwork did not decode on this route: $urls');
}

Future<String> _frameHash(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_frame),
  );
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final pixels = (await image.toByteData())!;
      return sha256
          .convert(
            pixels.buffer.asUint8List(
              pixels.offsetInBytes,
              pixels.lengthInBytes,
            ),
          )
          .toString();
    } finally {
      image.dispose();
    }
  }))!;
}

Future<int> _decodedColor(WidgetTester tester, String url) async {
  final image = tester.widget<RawImage>(_raw(url)).image!;
  return (await tester.runAsync(() async {
    final bytes = (await image.toByteData())!;
    return bytes.getUint32(0);
  }))!;
}

bool _hasLogo(Widget widget, String url) {
  if (widget is! OctoImage) return false;
  final image = widget.image;
  final source = image is ResizeImage ? image.imageProvider : image;
  return source is CachedNetworkImageProvider && source.url == url;
}

Finder _logoWidget(String url) =>
    find.byWidgetPredicate((widget) => _hasLogo(widget, url));

Future<RawImage> _waitForLogo(
  WidgetTester tester,
  String url,
  int height,
) async {
  final decoded = find.descendant(
    of: _logoWidget(url),
    matching: find.byWidgetPredicate(
      (widget) => widget is RawImage && widget.image?.height == height,
    ),
  );
  for (var i = 0; i < 100 && decoded.evaluate().isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(decoded, findsOneWidget);
  await tester.pumpAndSettle();
  return tester.widget<RawImage>(decoded);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform previousPaths;
  late DefaultCacheManager fullCache;
  late Set<String> heldArtworkFiles;

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('c14-details-art-');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    fullCache = DefaultCacheManager();
    final cover = await _png(400, 600, _foreground);
    await posterCacheManager.putFile(
      _cover,
      cover,
      fileExtension: 'png',
      maxAge: const Duration(hours: 1),
    );
    await posterCacheManager.putFile(
      _banner,
      await _png(2000, 1120, _background),
      fileExtension: 'png',
      maxAge: const Duration(hours: 1),
    );
    heldArtworkFiles = {
      for (final url in [_cover, _banner])
        (await posterCacheManager.getFileFromCache(url))!
            .file.path.split(Platform.pathSeparator).last,
    };
    await posterCacheManager.putFile(
      _alternateBanner,
      await _png(2000, 1120, _revised),
      fileExtension: 'png',
      maxAge: const Duration(hours: 1),
    );
    for (final (url, color) in [
      (_superseded, const Color(0xffbd2665)),
      (_switchedOff, const Color(0xff1583bd)),
    ]) {
      await posterCacheManager.putFile(
        url,
        await _png(400, 600, color),
        fileExtension: 'png',
        maxAge: const Duration(hours: 1),
      );
    }
    for (final (url, color) in [
      (_logo, const Color(0xffc77243)),
      (_revisedLogo, const Color(0xff08a484)),
    ]) {
      await fullCache.putFile(
        url,
        await _png(600, 250, color),
        fileExtension: 'png',
        maxAge: const Duration(hours: 1),
      );
    }
    await fullCache.putFile(
      _badLogo,
      Uint8List.fromList([0, 1, 2, 3]),
      fileExtension: 'png',
      maxAge: const Duration(hours: 1),
    );
    for (final url in [_viewer, _freshViewer, _cover]) {
      await fullCache.putFile(
        url,
        cover,
        fileExtension: 'png',
        maxAge: const Duration(hours: 1),
      );
    }
  });

  tearDownAll(() async {
    try {
      await posterCacheManager.dispose();
      await fullCache.dispose();
      await directory.delete(recursive: true);
    } finally {
      PathProviderPlatform.instance = previousPaths;
    }
  });

  for (final manga in [false, true]) {
    testWidgets(
      'cold ${manga ? 'manga' : 'anime'} artwork stays loading through real image decode',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        final oldFallback = artworkFallbackEnabled.value;
        final oldQuality = highQualityArtwork.value;
        final oldFiles = posterCacheManager.store.fileSystem;
        final gate = _HeldArtworkFiles(oldFiles, heldArtworkFiles);
        posterCacheManager.store.fileSystem = gate;
        artworkFallbackEnabled.value = false;
        highQualityArtwork.value = false;
        imageCache
          ..clear()
          ..clearLiveImages();
        addTearDown(() {
          if (!gate.release.isCompleted) gate.release.complete();
          posterCacheManager.store.fileSystem = oldFiles;
          artworkFallbackEnabled.value = oldFallback;
          highQualityArtwork.value = oldQuality;
          tester.view.reset();
          imageCache
            ..clear()
            ..clearLiveImages();
        });
        final sparse = MultimediaItem(
          title: 'Cold artwork fixture',
          url: 'https://fixture.invalid/${manga ? 'manga' : 'anime'}',
          posterUrl: '',
          contentType: manga
              ? MultimediaContentType.manga
              : MultimediaContentType.anime,
        );
        final state = ValueNotifier<AsyncValue<MultimediaItem?>>(
          const AsyncLoading(),
        );
        addTearDown(state.dispose);
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: ValueListenableBuilder(
                  valueListenable: state,
                  builder: (_, value, _) => DetailsDesktopHero(
                    compact: true,
                    showPoster: true,
                    manga: manga,
                    deferBackdrop: !manga,
                    displayItem: value.asData?.value ?? sparse,
                    details: value.asData?.value,
                    detailsState: value,
                    isMovie: false,
                    itemUrl: sparse.url,
                    onRefresh: () async {},
                  ),
                ),
              ),
            ),
          ),
        );
        final bannerLoading = find.byKey(const ValueKey('details-banner-loading'));
        final posterLoading = find.byKey(const ValueKey('details-poster-loading'));
        void expectLoading() {
          expect(bannerLoading, findsOneWidget);
          expect(posterLoading, findsOneWidget);
          expect(find.byType(ThumbnailErrorPlaceholder), findsNothing);
        }
        expectLoading();
        await tester.pump(const Duration(milliseconds: 16));
        expectLoading();
        expect(find.byType(FallbackPosterImage), findsNothing);
        expect(gate.opened, isEmpty);
        final posterBounds = tester.getRect(find.byKey(_posterKey));

        state.value = AsyncData(sparse.copyWith(posterUrl: _cover, bannerUrl: _banner));
        for (var i = 0; i < 100 && gate.opened.length < 2; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 16));
          expectLoading();
        }
        expect(gate.opened, containsAll(heldArtworkFiles));
        expect(_art(_cover), findsOneWidget);
        expect(_art(_banner), findsOneWidget);
        expect(_raw(_cover), findsNothing);
        expect(_raw(_banner), findsNothing);
        expect(tester.getRect(find.byKey(_posterKey)), posterBounds);
        gate.release.complete();
        await _pumpDecoded(tester, [_banner, _cover]);
        expect(find.byType(ThumbnailErrorPlaceholder), findsNothing);
        expect(bannerLoading, findsNothing);
        expect(posterLoading, findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'settled ${manga ? 'manga' : 'anime'} missing artwork ends loading',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        final oldFallback = artworkFallbackEnabled.value;
        artworkFallbackEnabled.value = false;
        final service = _MissingMangaArtwork();
        addTearDown(() {
          artworkFallbackEnabled.value = oldFallback;
          tester.view.reset();
          if (!service.pending.isCompleted) {
            service.pending.complete((cover: null, banner: null));
          }
        });
        final sparse = MultimediaItem(
          title: 'Missing artwork fixture',
          url: 'https://fixture.invalid/missing-${manga ? 'manga' : 'anime'}',
          posterUrl: '',
          contentType: manga
              ? MultimediaContentType.manga
              : MultimediaContentType.anime,
        );
        final state = ValueNotifier<AsyncValue<MultimediaItem?>>(
          const AsyncLoading(),
        );
        addTearDown(state.dispose);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              artworkFallbackServiceProvider.overrideWithValue(service),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: ValueListenableBuilder(
                  valueListenable: state,
                  builder: (_, value, _) => DetailsDesktopHero(
                    compact: true,
                    showPoster: true,
                    manga: manga,
                    displayItem: sparse,
                    details: value.asData?.value,
                    detailsState: value,
                    isMovie: false,
                    itemUrl: sparse.url,
                    onRefresh: () async {},
                  ),
                ),
              ),
            ),
          ),
        );
        expect(find.byType(ThumbnailErrorPlaceholder), findsNothing);
        expect(service.lookups, 0);
        state.value = AsyncData(sparse);
        await tester.pump();
        if (manga) {
          // The original manga fallback still receives its authorized lookup.
          expect(service.lookups, 2);
          expect(find.byType(ThumbnailErrorPlaceholder), findsNothing);
          service.pending.complete((cover: null, banner: null));
          await tester.pump();
        }
        expect(find.byType(ThumbnailErrorPlaceholder), findsNWidgets(2));
        expect(find.byKey(const ValueKey('details-banner-loading')), findsNothing);
        expect(find.byKey(const ValueKey('details-poster-loading')), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final size in [const Size(390, 844), const Size(1280, 900)]) {
    testWidgets(
      'routed RTL Details preserves artwork leaves at ${size.width}',
      (tester) async {
        final compact = size.width == 390;
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final quality = highQualityArtwork.value;
        final fallback = artworkFallbackEnabled.value;
        highQualityArtwork.value = true;
        artworkFallbackEnabled.value = false;
        imageCache
          ..clear()
          ..clearLiveImages();
        final messenger = tester.binding.defaultBinaryMessenger;
        const secure = MethodChannel(
          'plugins.it_nomads.com/flutter_secure_storage',
        );
        messenger.setMockMethodCallHandler(secure, (_) async => null);
        addTearDown(() {
          highQualityArtwork.value = quality;
          artworkFallbackEnabled.value = fallback;
          imageCache
            ..clear()
            ..clearLiveImages();
          messenger.setMockMethodCallHandler(secure, null);
          debugOnRebuildDirtyWidget = null;
        });

        final source = MultimediaItem(
          url: _route,
          title: _item,
          posterUrl: _cover,
          bannerUrl: _banner,
          logoUrl: _logo,
          fullPosterUrl: _viewer,
          provider: 'Local',
          contentType: MultimediaContentType.anime,
          description: List.filled(
            18,
            'هذه حكاية المسلسل في المدينة.',
          ).join(' '),
          episodes: [
            for (var i = 1; i <= 14; i++)
              Episode(
                name: 'الحلقة $i',
                url: 'episode://hero/$i',
                season: 1,
                episode: i,
              ),
          ],
        );
        final provider = detailsControllerProvider(_route);
        final container = ProviderContainer(
          overrides: [
            provider.overrideWith(() => _Details(source)),
            storageServiceProvider.overrideWithValue(MemoryStorageService()),
            libraryProvider.overrideWith(_Library.new),
            downloadsProvider.overrideWith(_Downloads.new),
            logicalDownloadStoreV2Provider.overrideWithValue(
              InMemoryLogicalDownloadStoreV2(),
            ),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          RepaintBoundary(
            key: _frame,
            child: UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                locale: const Locale('ar'),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                theme: ThemeData.dark(),
                home: Builder(
                  builder: (context) => Scaffold(
                    body: TextButton(
                      onPressed: () => Navigator.of(context).push<void>(
                        MaterialPageRoute<void>(
                          builder: (_) => DetailsScreen(item: source),
                        ),
                      ),
                      child: const Text(_open),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text(_open));
        await _pumpDecoded(tester, [_banner, _cover]);
        final logoHeight = compact ? 70 : 120;
        final initialLogo = await _waitForLogo(tester, _logo, logoHeight);
        final initialImage = initialLogo.image!.clone();
        addTearDown(initialImage.dispose);
        final route = find.byType(DetailsScreen);
        expect(route, findsOneWidget);
        expect(Directionality.of(tester.element(route)), TextDirection.rtl);
        expect(
          tester
              .widget<DetailsDesktopHero>(find.byType(DetailsDesktopHero))
              .compact,
          compact,
        );
        expect(await _decodedColor(tester, _banner), 0x365aa4ff);
        expect(await _decodedColor(tester, _cover), 0xb75c27ff);
        final banner = tester.widget<FallbackPosterImage>(_art(_banner));
        final cover = tester.widget<FallbackPosterImage>(_art(_cover));
        for (final url in [_banner, _cover]) {
          final image = tester.widget<OctoImage>(
            find.descendant(of: _art(url), matching: find.byType(OctoImage)),
          );
          final resized = image.image as ResizeImage;
          final source = resized.imageProvider as CachedNetworkImageProvider;
          expect(source, CachedNetworkImageProvider(url));
          expect(source.cacheManager, same(posterCacheManager));
          expect(source.headers, isNull);
          expect(
            source is QueuedPosterImageProvider,
            defaultTargetPlatform != TargetPlatform.windows,
          );
          if (source is QueuedPosterImageProvider) {
            expect(source.reportProgress, isFalse);
          }
          expect(image.fadeInDuration, const Duration(milliseconds: 120));
          expect(image.fadeOutDuration, Duration.zero);
          expect(image.gaplessPlayback, isTrue);
        }
        final bannerWidth = banner.memCacheWidth;
        final coverWidth = cover.memCacheWidth;
        final before = await _frameHash(tester);

        var routeBuilds = 0;
        var bannerBuilds = 0;
        var coverBuilds = 0;
        var logoBuilds = 0;
        debugOnRebuildDirtyWidget = (element, _) {
          final widget = element.widget;
          if (widget is DetailsScreen) routeBuilds++;
          if (_hasLogo(widget, _logo)) logoBuilds++;
          if (widget is FallbackPosterImage) {
            if (widget.imageUrl == _banner) bannerBuilds++;
            if (widget.imageUrl == _cover) coverBuilds++;
          }
        };
        final library = container.read(libraryProvider.notifier) as _Library;
        for (var i = 0; i < 12; i++) {
          library.refreshOtherTitles();
          await tester.pump();
        }
        debugOnRebuildDirtyWidget = null;
        expect(routeBuilds, 12);
        expect(bannerBuilds, 0); // measured branch expectation
        expect(coverBuilds, 0); // measured branch expectation
        final after = await _frameHash(tester);
        expect(after, before);
        expect(logoBuilds, _stockLogo ? greaterThan(0) : 0);
        final unchangedLogo = await _waitForLogo(tester, _logo, logoHeight);
        expect(unchangedLogo.image!.isCloneOf(initialImage), isTrue);

        final selectionController = container.read(provider.notifier);
        final hero = find.byType(DetailsDesktopHero);
        var heroReplacements = 0;
        var previousHero = tester.widget<DetailsDesktopHero>(hero);
        for (var i = 0; i < 4; i++) {
          selectionController.toggleEpisodeSelection(source.episodes![i ~/ 2]);
          await tester.pumpAndSettle();
          final newHero = tester.widget<DetailsDesktopHero>(hero);
          if (!identical(previousHero, newHero)) heroReplacements++;
          previousHero = newHero;
          expect(
            find.byKey(const ValueKey('batch-download-episodes')),
            i.isEven ? findsOneWidget : findsNothing,
          );
        }
        debugPrint(
          'METRIC selection_hero_replacements=$heroReplacements '
          'at_width=${size.width}',
        );
        const selectionBaseline = bool.fromEnvironment('AW_SELECTION_BASELINE');
        expect(heroReplacements, selectionBaseline ? 4 : 0);
        expect(await _frameHash(tester), before);

        final scroll = find.byKey(_scrollKey);
        final scrollable = find
            .descendant(of: scroll, matching: find.byType(Scrollable))
            .first;
        await tester.drag(scroll, const Offset(0, -200));
        await tester.pumpAndSettle();
        expect(
          tester.state<ScrollableState>(scrollable).position.pixels,
          greaterThan(0),
        );
        tester.state<ScrollableState>(scrollable).position.jumpTo(0);
        await tester.pump(const Duration(milliseconds: 700));
        await tester.pumpAndSettle();
        expect(await _frameHash(tester), before);

        if (compact) {
          // Crossing 1,920 physical pixels opts out of resizing. The raw
          // provider must still support progress, without dropping this frame.
          final image = _logoWidget(_banner);
          final state = tester.state(image);
          final prior = tester.widget<RawImage>(_raw(_banner)).image!.clone();
          addTearDown(prior.dispose);
          tester.view.devicePixelRatio = 5;
          tester.view.physicalSize = size * 5;
          await tester.pump();
          final raw = tester.widget<OctoImage>(image).image;
          expect(raw, isA<CachedNetworkImageProvider>());
          expect(raw, isNot(isA<QueuedPosterImageProvider>()));
          expect(tester.state(image), same(state));
          expect(
            tester.widget<RawImage>(_raw(_banner)).image!.isCloneOf(prior),
            isTrue,
          );
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = size;
          await tester.pump();
          expect(tester.state(image), same(state));
        }

        highQualityArtwork.value = false;
        await tester.pump();
        expect(
          tester.widget<FallbackPosterImage>(_art(_banner)).memCacheWidth,
          isNot(bannerWidth),
        );
        expect(
          tester.widget<FallbackPosterImage>(_art(_cover)).memCacheWidth,
          isNot(coverWidth),
        );
        tester.view.devicePixelRatio = 2;
        tester.view.physicalSize = Size((size.width + 20) * 2, size.height * 2);
        await tester.pump();
        expect(
          tester.widget<FallbackPosterImage>(_art(_banner)).memCacheWidth,
          ((size.width + 20) * 2).clamp(160, 2048),
        );
        expect(
          tester.widget<FallbackPosterImage>(_art(_cover)).memCacheWidth,
          compact ? 240 : 340,
        );

        final controller = container.read(provider.notifier) as _Details;
        controller.publishArtwork(
          source.copyWith(
            bannerUrl: _alternateBanner,
            logoUrl: _revisedLogo,
            fullPosterUrl: _freshViewer,
          ),
        );
        await _pumpDecoded(tester, [_alternateBanner, _cover]);
        final updatedLogo = await _waitForLogo(
          tester,
          _revisedLogo,
          logoHeight * 2,
        );
        expect(updatedLogo.image!.isCloneOf(initialImage), isFalse);
        expect(_logoWidget(_logo), findsNothing);
        expect(_art(_banner), findsNothing);
        expect(await _decodedColor(tester, _alternateBanner), 0x298443ff);
        expect(await _decodedColor(tester, _cover), 0xb75c27ff);
        final updated = await _frameHash(tester);

        await tester.tap(find.byKey(_posterKey));
        await tester.pump(const Duration(milliseconds: 220));
        expect(find.byType(InteractiveViewer), findsOneWidget);
        final viewer = tester.widgetList<OctoImage>(
          find.descendant(
            of: find.byType(InteractiveViewer),
            matching: find.byType(OctoImage),
          ),
        ).toList();
        final providers = <CachedNetworkImageProvider>[];
        for (final image in viewer) {
          expect(
            image.image,
            isA<CachedNetworkImageProvider>(),
            reason: 'full-source, not ResizeImage',
          );
          final source = image.image as CachedNetworkImageProvider;
          providers.add(source);
          expect(source, CachedNetworkImageProvider(source.url));
          expect(source.cacheManager, isNull);
          expect(source.cacheKey, isNull);
          expect(source.headers, isNull);
          expect(
            source is QueuedPosterImageProvider,
            !kIsWeb && defaultTargetPlatform != TargetPlatform.windows,
          );
          if (source is QueuedPosterImageProvider) {
            expect(source.reportProgress, isTrue);
          }
        }
        expect(providers.map((source) => source.url), contains(_freshViewer));
        expect(providers.map((source) => source.url), isNot(contains(_viewer)));
        final primary = viewer.singleWhere(
          (image) =>
              (image.image as CachedNetworkImageProvider).url == _freshViewer,
        );
        expect(primary.fit, BoxFit.contain);
        expect(primary.filterQuality, FilterQuality.high);
        expect(primary.fadeInDuration, const Duration(milliseconds: 500));
        expect(primary.fadeOutDuration, const Duration(seconds: 1));
        expect(primary.gaplessPlayback, isFalse);
        final navigation = tester.state<NavigatorState>(find.byType(Navigator));
        navigation.pop();
        await tester.pumpAndSettle();
        expect(await _frameHash(tester), updated);

        const fallbackTitle = 'اسم جديد عند فشل صورة الشعار';
        controller.publishArtwork(
          source.copyWith(
            title: fallbackTitle,
            bannerUrl: _alternateBanner,
            logoUrl: _badLogo,
          ),
        );
        await _pumpDecoded(tester, [_alternateBanner, _cover]);
        final broken = _logoWidget(_badLogo);
        final title = find.descendant(
          of: broken,
          matching: find.text(fallbackTitle),
        );
        for (var i = 0; i < 60 && title.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        await tester.pumpAndSettle();
        expect(title, findsOneWidget);
        expect(_logoWidget(_revisedLogo), findsNothing);
        expect(
          find.descendant(
            of: broken,
            matching: find.byWidgetPredicate(
              (w) => w is RawImage && w.image != null,
            ),
          ),
          findsNothing,
        );
        final fallbackFrame = await _frameHash(tester);
        debugPrint(
          'art0099 width=${size.width} logo_builds=$logoBuilds '
          'frames=$before,$updated,$fallbackFrame',
        );
        navigation.pop();
        await tester.pumpAndSettle();
        expect(find.text(_open), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant(
        size.width == 390
            ? {TargetPlatform.android, TargetPlatform.iOS}
            : {TargetPlatform.windows},
      ),
    );
  }
  testWidgets(
    'Arabic Details displays only current artwork across quality and fallback changes',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final quality = highQualityArtwork.value;
      final fallback = artworkFallbackEnabled.value;
      final unreachable = malArtworkUnreachable.value;
      highQualityArtwork.value = true;
      artworkFallbackEnabled.value = true;
      malArtworkUnreachable.value = false;
      imageCache
        ..clear()
        ..clearLiveImages();
      final messenger = tester.binding.defaultBinaryMessenger;
      const secure = MethodChannel(
        'plugins.it_nomads.com/flutter_secure_storage',
      );
      messenger.setMockMethodCallHandler(secure, (_) async => null);
      addTearDown(() {
        highQualityArtwork.value = quality;
        artworkFallbackEnabled.value = fallback;
        malArtworkUnreachable.value = unreachable;
        imageCache
          ..clear()
          ..clearLiveImages();
        messenger.setMockMethodCallHandler(secure, null);
      });
      final source = MultimediaItem(
        url: _route,
        title: _item,
        posterUrl: '',
        fullPosterUrl: _viewer,
        syncData: const {'malId': '961033'},
        provider: 'Local',
        contentType: MultimediaContentType.anime,
        episodes: [
          Episode(
            name: 'الحلقة الأولى',
            url: 'episode://hero/first',
            season: 1,
            episode: 1,
          ),
        ],
      );
      final delayed = _DeferredArtwork();
      final provider = detailsControllerProvider(_route);
      final container = ProviderContainer(
        overrides: [
          provider.overrideWith(() => _Details(source)),
          storageServiceProvider.overrideWithValue(MemoryStorageService()),
          libraryProvider.overrideWith(_Library.new),
          downloadsProvider.overrideWith(_Downloads.new),
          logicalDownloadStoreV2Provider.overrideWithValue(
            InMemoryLogicalDownloadStoreV2(),
          ),
          artworkFallbackServiceProvider.overrideWithValue(delayed),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        RepaintBoundary(
          key: _frame,
          child: UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: const Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: ThemeData.dark(),
              home: Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () => Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(
                        builder: (_) => DetailsScreen(item: source),
                      ),
                    ),
                    child: const Text(_open),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text(_open));
      await tester.pumpAndSettle();
      expect(
        Directionality.of(tester.element(find.byType(DetailsScreen))),
        TextDirection.rtl,
      );
      expect(delayed.calls, [_oldId]);
      final coverLeaf = find.descendant(
        of: find.byKey(_posterKey),
        matching: find.byType(FallbackPosterImage),
      );
      final coverOwner = tester.state(coverLeaf);

      final controller = container.read(provider.notifier) as _Details;
      final cover = source.copyWith(
        posterUrl: _cover,
        bannerUrl: _banner,
        syncData: const {'malId': '961034'},
      );
      controller.publishArtwork(cover);
      await _pumpDecoded(tester, [_cover, _banner]);
      expect(tester.state(coverLeaf), same(coverOwner));

      ({String imageUrl, Key key}) imageWidget(String url) {
        final image = tester.widget<OctoImage>(
          find.descendant(of: _art(url), matching: find.byType(OctoImage)),
        );
        final source =
            (image.image as ResizeImage).imageProvider
                as CachedNetworkImageProvider;
        // The URL/retry key lives on the package wrapper in the stock path
        // and directly on OctoImage in the native disk path.
        final key =
            image.key ??
            tester
                .widget<CachedNetworkImage>(
                  find.descendant(
                    of: _art(url),
                    matching: find.byType(CachedNetworkImage),
                  ),
                )
                .key!;
        return (imageUrl: source.url, key: key);
      }

      final posterKeys = HashSet<Key>.identity();
      final bannerKeys = HashSet<Key>.identity();
      final qualityFrames = <String>[];
      final dimensions = <List<int>>[];
      for (var i = 0; i < 7; i++) {
        highQualityArtwork.value = i.isEven;
        await tester.pump();
        // Wait for the actual quality-specific decode, not merely for an old
        // non-null frame kept by the image widget during a quality transition.
        for (var j = 0; j < 100; j++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 16));
          final poster = _raw(_cover);
          final banner = _raw(_banner);
          if (poster.evaluate().length == 1 &&
              banner.evaluate().length == 1 &&
              tester.widget<RawImage>(poster).image!.width ==
                  (i.isEven ? 192 : 160) &&
              tester.widget<RawImage>(banner).image!.width ==
                  (i.isEven ? 512 : 390)) {
            break;
          }
        }
        await tester.pumpAndSettle();
        expect(imageWidget(_cover).imageUrl, _cover);
        expect(imageWidget(_banner).imageUrl, _banner);
        final sizes = [
          tester.widget<RawImage>(_raw(_cover)).image!.width,
          tester.widget<RawImage>(_raw(_banner)).image!.width,
        ];
        expect(sizes, i.isEven ? [192, 512] : [160, 390]);
        dimensions.add(sizes);
        posterKeys.add(imageWidget(_cover).key);
        bannerKeys.add(imageWidget(_banner).key);
        qualityFrames.add(await _frameHash(tester));
      }
      expect(posterKeys.length, _stockArtwork ? 7 : 1);
      expect(bannerKeys.length, _stockArtwork ? 7 : 1);
      expect(delayed.calls, [_oldId]);

      delayed.complete(_oldId, _superseded);
      await tester.pump();
      await _pumpDecoded(tester, [_cover, _banner]);
      final sourceColor = await _decodedColor(tester, _cover);
      expect(
        imageWidget(_cover).imageUrl,
        _stockArtwork ? _superseded : _cover,
      );
      expect(sourceColor, _stockArtwork ? 0xbd2665ff : 0xb75c27ff);
      var staleDecoded = sourceColor == 0xbd2665ff ? 1 : 0;
      final afterOld = await _frameHash(tester);
      if (!_stockArtwork) expect(afterOld, qualityFrames.last);

      // Same mounted leaf but no catalog artwork; disabling fallback while its
      // lookup is pending should not let the result become visible.
      controller.publishArtwork(
        source.copyWith(syncData: const {'malId': '961035'}),
      );
      await tester.pumpAndSettle();
      expect(delayed.calls, [_oldId, _disabledId]);
      artworkFallbackEnabled.value = false;
      await tester.pumpAndSettle();
      final withoutFallback = await _frameHash(tester);
      delayed.complete(_disabledId, _switchedOff);
      await tester.pump();
      if (_stockArtwork) {
        await _pumpDecoded(tester, ['']);
        expect(await _decodedColor(tester, ''), 0x1583bdff);
        staleDecoded++;
      } else {
        await tester.pumpAndSettle();
        expect(_raw(''), findsNothing);
        expect(await _frameHash(tester), withoutFallback);
      }

      // Retained service answer is valid on explicit re-enable, not evicted.
      artworkFallbackEnabled.value = true;
      await _pumpDecoded(tester, ['']);
      expect(imageWidget('').imageUrl, _switchedOff);
      expect(await _decodedColor(tester, ''), 0x1583bdff);
      expect(delayed.calls, [_oldId, _disabledId]);
      final enabled = await _frameHash(tester);
      debugPrint(
        'C27_ARTWORK keys=${posterKeys.length + bannerKeys.length} '
        'staleDecoded=$staleDecoded quality=$dimensions '
        'rgba=$qualityFrames enabled=$enabled',
      );
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      expect(find.text(_open), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
