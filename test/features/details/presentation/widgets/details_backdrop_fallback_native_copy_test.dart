import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_desktop_hero.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:animewitcher/shared/widgets/thumbnail_error_placeholder.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:file/file.dart' as fs;
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart' as cache;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:octo_image/octo_image.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../../../support/arabic_surface_capture.dart';
import '../../../../support/custom_cover_cache_fixture.dart';
import '../../../../support/memory_storage_service.dart';

const _stock = bool.fromEnvironment('STOCK_HERO_FALLBACK_COPY');
const _frame = ValueKey('c40-details-fallback-frame');
const _small = ValueKey('details-hero-poster');

class _HeldDefaultCache extends MeasuredCoverCache {
  _HeldDefaultCache(super.config);
  final gates = <String, Completer<void>>{};
  @override
  Stream<cache.FileResponse> getFileStream(String url, {String? key, Map<String, String>? headers, bool withProgress = false}) => super.getFileStream(url, key: key, headers: headers, withProgress: withProgress).asyncMap((event) async {
    if (event is cache.FileInfo) await gates[url]?.future;
    return event;
  });
}

class _GridFile extends fs.ForwardingFileSystemEntity<fs.File, File> with fs.ForwardingFile {
  _GridFile(this.delegate, this.onRead);
  @override final fs.File delegate;
  final void Function(int) onRead;
  @override fs.FileSystem get fileSystem => delegate.fileSystem;
  @override fs.File wrapFile(File delegate) => _GridFile(fileSystem.file(delegate.path), onRead);
  @override fs.Directory wrapDirectory(Directory delegate) => fileSystem.directory(delegate.path);
  @override fs.Link wrapLink(Link delegate) => fileSystem.link(delegate.path);
  @override Future<Uint8List> readAsBytes() async {
    final bytes = await delegate.readAsBytes(); onRead(bytes.length); return bytes;
  }
}

class _GridReads implements cache.FileSystem {
  _GridReads(this.delegate);
  final cache.FileSystem delegate;
  final opened = <String>[];
  final reads = <String, int>{};
  final bytes = <String, int>{};
  @override Future<fs.File> createFile(String name) async {
    opened.add(name);
    return _GridFile(await delegate.createFile(name), (length) {
      reads.update(name, (value) => value + 1, ifAbsent: () => 1);
      bytes.update(name, (value) => value + length, ifAbsent: () => length);
    });
  }
}

class _MissingArtwork extends ArtworkFallbackService {
  _MissingArtwork() : super(Dio(), MemoryStorageService());
  final pending = Completer<({String? cover, String? banner})>();
  int lookups = 0;
  @override ({String? cover, String? banner})? cachedManga(int? malId, String title) => pending.isCompleted ? (cover: null, banner: null) : null;
  @override Future<({String? cover, String? banner})> mangaArtwork({int? malId, String title = ''}) {
    lookups++;
    return pending.future;
  }
}

