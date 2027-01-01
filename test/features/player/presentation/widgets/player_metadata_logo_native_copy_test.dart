import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_metadata_scrim.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart' as cache;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:octo_image/octo_image.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../../../support/arabic_surface_capture.dart';
import '../../../../support/custom_cover_cache_fixture.dart';

const _stock = bool.fromEnvironment('STOCK_PAUSED_LOGO_COPY');
const _frame = ValueKey('paused-logo-fixture-frame');
const _wideWidth = 1600;
const _tallWidth = 700;

class _HeldScrimCache extends MeasuredCoverCache {
  _HeldScrimCache(super.config);
  final gates = <String, Completer<void>>{};

  @override
  Stream<cache.FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) => super.getFileStream(url, key: key, headers: headers, withProgress: withProgress).asyncMap((event) async {
    if (event is cache.FileInfo) await gates[url]?.future;
    return event;
  });
}

Uint8List _logoPng(int width, int height, int seed) {
  final rgba = Uint8List(width * height * 4);
  var state = seed;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      if (x < width ~/ 10 || x >= width * 9 ~/ 10 || y < height ~/ 10 || y >= height * 9 ~/ 10) continue;
      final i = (y * width + x) * 4;
      state = (state * 1664525 + 1013904223) & 0xffffffff;
      rgba[i] = state >> 24;
      rgba[i + 1] = state >> 16;
      rgba[i + 2] = state >> 8;
      rgba[i + 3] = x < width ~/ 2 ? 255 : 64 + (state & 127);
    }
  }
  return img.encodePng(img.Image.fromBytes(width: width, height: height, bytes: rgba.buffer, order: img.ChannelOrder.rgba));
}

