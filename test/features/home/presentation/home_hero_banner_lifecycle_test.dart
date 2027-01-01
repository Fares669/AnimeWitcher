import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/home/presentation/home_screen.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_hero_carousel.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/search/data/mal_rankings.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/cards_wrapper.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint, describeIdentity;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../support/memory_storage_service.dart';

const _banners = [
  'https://home-hero.fixture.invalid/a.png',
  'https://home-hero.fixture.invalid/b.png',
  'https://home-hero.fixture.invalid/c.png',
];
const _titles = ['مدينة الورد', 'رحلة الغد', 'ليلة هادئة'];
const _boundary = ValueKey('home-hero-banner-frame');

final class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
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

final class _Source extends AnimeWitcherNativeProvider {
  _Source(MemoryStorageService storage)
    : super(
        Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) =>
                  handler.reject(DioException(requestOptions: options)),
            ),
          ),
        SettingsRepository(storage),
      );

  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async => {
    'Trending': [
      for (var i = 0; i < _banners.length; i++)
        MultimediaItem(
          title: _titles[i],
          url: 'https://animewitcher.com/watch/fixture-$i',
          posterUrl: '',
          bannerUrl: _banners[i],
          provider: packageName,
        ),
    ],
  };

  @override
  Future<MangaLatestChapterPage> getLatestMangaPage({
    int offset = 0,
    int limit = 30,
  }) async =>
      const MangaLatestChapterPage(items: [], nextOffset: 0, hasMore: false);

  @override
  Future<ProviderNewsPage> getHomeNewsPage({
    int offset = 0,
    int limit = 10,
  }) async => const ProviderNewsPage(items: [], nextOffset: 0, hasMore: false);
}

Future<Uint8List> _png(Color color) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)..drawColor(color, BlendMode.src);
  final paint = ui.Paint()..color = const Color(0xff9e8fa2);
  canvas.drawRect(const Rect.fromLTWH(250, 81, 900, 350), paint);
  paint.color = const Color(0xff4e7b6b);
  canvas.drawCircle(const Offset(1000, 810), 260, paint);
  final picture = recorder.endRecording();
  final image = picture.toImageSync(1920, 1080);
  picture.dispose();
  try {
    final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    image.dispose();
  }
}

Finder _raw(String url) => find.descendant(
  of: find.byWidgetPredicate(
    (widget) => widget is FallbackPosterImage && widget.imageUrl == url,
  ),
  matching: find.byWidgetPredicate(
    (widget) => widget is RawImage && widget.image != null,
  ),
);