Uint8List _bannerJpeg() {
  const width = 960, height = 540;
  final rgba = Uint8List(width * height * 4);
  var state = 61;
  for (var i = 0; i < rgba.length; i += 4) {
    state = (state * 1664525 + 1013904223) & 0xffffffff;
    rgba[i] = state >> 24; rgba[i + 1] = state >> 16; rgba[i + 2] = state >> 8; rgba[i + 3] = 255;
  }
  return img.encodeJpg(img.Image.fromBytes(width: width, height: height, bytes: rgba.buffer, order: img.ChannelOrder.rgba), quality: 93);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform paths;
  late cache.BaseCacheManager originalManager;
  late _HeldDefaultCache defaultFiles;
  late Uint8List gridCover, backdropCover, badGridCover, healthyBanner;
  var network = 0;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('aw-c40-details-fallback-');
    paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = CoverFixturePaths(root.path);
    originalManager = CachedNetworkImageProvider.defaultCacheManager;
    await originalManager.getFileFromCache('c40-initialize');
    await posterCacheManager.getFileFromCache('c40-initialize');
    const name = 'aw_c40_details_default';
    defaultFiles = _HeldDefaultCache(cache.Config(name, repo: cache.JsonCacheInfoRepository(databaseName: name), fileService: cache.HttpFileService(httpClient: MockClient((_) async {
      network++; return http.Response('fixture expected fresh local art', 404);
    }))));
    CachedNetworkImageProvider.defaultCacheManager = defaultFiles;
    gridCover = transparentCoverPng(131);
    backdropCover = transparentCoverPng(132);
    badGridCover = transparentCoverPng(133);
    healthyBanner = _bannerJpeg();
    await loadArabicSurfaceFonts();
  });
  tearDownAll(() async {
    CachedNetworkImageProvider.defaultCacheManager = originalManager;
    try { await defaultFiles.dispose(); await posterCacheManager.dispose(); await originalManager.dispose(); }
    finally { PathProviderPlatform.instance = paths; await root.delete(recursive: true); }
  });

  for (final (platform, full) in const [
    (TargetPlatform.android, false), (TargetPlatform.iOS, false),
    (TargetPlatform.windows, false), (TargetPlatform.android, true),
  ]) {
    testWidgets('C40 actual Details explicit backdrop fallback disk copy ($platform full=$full)', (t) async {
      final tag = '${platform.name}-${full ? 'full' : 'bounded'}';
      final desktop = platform == TargetPlatform.windows;
      final viewport = desktop ? const Size(1280, 800) : const Size(390, 844);
      final dpr = full ? 5.0 : desktop ? 1.0 : 1.5;
      t.view.physicalSize = viewport * dpr;
      t.view.devicePixelRatio = dpr;
      final oldQuality = highQualityArtwork.value, oldLookup = artworkFallbackEnabled.value, oldReach = malArtworkUnreachable.value;
      highQualityArtwork.value = true; artworkFallbackEnabled.value = false; malArtworkUnreachable.value = false;
      final imageCache = PaintingBinding.instance.imageCache;
      imageCache..clear()..clearLiveImages();
      final prefix = 'https://c40-details-fallback.fixture.invalid/$tag';
      final cover = '$prefix/cover.png', bad = '$prefix/bad-cover.png', banner = '$prefix/banner.jpg';
      final corrupt = Uint8List.fromList([1, 2, 3, 4]);
      final names = <String, String>{};
      final beforeNetwork = network;
      final oldGrid = posterCacheManager.store.fileSystem;
      await t.runAsync(() async {
        await defaultFiles.putFile(cover, backdropCover, fileExtension: 'png', maxAge: const Duration(hours: 1));
        await defaultFiles.putFile(bad, corrupt, fileExtension: 'png', maxAge: const Duration(hours: 1));
        for (final (url, encoded, extension) in [(cover, gridCover, 'png'), (bad, badGridCover, 'png'), (banner, healthyBanner, 'jpg')]) {
          await posterCacheManager.putFile(url, encoded, fileExtension: extension, maxAge: const Duration(hours: 1));
          names[url] = (await posterCacheManager.getFileFromCache(url))!.file.path.split(Platform.pathSeparator).last;
        }
      });
      defaultFiles.clearCounters();
      final held = Completer<void>(); defaultFiles.gates[cover] = held;
      final measuredGrid = _GridReads(oldGrid); posterCacheManager.store.fileSystem = measuredGrid;
      final service = _MissingArtwork();
      MultimediaItem item(String id, {String poster = '', String? banner}) => MultimediaItem(title: 'رحلة مصورة $id', url: '$prefix/title/$id', posterUrl: poster, bannerUrl: banner, contentType: MultimediaContentType.manga);
      final sparse = item('first');
      final resolved = item('first', poster: cover);
      // A metadata publication is an edge even when catalogue identity is
      // unchanged. MultimediaItem equality deliberately omits bannerUrl;
      // ValueNotifier must not swallow an artwork-only fixture update.
      final state = ValueNotifier((item: sparse, loading: true, revision: 0));
      final hero = find.byType(DetailsDesktopHero);
      Finder backdrop() => find.descendant(of: hero, matching: find.byWidgetPredicate((w) => w is FallbackPosterImage && w.preferBanner));
      final small = find.byKey(_small);
      Finder leaf(Finder owner, String target) => find.descendant(of: owner, matching: find.byWidgetPredicate((w) => coverFixtureSource(w)?.url == target));
      Finder raw(Finder owner, String target) => find.descendant(of: leaf(owner,target), matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null));
      int? budget(double logical) => artworkDisplayDecodeWidth(paintedWidth: logical, devicePixelRatio: dpr, highQuality: highQualityArtwork.value, sizeHighQualityToDisplay: true);
      int? largeBudget() => budget(viewport.width);
      int? smallBudget() => budget(desktop ? 170 : 120);
      bool nativeFallback() => !_stock && platform != TargetPlatform.windows && largeBudget() != null;
      bool nativeGrid(int? width) => platform != TargetPlatform.windows && width != null;
      (int, int, int) gridCounts(String target) => (measuredGrid.opened.where((name) => name == names[target]).length, measuredGrid.reads[names[target]] ?? 0, measuredGrid.bytes[names[target]] ?? 0);
      String diag() => 'backdrop=${backdrop().evaluate().length} small=${small.evaluate().length} lookup=${service.lookups} default=${defaultFiles.requests.map((r) => r.url).toList()} grid=${measuredGrid.opened}';
      Future<void> waitFor(bool Function() ready, String stage) async {
        for (var attempt = 0; attempt < 250 && !ready(); attempt++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 8)));
          await t.pump();
        }
        expect(ready(), isTrue, reason: '$tag $stage ${diag()}');
      }
      Future<String> paint(String phase) async {
        String? previous; var stable = 0;
        for (var i = 0; i < 100; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 8)));
          await t.pump(const Duration(milliseconds: 16));
          if (t.binding.hasScheduledFrame || t.binding.transientCallbackCount != 0) { previous = null; stable = 0; continue; }
          final hash = await coverFrameHash(t, _frame);
          stable = hash == previous ? stable + 1 : 1; previous = hash;
          if (stable == 3) { debugPrintSynchronously('C40_DETAILS_FRAME $tag $phase $hash'); return hash; }
        }
        fail('$tag $phase full frame not settled; ${diag()}');
      }
      void expectProvider(OctoImage widget, String target, int? width, {required bool fallback, required bool isSmall}) {
        final source = coverFixtureSource(widget)!;
        final manager = fallback ? null : posterCacheManager;
        final original = CachedNetworkImageProvider(target, cacheManager: manager);
        expect(source, original); expect(original, source); expect(source.hashCode, original.hashCode);
        expect(source.cacheManager, same(manager)); expect(source.cacheKey, isNull); expect(source.headers, isNull);
        expect(source.maxWidth, isNull); expect(source.maxHeight, isNull);
        expect(source is QueuedPosterImageProvider, fallback ? nativeFallback() : nativeGrid(width));
        if (source is QueuedPosterImageProvider) expect(source.reportProgress, fallback);
        expect(widget.image is ResizeImage ? (widget.image as ResizeImage).width : null, width);
        expect(widget.fit, BoxFit.cover); expect(widget.alignment, isSmall ? Alignment.center : Alignment.topCenter);
        expect(widget.filterQuality, FilterQuality.medium);
        expect(widget.fadeInDuration, Duration(milliseconds: fallback ? 500 : 120));
        expect(widget.fadeOutDuration, Duration(milliseconds: fallback ? 1000 : 0));
        expect(widget.gaplessPlayback, !fallback);
        expect(widget.placeholderBuilder, isNotNull); expect(widget.progressIndicatorBuilder, isNull);
      }
      Future<String> verify(Finder owner, String target, Uint8List encoded, int? width, String phase, {required bool fallback, required bool isSmall, int sourceWidth = 640}) async {
        final expectedWidth = (width ?? sourceWidth).clamp(0, sourceWidth);
        await waitFor(() => raw(owner,target).evaluate().length == 1 && t.widget<RawImage>(raw(owner,target)).image?.width == expectedWidth, '$phase $target actual decode');
        final widget = t.widget<OctoImage>(leaf(owner,target));
        expectProvider(widget, target, width, fallback: fallback, isSmall: isSmall);
        final source = CachedNetworkImageProvider(target, cacheManager: fallback ? null : posterCacheManager);
        final expected = await ResizeImage.resizeIfNeeded(width, null, source).obtainKey(ImageConfiguration.empty);
        final actual = await widget.image.obtainKey(ImageConfiguration.empty);
        expect(actual, expected); expect(actual.hashCode, expected.hashCode); expect(imageCache.statusForKey(expected).keepAlive, isTrue);
        final frame = t.widget<RawImage>(raw(owner,target)).image!;
        final hash = await verifyCoverRgba(t, frame, encoded, width ?? sourceWidth);
        final rect = t.getRect(raw(owner,target));
        if (isSmall) { expect(rect.width, closeTo(desktop ? 170 : 120, 3)); }
        else { expect(rect.width, closeTo(viewport.width, 1)); }
        if (fallback) {
          final (requests, results, reads, bytes) = defaultFiles.counts(target);
          debugPrintSynchronously('C40_DETAILS_FALLBACK $tag $phase $target budget=$width decoded=${frame.width}x${frame.height} rect=$rect requests=$requests results=$results reads=$reads bytes=$bytes rgba=$hash');
        } else {
          final (opens, reads, bytes) = gridCounts(target);
          debugPrintSynchronously('C40_DETAILS_GRID $tag $phase $target budget=$width decoded=${frame.width}x${frame.height} rect=$rect opens=$opens reads=$reads bytes=$bytes rgba=$hash');
        }
        return hash;
      }
      void expectDefaultCopies(String target, Uint8List bytes, int decodes) {
        final copies = nativeFallback() ? 0 : decodes;
        expect(defaultFiles.counts(target), (decodes, decodes, copies, copies * bytes.length));
      }
      void expectGridCopies(String target, Uint8List bytes, int decodes, int? width) {
        final (opens, reads, actualBytes) = gridCounts(target);
        expect(opens, greaterThanOrEqualTo(decodes));
        final copies = nativeGrid(width) ? 0 : decodes;
        expect(reads, copies); expect(actualBytes, copies * bytes.length);
      }
      try {
        await t.pumpWidget(
          ProviderScope(
            overrides: [artworkFallbackServiceProvider.overrideWithValue(service)],
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              locale: const Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
              builder: (context, child) => RepaintBoundary(
                key: _frame,
                child: MediaQuery(
                  data: MediaQuery.of(context).copyWith(disableAnimations: true),
                  child: child!,
                ),
              ),
              home: Scaffold(
                body: ValueListenableBuilder<({MultimediaItem item, bool loading, int revision})>(
                  valueListenable: state,
                  builder: (_, value, _) {
                    final current = value.item;
                    return DetailsDesktopHero(
                      key: ValueKey(current.url),
                      displayItem: current,
                      details: value.loading ? null : current,
                      detailsState: value.loading
                          ? const AsyncLoading<MultimediaItem?>()
                          : AsyncData<MultimediaItem?>(current),
                      isMovie: false,
                      itemUrl: current.url,
                      manga: true,
                      showPoster: true,
                      compact: !desktop,
                      onRefresh: () async {},
                    );
                  },
                ),
              ),
            ),
          ),
        );
        expect(service.lookups, 0);
        expect(find.byKey(const ValueKey('details-banner-loading')), findsOneWidget);
        expect(find.byKey(const ValueKey('details-poster-loading')), findsOneWidget);
        expect(defaultFiles.requests, isEmpty);
        await paint('metadata-pending');
        state.value = (item: resolved, loading: false, revision: state.value.revision + 1);
        await t.pump();
        await waitFor(() => service.lookups == 1 && raw(small,cover).evaluate().length == 1, 'lookup pending; small real cover ready');
        final smallHash = await verify(small, cover, gridCover, smallBudget(), 'small-first', fallback: false, isSmall: true);
        expectGridCopies(cover, gridCover, 1, smallBudget());
        expect(defaultFiles.counts(cover), (0, 0, 0, 0));
        expect(find.byKey(const ValueKey('details-banner-loading')), findsOneWidget);
        expect(leaf(backdrop(),cover), findsNothing);
        await paint('lookup-pending');
        service.pending.complete((cover: null, banner: null));
        await waitFor(() => (defaultFiles.results[cover] ?? 0) == 1 && leaf(backdrop(),cover).evaluate().length == 1, 'confirmed missing banner held fallback file');
        final width = largeBudget(); expect(width == null, full);
        expect(width, isNot(smallBudget()));
        expectProvider(t.widget<OctoImage>(leaf(backdrop(),cover)), cover, width, fallback: true, isSmall: false);
        expect(raw(backdrop(),cover), findsNothing);
        expect(defaultFiles.counts(cover), (1, 1, 0, 0));
        expect(find.byKey(const ValueKey('details-banner-loading')), findsOneWidget);
        await paint('cover-held');
        held.complete();
        final fallbackHash = await verify(backdrop(), cover, backdropCover, width, 'large-first', fallback: true, isSmall: false);
        expect(fallbackHash, isNot(smallHash));
        expectDefaultCopies(cover, backdropCover, 1);
        await paint('cover-loaded');
        expect(find.byKey(const ValueKey('details-banner-loading')), findsNothing);
        final warm = defaultFiles.counts(cover), gridWarm = gridCounts(cover);

        if (!full) {
          highQualityArtwork.value = false; await t.pump();
          await verify(backdrop(), cover, backdropCover, largeBudget(), 'standard', fallback: true, isSmall: false);
          await verify(small, cover, gridCover, smallBudget(), 'standard-small', fallback: false, isSmall: true);
          expectDefaultCopies(cover, backdropCover, 2); expectGridCopies(cover, gridCover, 2, smallBudget());
          await paint('standard');
          final std = defaultFiles.counts(cover), stdGrid = gridCounts(cover);
          highQualityArtwork.value = true; await t.pump();
          expect(await verify(backdrop(), cover, backdropCover, largeBudget(), 'restored', fallback: true, isSmall: false), fallbackHash);
          expect(await verify(small, cover, gridCover, smallBudget(), 'restored-small', fallback: false, isSmall: true), smallHash);
          expect(defaultFiles.counts(cover), std); expect(gridCounts(cover), stdGrid);
          await paint('restored');
        }
        final previous = defaultFiles.counts(cover), previousGrid = gridCounts(cover);
        final retainedHero = t.element(hero);
        final healthy = item('first', poster: cover, banner: banner);
        expect(healthy, state.value.item, reason: 'Same catalogue identity; the banner-only publication must still reach Details.');
        expect(healthy.bannerUrl, banner);
        state.value = (item: healthy, loading: false, revision: state.value.revision + 1);
        await t.pump();
        expect(t.element(hero), same(retainedHero));
        expect(t.widget<DetailsDesktopHero>(hero).displayItem.bannerUrl, banner);
        expect(t.widget<FallbackPosterImage>(backdrop()).imageUrl, banner);
        await verify(backdrop(), banner, healthyBanner, largeBudget(), 'healthy-replacement', fallback: false, isSmall: false, sourceWidth: 960);
        expect(leaf(backdrop(),cover), findsNothing);
        expect(await verify(small, cover, gridCover, smallBudget(), 'small-unchanged', fallback: false, isSmall: true), smallHash);
        expect(defaultFiles.counts(cover), previous); expect(gridCounts(cover), previousGrid);
        expect(defaultFiles.counts(banner), (0,0,0,0)); expectGridCopies(banner, healthyBanner, 1, largeBudget());
        expect(service.lookups, 1);
        await paint('healthy-replacement');

        // A second title uses the now-confirmed negative banner cache. Its
        // small valid poster and separate corrupt default backdrop must not
        // be confused. An actual terminal decode error shows the stock
        // backdrop error placeholder, not an invented new source.
        final badHold = defaultFiles.gates[bad] = Completer<void>();
        state.value = (item: item('second', poster: bad), loading: false, revision: state.value.revision + 1);
        await t.pump();
        await waitFor(() => (defaultFiles.results[bad] ?? 0) == 1 && leaf(backdrop(),bad).evaluate().length == 1, 'corrupt explicit backdrop held');
        final badLeaf = t.widget<OctoImage>(leaf(backdrop(),bad));
        expectProvider(badLeaf, bad, largeBudget(), fallback: true, isSmall: false);
        var errors = 0, unexpected = 0;
        final stream = badLeaf.image.resolve(createLocalImageConfiguration(t.element(leaf(backdrop(),bad))));
        final listener = ImageStreamListener((info,_) { unexpected++; info.dispose(); }, onError:(Object _, StackTrace? _) { errors++; });
        stream.addListener(listener);
        try {
          badHold.complete();
          await waitFor(() => errors == 1 && find.descendant(of: backdrop(), matching: find.byType(ThumbnailErrorPlaceholder)).evaluate().length == 1, 'actual corrupt fallback error');
        } finally { stream.removeListener(listener); }
        expect(unexpected, 0); expect(raw(backdrop(),bad), findsNothing);
        final error = t.widget<ThumbnailErrorPlaceholder>(find.descendant(of: backdrop(), matching: find.byType(ThumbnailErrorPlaceholder)));
        expect(error.isBackdrop, isTrue);
        expect(error.label, isNotEmpty);
        await verify(small, bad, badGridCover, smallBudget(), 'corrupt-backdrop-valid-small', fallback: false, isSmall: true);
        expectDefaultCopies(bad, corrupt, 1); expectGridCopies(bad, badGridCover, 1, smallBudget());
        expect(service.lookups, 1);
        final (requests, results, reads, bytes) = defaultFiles.counts(bad);
        debugPrintSynchronously('C40_DETAILS_ERROR $tag $bad requests=$requests results=$results reads=$reads bytes=$bytes errors=$errors');
        await paint('terminal-error');
        expect(defaultFiles.counts(cover), previous); expect(gridCounts(cover), previousGrid);
        if (full) { expect(previous, warm); expect(previousGrid, gridWarm); }
        expect(defaultFiles.requests.map((entry) => entry.url).toSet(), {cover,bad});
        expect(defaultFiles.requests.every((entry) => entry.key == null && entry.headers == null && entry.progress), isTrue);
        expect(network, beforeNetwork);
        expect(t.takeException(), isNull);
      } finally {
        if (!service.pending.isCompleted) service.pending.complete((cover:null,banner:null));
        for (final gate in defaultFiles.gates.values) { if (!gate.isCompleted) gate.complete(); }
        defaultFiles.gates.clear();
        await t.pumpWidget(const SizedBox.shrink()); await t.pump();
        state.dispose(); posterCacheManager.store.fileSystem = oldGrid;
        imageCache..clear()..clearLiveImages();
        highQualityArtwork.value = oldQuality; artworkFallbackEnabled.value = oldLookup; malArtworkUnreachable.value = oldReach;
        t.view.reset();
      }
    }, variant: TargetPlatformVariant.only(platform));
  }
}