typedef _Playback = ({
  MultimediaItem item,
  bool paused,
  bool dialog,
  bool chrome,
  int revision,
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform oldPaths;
  late cache.BaseCacheManager originalManager;
  late _HeldScrimCache manager;
  late Uint8List wide, tall;
  var network = 0;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('aw-c41-paused-logo-');
    oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = CoverFixturePaths(directory.path);
    originalManager = CachedNetworkImageProvider.defaultCacheManager;
    await originalManager.getFileFromCache('c41-init');
    const name = 'aw_c41_paused_logo';
    manager = _HeldScrimCache(cache.Config(name, repo: cache.JsonCacheInfoRepository(databaseName: name), fileService: cache.HttpFileService(httpClient: MockClient((_) async {
      network++;
      return http.Response('fixture expected fresh local image', 404);
    }))));
    CachedNetworkImageProvider.defaultCacheManager = manager;
    wide = _logoPng(_wideWidth, 560, 181);
    tall = _logoPng(_tallWidth, 1400, 182);
    await loadArabicSurfaceFonts();
  });
  tearDownAll(() async {
    CachedNetworkImageProvider.defaultCacheManager = originalManager;
    try { await manager.dispose(); await originalManager.dispose(); }
    finally { PathProviderPlatform.instance = oldPaths; await directory.delete(recursive: true); }
  });

  for (final (platform, tv, full) in const [
    (TargetPlatform.android, true, false),
    (TargetPlatform.macOS, false, false),
    (TargetPlatform.windows, false, false),
    (TargetPlatform.android, true, true),
  ]) {
    testWidgets('C41 actual paused player heading logo copies ($platform tv=$tv full=$full)', (t) async {
      final tag = '${platform.name}-${tv ? 'tv' : 'desktop'}-${full ? 'full' : 'bounded'}';
      const viewport = Size(1280, 720);
      const dpr = 1.5;
      t.view.physicalSize = viewport * dpr;
      t.view.devicePixelRatio = dpr;
      final oldQuality = highQualityArtwork.value;
      highQualityArtwork.value = full;
      final imageCache = PaintingBinding.instance.imageCache;
      imageCache..clear()..clearLiveImages();
      final origin = 'https://c41-paused-logo.fixture.invalid/$tag';
      final primary = '$origin/wide.png', replacement = '$origin/tall.png', broken = '$origin/corrupt.png';
      final corrupt = Uint8List.fromList([1, 2, 3, 4]);
      final art = <String, Uint8List>{ primary: wide, replacement: tall, broken: corrupt };
      final beforeNetwork = network;
      await t.runAsync(() async {
        for (final entry in art.entries) {
          await manager.putFile(entry.key, entry.value, fileExtension: 'png', maxAge: const Duration(hours: 1));
        }
      });
      manager.clearCounters();
      final initialGate = manager.gates[primary] = Completer<void>();
      const title = 'رحلة في المحيط';
      const plainTitle = 'مدينة جديدة';
      final first = MultimediaItem(
        title: title, url: '$origin/movie', posterUrl: '', logoUrl: primary,
        description: 'قصة رحلة بعيدة عبر البحر والجبال', year: 2024, score: 8.4,
        tags: const ['مغامرات', 'خيال'], contentType: MultimediaContentType.movie,
      );
      final plain = MultimediaItem(title: plainTitle, url: '$origin/next-movie', posterUrl: '', contentType: MultimediaContentType.movie);
      final playback = ValueNotifier<_Playback>((item: first, paused: false, dialog: false, chrome: false, revision: 0));
      var hides = 0, videoTaps = 0;
      final scrim = find.byType(PlayerMetadataScrim);
      Finder leaf(String url) => find.descendant(of: scrim, matching: find.byWidgetPredicate((widget) => coverFixtureSource(widget)?.url == url));
      Finder raw(String url) => find.descendant(of: leaf(url), matching: find.byWidgetPredicate((widget) => widget is RawImage && widget.image != null));
      Finder logoTitle(String text) => find.descendant(of: scrim, matching: find.text(text));
      Finder opacityFinder() => find.descendant(
        of: scrim,
        matching: find.byWidgetPredicate((w) => w is Opacity && w.child is Transform),
      );
      double opacity() => t.widget<Opacity>(opacityFinder()).opacity;
      double slide() => (t.widget<Opacity>(opacityFinder()).child as Transform).transform.storage[13];
      int? budget() => highQualityArtwork.value ? null : artworkDisplayDecodeWidth(paintedWidth: 400, devicePixelRatio: dpr, highQuality: false);
      bool native(int? width) => !_stock && platform != TargetPlatform.windows && width != null;
      int sourceWidth(String url) => url == primary ? _wideWidth : _tallWidth;
      final panelWidth = (viewport.width * (tv ? .50 : .44)).clamp(352.0, 660.0);
      final expectedHeadingWidth = panelWidth - math.min(panelWidth * .12, tv ? 48.0 : 28.0) - math.max(panelWidth * .20, 16);
      final expectedHeadingHeight = tv ? 120.0 : 100.0;

      // Artwork metadata is intentionally outside MultimediaItem equality;
      // use a revision for every fixture publication, retaining the scrim.
      void publish({MultimediaItem? item, bool? paused, bool? dialog, bool? chrome}) {
        final previous = playback.value;
        playback.value = (
          item: item ?? previous.item,
          paused: paused ?? previous.paused,
          dialog: dialog ?? previous.dialog,
          chrome: chrome ?? previous.chrome,
          revision: previous.revision + 1,
        );
      }
      String diag() => 'scrim=${scrim.evaluate().length} opacity=${opacityFinder().evaluate().length} requested=${manager.requests.map((r) => r.url).toList()} results=${manager.results}';
      Future<void> waitFor(bool Function() ready, String phase) async {
        for (var i = 0; i < 260 && !ready(); i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 8)));
          await t.pump();
        }
        expect(ready(), isTrue, reason: '$tag $phase $diag()');
      }
      Future<String> paint(String phase, {bool sampled = false}) async {
        if (sampled) {
          final hash = await coverFrameHash(t, _frame);
          debugPrintSynchronously('C41_PAUSED_FRAME $tag $phase $hash');
          return hash;
        }
        String? previous;
        var stable = 0;
        for (var i = 0; i < 100; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 8)));
          await t.pump(const Duration(milliseconds: 16));
          if (t.binding.hasScheduledFrame || t.binding.transientCallbackCount != 0) { previous = null; stable = 0; continue; }
          final hash = await coverFrameHash(t, _frame);
          stable = hash == previous ? stable + 1 : 1; previous = hash;
          if (stable == 3) { debugPrintSynchronously('C41_PAUSED_FRAME $tag $phase $hash'); return hash; }
        }
        fail('$tag $phase full frame not settled: ${diag()}');
      }
      void expectProvider(String target, int? width) {
        final widget = t.widget<OctoImage>(leaf(target));
        final source = coverFixtureSource(widget)!;
        final stock = CachedNetworkImageProvider(target);
        expect(source, stock); expect(stock, source); expect(source.hashCode, stock.hashCode);
        expect(source.cacheManager, isNull); expect(source.cacheKey, isNull); expect(source.headers, isNull);
        expect(source.maxWidth, isNull); expect(source.maxHeight, isNull);
        expect(source is QueuedPosterImageProvider, native(width));
        if (source is QueuedPosterImageProvider) expect(source.reportProgress, isTrue);
        expect(widget.image is ResizeImage ? (widget.image as ResizeImage).width : null, width);
        expect(widget.height, expectedHeadingHeight);
        expect(widget.fit, BoxFit.contain); expect(widget.alignment, Alignment.centerLeft);
        expect(widget.filterQuality, FilterQuality.low);
        expect(widget.fadeInDuration, const Duration(milliseconds: 500)); expect(widget.fadeOutDuration, const Duration(milliseconds: 1000));
        expect(widget.fadeInCurve, Curves.easeIn); expect(widget.fadeOutCurve, Curves.easeOut);
        expect(widget.gaplessPlayback, isFalse);
        expect(widget.placeholderBuilder, isNotNull); expect(widget.progressIndicatorBuilder, isNull);
      }
      Future<String> verify(String target, String phase) async {
        final width = budget();
        final originalWidth = sourceWidth(target);
        final expectedWidth = math.min(width ?? originalWidth, originalWidth);
        await waitFor(() => raw(target).evaluate().length == 1 && t.widget<RawImage>(raw(target)).image?.width == expectedWidth, '$phase actual decoded logo');
        expectProvider(target, width);
        final actual = await t.widget<OctoImage>(leaf(target)).image.obtainKey(ImageConfiguration.empty);
        final expected = await ResizeImage.resizeIfNeeded(width, null, CachedNetworkImageProvider(target)).obtainKey(ImageConfiguration.empty);
        expect(actual, expected); expect(actual.hashCode, expected.hashCode); expect(imageCache.statusForKey(expected).keepAlive, isTrue);
        final image = t.widget<RawImage>(raw(target)).image!;
        final hash = await verifyCoverRgba(t, image, art[target]!, width ?? originalWidth);
        final rect = t.getRect(raw(target));
        expect(rect.width, closeTo(expectedHeadingWidth, .1));
        expect(rect.height, closeTo(expectedHeadingHeight, .1));
        expect(t.widget<RawImage>(raw(target)).fit, BoxFit.contain);
        expect(t.widget<RawImage>(raw(target)).alignment, Alignment.centerLeft);
        final (requests, results, reads, bytes) = manager.counts(target);
        debugPrintSynchronously('C41_PAUSED_COPY $tag $phase $target budget=$width decoded=${image.width}x${image.height} rect=$rect requests=$requests results=$results reads=$reads bytes=$bytes rgba=$hash');
        return hash;
      }
      void delta(String target, (int, int, int, int) before, int? width) {
        final copies = native(width) ? 0 : 1;
        final now = manager.counts(target);
        expect((now.$1-before.$1, now.$2-before.$2, now.$3-before.$3, now.$4-before.$4), (1,1,copies,copies*art[target]!.length));
      }
      void hidden() {
        expect(opacityFinder(), findsNothing);
        for (final url in art.keys) expect(leaf(url), findsNothing);
        expect(logoTitle(title), findsNothing); expect(logoTitle(plainTitle), findsNothing);
      }
      Future<void> beforeDeadline() async {
        await t.pump(const Duration(milliseconds: 7999));
        hidden();
      }
      Future<void> expire() async {
        await t.pump(const Duration(milliseconds: 1));
        await t.pump();
        expect(opacityFinder(), findsOneWidget);
      }
      Future<void> finishShow() async {
        await t.pumpAndSettle();
        expect(opacity(), 1); expect(slide(), 0);
      }
      ui.Image? retained;
      try {
        await t.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: const Locale('ar'),
            theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (_, child) => RepaintBoundary(key: _frame, child: child!),
            home: Scaffold(
              body: Stack(
                children: [
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => videoTaps++,
                      child: const DecoratedBox(
                        decoration: BoxDecoration(gradient: LinearGradient(colors: [Color(0xffd5b980), Color(0xff1a4164), Color(0xffce7654)])),
                      ),
                    ),
                  ),
                  ValueListenableBuilder<_Playback>(
                    valueListenable: playback,
                    builder: (_, input, _) => PlayerMetadataScrim(
                      item: input.item,
                      isPaused: input.paused,
                      isDialogOpen: input.dialog,
                      controlsVisible: input.chrome,
                      isTv: tv,
                      onHidePlayerUI: () => hides++,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        final originalState = t.state<PlayerMetadataScrimState>(scrim);
        await t.pump(const Duration(seconds: 9));
        hidden(); expect(manager.requests, isEmpty); expect(hides, 0);
        await paint('playing');
        // An open dialog is ineligible even after eight seconds of pause.
        publish(paused: true, dialog: true); await t.pump();
        await t.pump(const Duration(seconds: 9));
        hidden(); expect(manager.requests, isEmpty);
        publish(dialog: false); await t.pump();
        await beforeDeadline();
        expect(manager.requests, isEmpty); expect(hides, 0);
        await expire();
        await waitFor(() => (manager.results[primary] ?? 0) == 1 && leaf(primary).evaluate().length == 1, 'held logo file at 8s');
        expect(hides, 1); expectProvider(primary, budget());
        expect(logoTitle(title), findsOneWidget); expect(raw(primary), findsNothing);
        expect(manager.counts(primary), (1,1,0,0));
        await t.pump(const Duration(milliseconds: 100));
        expect(opacity(), inExclusiveRange(0.0, 1.0));
        expect(slide(), inExclusiveRange(0.0, 20.0));
        await paint('first-show-100ms', sampled: true);
        await finishShow();
        expect(raw(primary), findsNothing); expect(logoTitle(title), findsOneWidget);
        expect(manager.counts(primary), (1,1,0,0));
        await paint('held-title');
        initialGate.complete();
        final firstBudget = budget();
        expect(firstBudget == null, full);
        final firstHash = await verify(primary, 'cold');
        delta(primary, (0,0,0,0), firstBudget);
        final firstBacking = t.widget<RawImage>(raw(primary)).image!.clone();
        retained = firstBacking;
        await paint('logo-loaded');
        expect(logoTitle(title), findsNothing);
        await t.tapAt(t.getCenter(raw(primary)));
        expect(videoTaps, 1, reason: 'Metadata remains pointer-transparent over video.');

        final warm = manager.counts(primary);
        publish(paused: false); await t.pump(); await t.pump();
        await t.pump(const Duration(milliseconds: 120));
        expect(opacity(), inExclusiveRange(0.0, 1.0));
        expect(leaf(primary), findsOneWidget);
        await paint('resume-120ms', sampled: true);
        await t.pumpAndSettle();
        hidden(); expect(manager.counts(primary), warm);
        await paint('resumed');
        publish(paused: true); await t.pump();
        await beforeDeadline(); expect(manager.counts(primary), warm);
        await expire();
        expect(await verify(primary, 'warm-repause'), firstHash);
        await finishShow();
        expect(t.widget<RawImage>(raw(primary)).image!.isCloneOf(firstBacking), isTrue);
        expect(manager.counts(primary), warm); expect(hides, 2);
        await paint('warm-repause');

        // Exercise both quality policies without changing logo content.
        highQualityArtwork.value = !full; await t.pump();
        final secondBudget = budget();
        expect(secondBudget, isNot(firstBudget));
        await verify(primary, 'quality-other');
        delta(primary, warm, secondBudget);
        await paint('quality-other');
        final twoKeys = manager.counts(primary);
        highQualityArtwork.value = full; await t.pump();
        expect(await verify(primary, 'quality-restored'), firstHash);
        expect(t.widget<RawImage>(raw(primary)).image!.isCloneOf(firstBacking), isTrue);
        expect(manager.counts(primary), twoKeys);
        await paint('quality-restored');

        // A logo-only metadata publication for this same video does not
        // reset the 8s timer or mount a new scrim. It must change the source.
        final replacementGate = manager.gates[replacement] = Completer<void>();
        final next = first.copyWith(logoUrl: replacement);
        expect(next, first, reason: 'Same catalogue identity; revision carries artwork-only change.');
        publish(item: next); await t.pump();
        expect(t.state(scrim), same(originalState));
        expect(t.widget<PlayerMetadataScrim>(scrim).item!.logoUrl, replacement);
        expect(opacity(), 1); expect(hides, 2);
        await waitFor(() => (manager.results[replacement] ?? 0) == 1 && leaf(replacement).evaluate().length == 1, 'replacement held');
        expectProvider(replacement, budget());
        expect(leaf(primary), findsNothing); expect(raw(replacement), findsNothing);
        expect(logoTitle(title), findsOneWidget);
        expect(manager.counts(replacement), (1,1,0,0));
        await paint('replacement-held');
        replacementGate.complete();
        await verify(replacement, 'replacement');
        delta(replacement, (0,0,0,0), budget());
        await paint('replacement');
        final replacementCounts = manager.counts(replacement);
        expect(logoTitle(title), findsNothing);

        final badGate = manager.gates[broken] = Completer<void>();
        publish(item: next.copyWith(logoUrl: broken)); await t.pump();
        expect(t.widget<PlayerMetadataScrim>(scrim).item!.logoUrl, broken);
        await waitFor(() => (manager.results[broken] ?? 0) == 1 && leaf(broken).evaluate().length == 1, 'corrupt held');
        expectProvider(broken, budget());
        expect(leaf(replacement), findsNothing);
        expect(raw(broken), findsNothing); expect(logoTitle(title), findsOneWidget);
        final badWidget = t.widget<OctoImage>(leaf(broken));
        final stream = badWidget.image.resolve(createLocalImageConfiguration(t.element(leaf(broken))));
        var errors = 0, unexpected = 0;
        final listener = ImageStreamListener((info, _) { unexpected++; info.dispose(); }, onError: (Object _, StackTrace? _) { errors++; });
        stream.addListener(listener);
        try {
          badGate.complete();
          await waitFor(() => errors == 1, 'actual corrupt decoder error');
        } finally { stream.removeListener(listener); }
        expect(unexpected, 0); expect(raw(broken), findsNothing);
        expect(logoTitle(title), findsOneWidget);
        delta(broken, (0,0,0,0), budget());
        final (requests, results, reads, bytes) = manager.counts(broken);
        debugPrintSynchronously('C41_PAUSED_ERROR $tag requests=$requests results=$results reads=$reads bytes=$bytes errors=$errors');
        await paint('corrupt-title');

        // A genuinely different movie retires the old logo immediately and
        // gets the unchanged inactivity deadline, with a plain text title.
        final finalCounts = { for (final url in art.keys) url: manager.counts(url) };
        publish(item: plain); await t.pump();
        expect(t.state(scrim), same(originalState)); hidden();
        await beforeDeadline();
        for (final entry in finalCounts.entries) { expect(manager.counts(entry.key), entry.value); }
        await expire(); await finishShow();
        expect(logoTitle(plainTitle), findsOneWidget); expect(logoTitle(title), findsNothing);
        for (final url in art.keys) expect(leaf(url), findsNothing);
        await paint('new-title');
        expect(hides, 3);
        expect(manager.counts(primary), twoKeys);
        expect(manager.counts(replacement), replacementCounts);
        for (final entry in finalCounts.entries) { expect(manager.counts(entry.key), entry.value); }
        expect(manager.requests.every((r) => r.key == null && r.headers == null && r.progress), isTrue);
        expect(manager.requests.map((r) => r.url).toSet(), {primary, replacement, broken});
        expect(network, beforeNetwork); expect(t.takeException(), isNull);
        debugPrintSynchronously('C41_PAUSED_LIFECYCLE $tag hides=$hides videoTaps=$videoTaps retainedScrim=true http=${network-beforeNetwork}');
      } finally {
        for (final gate in manager.gates.values) { if (!gate.isCompleted) gate.complete(); }
        manager.gates.clear(); retained?.dispose();
        await t.pumpWidget(const SizedBox.shrink()); await t.pump();
        playback.dispose(); highQualityArtwork.value = oldQuality;
        imageCache..clear()..clearLiveImages(); t.view.reset();
      }
    }, variant: TargetPlatformVariant.only(platform));
  }
}