Future<void> _readImages(WidgetTester tester, List<int> indices) async {
  for (var retry = 0; retry < 100; retry++) {
    if (indices.every(
      (index) => _raw(_banners[index]).evaluate().length == 1,
    )) {
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
  }
  fail('expected the bundled banners to decode: $indices');
}

Future<String> _frameHash(WidgetTester tester, {Finder? boundaryFinder}) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    boundaryFinder ?? find.byKey(_boundary),
  );
  return (await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1.5);
    try {
      final data = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return sha256
          .convert(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          )
          .toString();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform originalPaths;

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('aw-home-hero-');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    final font = FontLoader('Readex Pro')
      ..addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-Regular.ttf'),
      );
    await font.load();
    const colors = [Color(0xffbd563a), Color(0xff3f529f), Color(0xffd19f46)];
    for (var i = 0; i < _banners.length; i++) {
      await posterCacheManager.putFile(
        _banners[i],
        await _png(colors[i]),
        fileExtension: 'png',
        maxAge: const Duration(hours: 1),
      );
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

  testWidgets(
    'Arabic Home retains only the visible banner states through transitions',
    (tester) async {
      tester.view.physicalSize = const Size(585, 870);
      tester.view.devicePixelRatio = 1.5;
      final oldVisibility =
          VisibilityDetectorController.instance.updateInterval;
      final oldQuality = highQualityArtwork.value;
      final oldFallback = artworkFallbackEnabled.value;
      VisibilityDetectorController.instance.updateInterval = Duration.zero;
      highQualityArtwork.value = true;
      artworkFallbackEnabled.value = false;
      imageCache
        ..clear()
        ..clearLiveImages();
      addTearDown(() {
        tester.view.reset();
        VisibilityDetectorController.instance.notifyNow();
        VisibilityDetectorController.instance.updateInterval = oldVisibility;
        highQualityArtwork.value = oldQuality;
        artworkFallbackEnabled.value = oldFallback;
        imageCache
          ..clear()
          ..clearLiveImages();
      });
      final storage = MemoryStorageService();
      final source = _Source(storage);
      final navigated = <String>[];
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, _) => const HomeScreen()),
          GoRoute(
            path: '/details',
            builder: (_, state) {
              final item = (state.extra! as DetailsRouteExtra).item;
              navigated.add(item.title);
              return Scaffold(body: Text('تفاصيل ${item.title}'));
            },
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            extensionManagerProvider.overrideWithValue([source]),
            activeProviderProvider.overrideWithValue(source),
            mangaHasOwnTabProvider.overrideWithValue(false),
            continueWatchingProvider.overrideWith(_History.new),
            animeWitcherAccountControllerProvider.overrideWith(_SignedOut.new),
            deviceProfileProvider.overrideWith(
              (_) async => const DeviceProfile(),
            ),
            homeMalRankingPageProvider.overrideWith(
              (_, _) async => const ProviderMediaPage(
                items: [],
                nextOffset: 0,
                hasMore: false,
              ),
            ),
          ],
          child: MaterialApp.router(
            routerConfig: router,
            locale: const Locale('ar'),
            theme: ThemeData(fontFamily: 'Readex Pro'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (_, child) =>
                RepaintBoundary(key: _boundary, child: child),
          ),
        ),
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      });

      final hero = find.byType(HomeHeroCarousel);
      final posters = find.descendant(
        of: hero,
        matching: find.byType(FallbackPosterImage),
      );
      final seen = Set<State<FallbackPosterImage>>.identity();
      final seenRenders = Set<RenderImage>.identity();
      final frames = <String, String>{};
      const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0094_BASELINE');
      var settledSlideRemounts = 0;
      State<CardsWrapper> outerSlide(int index) {
        final banner = tester.element(_raw(_banners[index]));
        State<CardsWrapper>? slide;
        banner.visitAncestorElements((element) {
          if (element is StatefulElement && element.widget is CardsWrapper) {
            slide = element.state as State<CardsWrapper>;
            return false;
          }
          return true;
        });
        return slide!;
      }

      Future<void> sample(String phase, List<int> order, int width) async {
        expect(
          tester
              .widgetList<FallbackPosterImage>(posters)
              .map((poster) => poster.imageUrl),
          order.map((index) => _banners[index]),
        );
        seen.addAll(tester.stateList<State<FallbackPosterImage>>(posters));
        expect(seen.where((state) => state.mounted), hasLength(order.length));
        for (final index in order) {
          final decoded = _raw(_banners[index]);
          seenRenders.add(tester.renderObject<RenderImage>(decoded));
          final raw = tester.widget<RawImage>(decoded).image!;
          expect(raw.width, width);
          expect(raw.height, (width * 1080 / 1920).round());
        }
        frames[phase] = await _frameHash(tester);
      }

      Future<void> phaseMove({
        required bool forward,
        required int from,
        required int to,
        required String label,
      }) async {
        await tester.fling(hero, Offset(forward ? -220 : 220, 0), 1000);
        await tester.pump();
        await _readImages(tester, [from, to]);
        final entering = outerSlide(to);
        await sample('$label-first', [from, to], 768);
        await tester.pump(const Duration(milliseconds: 176));
        await sample('$label-crossfade', [from, to], 768);
        expect(outerSlide(to), same(entering));
        await tester.pump(const Duration(milliseconds: 256));
        await tester.pump();
        await sample('$label-settled', [to], 768);
        final replaced = !identical(outerSlide(to), entering);
        if (replaced) settledSlideRemounts++;
        expect(replaced, baseline);
        expect(entering.mounted, !baseline);
      }

      await tester.pump();
      await _readImages(tester, [0]);
      await tester.pump(const Duration(milliseconds: 160));
      expect(Directionality.of(tester.element(hero)), TextDirection.rtl);
      expect(find.text(_titles[0]), findsOneWidget);
      await sample('cold-start', [0], 768);
      expect(seen, hasLength(1));
      await phaseMove(forward: true, from: 0, to: 1, label: 'cold-next');
      expect(seen, hasLength(2));
      expect(find.text(_titles[1]), findsOneWidget);
      await phaseMove(forward: false, from: 1, to: 0, label: 'warm-previous');
      expect(seen, hasLength(3));
      expect(find.text(_titles[0]), findsOneWidget);
      expect(imageCache.currentSize, 2);

      await tester.tap(find.text(_titles[0]));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 360));
      expect(navigated, [_titles[0]]);
      expect(find.text('تفاصيل ${_titles[0]}'), findsOneWidget);
      router.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 360));
      await sample('route-return', [0], 768);
      expect(seen, hasLength(3));
      expect(imageCache.currentSize, 2);

      highQualityArtwork.value = false;
      await tester.pump();
      // The quality switch changes the existing state’s provider width.
      for (var i = 0; i < 100; i++) {
        final images = tester.widgetList<RawImage>(_raw(_banners[0]));
        if (images.any((raw) => raw.image?.width == 585)) break;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 160));
      await sample('standard-quality', [0], 585);
      expect(seen, hasLength(3));
      expect(imageCache.currentSize, 3);
      expect(seenRenders, hasLength(4));
      expect(frames['cold-next-crossfade'], isNot(frames['cold-next-settled']));
      expect(frames['cold-start'], isNot(frames['cold-next-settled']));
      expect(frames['route-return'], frames['warm-previous-settled']);
      debugPrint('ARTWORK_0094_SETTLE_REMOUNTS $settledSlideRemounts');
      for (final (phase, hash) in frames.entries.map(
        (entry) => (entry.key, entry.value),
      )) {
        debugPrint('ARTWORK_0094_RGBA $phase $hash');
      }
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'counts Hero parallax work across a ten-second Arabic scroll trace',
    (tester) async {
      // Use the bundled banner from setUpAll, fully decoded before counting.
      // One slide isolates parallax from the five-second autoplay transition.
      final scroll = ScrollController();
      final visibility = VisibilityDetectorController.instance;
      final oldVisibility = visibility.updateInterval;
      final oldQuality = highQualityArtwork.value;
      final oldFallback = artworkFallbackEnabled.value;
      visibility.updateInterval = Duration.zero;
      artworkFallbackEnabled.value = false;
      highQualityArtwork.value = false;
      tester.view.physicalSize = const Size(1200, 720);
      tester.view.devicePixelRatio = 1;
      imageCache
        ..clear()
        ..clearLiveImages();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        scroll.dispose();
        visibility.notifyNow();
        visibility.updateInterval = oldVisibility;
        highQualityArtwork.value = oldQuality;
        artworkFallbackEnabled.value = oldFallback;
        tester.view.reset();
        imageCache
          ..clear()
          ..clearLiveImages();
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            deviceProfileProvider.overrideWith(
              (_) async => const DeviceProfile(isDesktopOS: true),
            ),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (_, child) =>
                RepaintBoundary(key: _boundary, child: child),
            home: Scaffold(
              body: CustomScrollView(
                controller: scroll,
                slivers: [
                  SliverToBoxAdapter(
                    child: HomeHeroCarousel(
                      scrollController: scroll,
                      movies: [
                        MultimediaItem(
                          title: _titles[0],
                          url: 'https://fixture.invalid/hero-scroll',
                          posterUrl: '',
                          bannerUrl: _banners[0],
                          description: 'رحلة طويلة تبدأ من المدينة إلى الجبل.',
                          tags: const ['مغامرات', 'خيال'],
                        ),
                      ],
                    ),
                  ),
                  const SliverToBoxAdapter(child: SizedBox(height: 1500)),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await _readImages(tester, [0]);
      // Let both the decoded frame and OctoImage's image transition settle
      // before recording the stable starting state.
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      final artwork = find.byType(FallbackPosterImage);
      final clip = find.ancestor(of: artwork, matching: find.byType(ClipRect));
      final clipElement = tester.element(clip.first);
      final clipRender = tester.renderObject<RenderClipRect>(clip.first);
      final frameStack = clipRender.child! as RenderStack;
      final stackIdentity = describeIdentity(frameStack);
      final warmImage = tester.renderObject<RenderImage>(_raw(_banners[0]));
      final decodedSize = Size(
        warmImage.image!.width.toDouble(),
        warmImage.image!.height.toDouble(),
      );
      // Capture the existing slide repaint boundary as well as the complete
      // viewport. On desktop the latter includes an automatic scrollbar with
      // a delayed fade-out, unrelated to the Hero's scroll treatment.
      final heroBoundary = find
          .ancestor(of: clip.first, matching: find.byType(RepaintBoundary))
          .first;
      final caption = find.text(_titles[0]);
      Offset slideLocalTop(RenderBox box) =>
          box.localToGlobal(Offset.zero, ancestor: clipRender);
      Offset captionTop() =>
          slideLocalTop(tester.renderObject<RenderBox>(caption));
      final initialArtTop = slideLocalTop(warmImage);
      final initialArtSize = warmImage.size;
      final initialCaptionTop = captionTop();
      final initialCaptionSize = tester.getSize(caption);
      final warmupPixelHash = await _frameHash(
        tester,
        boundaryFinder: heroBoundary,
      );
      // Prove that the first frame is no longer time-dependent, rather than
      // merely assuming the elapsed pump time finished the image fade.
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      final initialViewportHash = await _frameHash(tester);
      final initialPixelHash = await _frameHash(
        tester,
        boundaryFinder: heroBoundary,
      );

      var stackLayouts = 0;
      var clipConfigurations = 0;
      var clipSubtreeBuilds = 0;
      var clipPaintVisits = 0;
      var clipConfiguration = clipElement.widget;
      final oldPrint = debugPrint;
      final oldLayouts = debugPrintLayouts;
      final oldBuild = debugOnRebuildDirtyWidget;
      final oldPaint = debugOnProfilePaint;

      // Count only real layout entries for this stable slide frame, not all
      // layout calls (which would include cached/no-op layouts).
      debugPrint = (message, {wrapWidth}) {
        if (message != null && message.startsWith('Laying out (')) {
          if (message.contains('$stackIdentity ') ||
              message.endsWith(stackIdentity)) {
            stackLayouts++;
          }
        } else {
          oldPrint(message, wrapWidth: wrapWidth);
        }
      };
      debugPrintLayouts = true;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        oldBuild?.call(element, builtOnce);
        if (identical(element, clipElement)) {
          clipSubtreeBuilds++;
          return;
        }
        element.visitAncestorElements((ancestor) {
          if (identical(ancestor, clipElement)) {
            clipSubtreeBuilds++;
            return false;
          }
          return true;
        });
      };
      debugOnProfilePaint = (object) {
        oldPaint?.call(object);
        for (RenderObject? node = object; node != null; node = node.parent) {
          if (identical(node, clipRender)) {
            clipPaintVisits++;
            break;
          }
        }
      };
      const frames = 600;
      try {
        // Five identical two-second round trips, at simulated 60 Hz. There
        // is no stopwatch, GPU time, or asserted frame rate in this test.
        for (var f = 1; f <= frames; f++) {
          final phase = f % 120;
          final distance = phase <= 60 ? phase : 120 - phase;
          scroll.jumpTo(distance * 2.2);
          await tester.pump(const Duration(microseconds: 16667));
          if (!identical(clipElement.widget, clipConfiguration)) {
            clipConfigurations++;
            clipConfiguration = clipElement.widget;
          }
        }
      } finally {
        debugPrintLayouts = oldLayouts;
        debugPrint = oldPrint;
        debugOnRebuildDirtyWidget = oldBuild;
        debugOnProfilePaint = oldPaint;
      }

      debugPrint(
        'HERO_SCROLL_10S frames=$frames stack_layouts=$stackLayouts '
        'clip_configurations=$clipConfigurations '
        'subtree_builds=$clipSubtreeBuilds paint_child_visits=$clipPaintVisits '
        'decoded=${decodedSize.width.toInt()}x${decodedSize.height.toInt()}',
      );
      // Capture the immediate result before allowing the desktop scrollbar
      // (600ms delay and 300ms fade) to disappear. Keep that full-viewport
      // digest for diagnostics rather than treating it as part of the Hero.
      final immediateViewportHash = await _frameHash(tester);
      final returnedPixelHash = await _frameHash(
        tester,
        boundaryFinder: heroBoundary,
      );
      final returnedArtTop = slideLocalTop(warmImage);
      final returnedArtSize = warmImage.size;
      final returnedCaptionTop = captionTop();
      final returnedCaptionSize = tester.getSize(caption);
      final returnedOffset = scroll.offset;
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      final returnedViewportHash = await _frameHash(tester);

      // Compare these extra visual checkpoints across both revisions,
      // outside the counted trace so image capture cannot inflate its work.
      scroll.jumpTo(132);
      await tester.pump(const Duration(microseconds: 16667));
      final peakArtTop = slideLocalTop(warmImage);
      final peakCaptionTop = captionTop();
      final peakPixelHash = await _frameHash(
        tester,
        boundaryFinder: heroBoundary,
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      final peakViewportHash = await _frameHash(tester);
      debugPrint(
        'HERO_SCROLL_10S_RGBA warmup=$warmupPixelHash rest=$initialPixelHash '
        'returned=$returnedPixelHash peak=$peakPixelHash',
      );
      debugPrint(
        'HERO_SCROLL_10S_VIEWPORT_RGBA rest=$initialViewportHash '
        'returned_immediate=$immediateViewportHash '
        'returned_settled=$returnedViewportHash peak_settled=$peakViewportHash',
      );
      scroll.jumpTo(0);
      await tester.pumpAndSettle();

      // Positive paint visits rule out an accidentally idle trace. Validate
      // both exact return geometry and the intended independent parallax
      // motion of the backdrop and caption at the peak.
      expect(clipPaintVisits, greaterThan(0));
      expect(returnedOffset, 0);
      expect(clipRender.child, same(frameStack));
      expect(
        tester.renderObject<RenderImage>(_raw(_banners[0])),
        same(warmImage),
      );
      expect(returnedArtSize, initialArtSize);
      expect(returnedCaptionSize, initialCaptionSize);
      expect(returnedArtTop, initialArtTop);
      expect(returnedCaptionTop, initialCaptionTop);
      expect(peakArtTop.dx, initialArtTop.dx);
      expect(peakArtTop.dy, closeTo(initialArtTop.dy + 132 * .1, .01));
      expect(peakCaptionTop.dx, initialCaptionTop.dx);
      expect(peakCaptionTop.dy, closeTo(initialCaptionTop.dy - 132 * .2, .01));
      expect(initialPixelHash, warmupPixelHash);
      expect(returnedPixelHash, initialPixelHash);
      expect(returnedViewportHash, initialViewportHash);
      expect(tester.takeException(), isNull);
      // Run the exact same fixture against the pre-optimization revision,
      // where the ClipRect/Stack were reconfigured for every scroll tick.
      if (const bool.fromEnvironment('HERO_SCROLL_BASELINE_REPORT_ONLY')) {
        // The baseline must really exercise the previously observed hotspot.
        expect(clipConfigurations, frames);
        expect(stackLayouts, greaterThanOrEqualTo(frames));
      } else {
        expect(clipConfigurations, 0);
        // Caption opacity crosses its fast path near the top. Permit small
        // layout bursts at that boundary; not one per sampled scroll tick.
        expect(stackLayouts, lessThan(frames ~/ 10));
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );
}
