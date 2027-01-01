import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/details_screen.dart';
import 'package:animewitcher/features/details/presentation/widgets/anime_information_section.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_desktop_hero.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_extra_tabs.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_hero_carousel.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

const _viewport = Size(390, 844);
const _sourceKey = ValueKey('smoothness-source-card');
const _destKey = ValueKey('smoothness-dest-page');

double _rectDelta(Rect a, Rect b) {
  final tl = (a.topLeft - b.topLeft).distance;
  final tr = (a.topRight - b.topRight).distance;
  final bl = (a.bottomLeft - b.bottomLeft).distance;
  final br = (a.bottomRight - b.bottomRight).distance;
  return math.max(math.max(tl, tr), math.max(bl, br));
}

Rect? _activeClipRect(WidgetTester tester) {
  final clips = tester.renderObjectList<RenderClipRRect>(
    find.byKey(const ValueKey('card-flight-clip')),
  );
  if (clips.isEmpty) return null;
  final clip = clips.last;
  return clip.clipper?.getClip(clip.size).outerRect;
}

RenderBox? _findProjectionRenderObject(WidgetTester tester) {
  RenderBox? found;
  void visit(RenderObject node) {
    if (found != null) return;
    if (node.runtimeType.toString() == '_RenderPageProjection' &&
        node is RenderBox) {
      found = node;
      return;
    }
    node.visitChildren(visit);
  }

  tester.renderObject(find.byType(Navigator)).visitChildren(visit);
  return found;
}

class _PaintProbe extends SingleChildRenderObjectWidget {
  const _PaintProbe({required this.onPaint, required super.child});

  final VoidCallback onPaint;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPaintProbe(onPaint);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderPaintProbe renderObject,
  ) {
    renderObject.onPaint = onPaint;
  }
}

class _RenderPaintProbe extends RenderProxyBox {
  _RenderPaintProbe(this.onPaint);

  VoidCallback onPaint;

  @override
  void paint(PaintingContext context, Offset offset) {
    onPaint();
    super.paint(context, offset);
  }
}

class _StatefulSurface extends StatefulWidget {
  const _StatefulSurface({super.key, required this.onInit});

  final VoidCallback onInit;

  @override
  State<_StatefulSurface> createState() => _StatefulSurfaceState();
}

class _StatefulSurfaceState extends State<_StatefulSurface> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  Widget build(BuildContext context) => const ColoredBox(color: Colors.indigo);
}

final class _Storage extends MemoryStorageService {
  @override
  List<Map<String, dynamic>> getWatchHistory() => const [];

  @override
  int getPosition(String url) => 0;

  @override
  Future<Map<String, Map<String, dynamic>>> getAllDownloadMetadata() async =>
      const {};
}

final class _EmptyDownloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => const [];
}

final class _EmptyHistory extends WatchHistory {
  @override
  List<HistoryItem> build() => const [];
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

final class _GuestAccount extends AnimeWitcherAccountService {
  _GuestAccount(_Storage storage)
    : super(storage: storage, secureStorage: SecureTokenStorage(storage));

  @override
  Future<AnimeWitcherCommentPage> loadComments(
    AnimeWitcherCommentTarget target, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async => const AnimeWitcherCommentPage(
    items: <AnimeWitcherComment>[],
    cursor: null,
    hasMore: false,
  );
}

final class _PendingDetailsController extends DetailsController {
  _PendingDetailsController(this._fallback, this._completer);

  final MultimediaItem _fallback;
  final Completer<MultimediaItem> _completer;

  @override
  DetailsState build(String arg) => DetailsState(
    details: const AsyncValue.loading(),
    item: _fallback,
    basicDetailsResolved: false,
  );

  @override
  Future<void> loadDetails(MultimediaItem item, {bool autoPlay = false}) async {
    final full = await _completer.future;
    if (!ref.mounted) return;
    state = state.copyWith(
      details: AsyncValue.data(full),
      item: full,
      basicDetailsResolved: true,
    );
  }
}

Future<ui.Image> _solidImage(int width, int height) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = const Color(0xFF336699),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  return image;
}

void main() {
  testWidgets(
    'critical spring bounds spatial jumps with zero page overshoot and sub-pixel settle',
    (tester) async {
      tester.view.physicalSize = _viewport;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      late NavigatorState nav;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: const Alignment(-0.6, 0.2),
              child: CardFlightSource.builder(
                builder: (context) => GestureDetector(
                  key: _sourceKey,
                  onTap: () {
                    nav = Navigator.of(context);
                    CardFlight.run(
                      context,
                      () => nav.push(
                        CardFlight.route<void>(
                          builder: (_) => const ColoredBox(
                            key: _destKey,
                            color: Colors.black,
                          ),
                        ),
                      ),
                    );
                  },
                  child: const SizedBox(
                    width: 112,
                    height: 162,
                    child: ColoredBox(color: Colors.red),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      final slot = tester.getRect(find.byKey(_sourceKey));
      final full = Offset.zero & _viewport;

      for (final hz in [60, 90, 120]) {
        final step = Duration(microseconds: (1000000 / hz).round());
        // The peak speed of a critical spring at rest is omega/e. Bound
        // every corner's per-frame travel for the calibrated 450/400ms pair.
        final distance = _rectDelta(slot, full);
        final maxOpenPt = distance * 24.44954 / math.e * step.inMicroseconds / 1e6;
        final maxClosePt = distance * 27.53178 / math.e * step.inMicroseconds / 1e6;
        await tester.tap(find.byKey(_sourceKey));
        await tester.pump();
        await tester.pump();

        Rect prev = _activeClipRect(tester) ?? slot;
        double maxJump = 0;
        double maxOvershoot = 0;
        Rect lastActive = prev;
        for (var i = 0; i < 120; i++) {
          await tester.pump(step);
          final next = _activeClipRect(tester);
          if (next == null) break;
          maxJump = math.max(maxJump, _rectDelta(prev, next));
          maxOvershoot = math.max(
            maxOvershoot,
            math.max(
              math.max(0.0, next.width - full.width),
              math.max(0.0, next.height - full.height),
            ),
          );
          expect(next.width, greaterThanOrEqualTo(prev.width - 1e-4));
          expect(next.height, greaterThanOrEqualTo(prev.height - 1e-4));
          prev = next;
          lastActive = next;
        }
        expect(
          maxJump,
          lessThan(maxOpenPt),
          reason: '${hz}Hz open jump exceeds the critical peak speed',
        );
        expect(maxOvershoot, 0.0, reason: '${hz}Hz open must not overshoot');
        expect(
          _rectDelta(lastActive, full),
          lessThanOrEqualTo(0.15),
          reason: '${hz}Hz open should settle without visible snap',
        );
        await tester.pumpAndSettle();

        nav.pop();
        await tester.pump();
        prev = _activeClipRect(tester) ?? full;
        maxJump = 0;
        maxOvershoot = 0;
        lastActive = prev;
        for (var i = 0; i < 120; i++) {
          await tester.pump(step);
          final next = _activeClipRect(tester);
          if (next == null) break;
          maxJump = math.max(maxJump, _rectDelta(prev, next));
          maxOvershoot = math.max(
            maxOvershoot,
            math.max(
              math.max(0.0, slot.width - next.width),
              math.max(0.0, slot.height - next.height),
            ),
          );
          expect(next.width, lessThanOrEqualTo(prev.width + 1e-4));
          expect(next.height, lessThanOrEqualTo(prev.height + 1e-4));
          prev = next;
          lastActive = next;
        }
        expect(
          maxJump,
          lessThan(maxClosePt),
          reason: '${hz}Hz close jump exceeds the critical peak speed',
        );
        expect(maxOvershoot, 0.0, reason: '${hz}Hz close must not overshoot');
        expect(
          _rectDelta(lastActive, slot),
          lessThanOrEqualTo(0.15),
          reason: '${hz}Hz close should settle cleanly into the source slot',
        );
        await tester.pumpAndSettle();
      }
    },
  );

  testWidgets(
    'composited TransformLayer reuses retained layer without repainting destination and releases on settle',
    (tester) async {
      tester.view.physicalSize = _viewport;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      var destPaints = 0;
      var surfaceInits = 0;
      late Route<void> pushedRoute;
      late NavigatorState nav;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: CardFlightSource.builder(
                builder: (context) => GestureDetector(
                  key: _sourceKey,
                  onTap: () {
                    nav = Navigator.of(context);
                    CardFlight.run(context, () {
                      pushedRoute = CardFlight.route<void>(
                        builder: (_) => _PaintProbe(
                          onPaint: () => destPaints++,
                          child: _StatefulSurface(
                            key: _destKey,
                            onInit: () => surfaceInits++,
                          ),
                        ),
                      );
                      nav.push(pushedRoute);
                    });
                  },
                  child: const SizedBox(
                    width: 120,
                    height: 170,
                    child: ColoredBox(color: Colors.red),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      expect(CardFlight.isAnimating.value, isFalse);
      expect(
        CardFlight.isFlightRoute(
          MaterialPageRoute<void>(builder: (_) => const SizedBox()),
        ),
        isFalse,
      );

      await tester.tap(find.byKey(_sourceKey));
      await tester.pump();
      expect(CardFlight.isFlightRoute(pushedRoute), isTrue);
      // Advance past initial handoff fade into opaque expansion.
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 48));
      expect(CardFlight.isAnimating.value, isTrue);

      final projection = _findProjectionRenderObject(tester);
      expect(projection, isNotNull);
      expect(projection!.isRepaintBoundary, isTrue);
      final firstLayer = projection.debugLayer;
      expect(firstLayer, isA<TransformLayer>());

      final paintsBeforeTicks = destPaints;
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(projection.isRepaintBoundary, isTrue);
        expect(
          projection.debugLayer,
          same(firstLayer),
          reason: 'TransformLayer must be updated in place, not recreated',
        );
      }
      expect(
        destPaints,
        paintsBeforeTicks,
        reason: 'Static destination subtree must not repaint on transform ticks',
      );

      await tester.pumpAndSettle();
      expect(CardFlight.isAnimating.value, isFalse);
      expect(projection.isRepaintBoundary, isFalse);
      expect(projection.debugLayer, isNull);
      expect(surfaceInits, 1, reason: 'Surface State must never remount');

      // Closing flight activates boundary again, does not repaint static dest,
      // and clears CardFlight.isAnimating after settling.
      final paintsBeforeClose = destPaints;
      nav.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(CardFlight.isAnimating.value, isTrue);
      expect(projection.isRepaintBoundary, isTrue);
      await tester.pump(const Duration(milliseconds: 32));
      expect(destPaints, paintsBeforeClose);
      await tester.pumpAndSettle();
      expect(CardFlight.isAnimating.value, isFalse);
      expect(surfaceInits, 1);
    },
  );

  testWidgets(
    'DetailsScreen CardFlight keeps the seeded hero visible while details load',
    (tester) async {
      tester.view.physicalSize = _viewport;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final storage = _Storage();
      final account = _GuestAccount(storage);
      final completer = Completer<MultimediaItem>();
      final cardItem = MultimediaItem(
        title: 'اختبار التحليق السلس',
        url: 'https://animewitcher.com/watch/smooth-flight-test',
        posterUrl: '',
        description: 'نبذة أولية من البطاقة قبل اكتمال التحميل',
        contentType: MultimediaContentType.anime,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            animeWitcherAccountServiceProvider.overrideWithValue(account),
            downloadsProvider.overrideWith(_EmptyDownloads.new),
            watchHistoryProvider.overrideWith(_EmptyHistory.new),
            libraryProvider.overrideWith(_EmptyLibrary.new),
            detailsControllerProvider(cardItem.url).overrideWith(
              () => _PendingDetailsController(cardItem, completer),
            ),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Center(
                child: CardFlightSource.builder(
                  builder: (context) => GestureDetector(
                    key: _sourceKey,
                    onTap: () => CardFlight.run(
                      context,
                      () => Navigator.of(context).push(
                        CardFlight.route<void>(
                          builder: (_) => DetailsScreen(item: cardItem),
                        ),
                      ),
                    ),
                    child: const SizedBox(
                      width: 112,
                      height: 162,
                      child: ColoredBox(color: Colors.blueGrey),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(_sourceKey));
      await tester.pump();
      // The destination renders the known card metadata on the first flight
      // frame rather than substituting a full-page loading route.
      expect(
        find.byType(DetailsDesktopHero, skipOffstage: false),
        findsOneWidget,
      );
      expect(
        find.text(cardItem.description!, skipOffstage: false),
        findsWidgets,
      );
      expect(
        find.byType(AnimeInformationSection, skipOffstage: false),
        findsNothing,
      );
      expect(
        find.byType(DetailsExtraTabs, skipOffstage: false),
        findsNothing,
      );

      // Advance through the CardFlight duration while the full request is
      // deliberately held, without requiring an optional shimmer to settle.
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(CardFlight.isAnimating.value, isFalse);
      expect(find.byType(DetailsDesktopHero), findsOneWidget);
      expect(find.text(cardItem.description!), findsOneWidget);
      expect(completer.isCompleted, isFalse);

      // The mounted hero is enriched when the authoritative details arrive.
      final hero = tester.element(find.byType(DetailsDesktopHero));
      completer.complete(
        cardItem.copyWith(
          description: 'وصف كامل للأنمي بعد التحميل',
          episodes: const [],
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(DetailsDesktopHero), findsOneWidget);
      expect(tester.element(find.byType(DetailsDesktopHero)), same(hero));
      expect(find.text('وصف كامل للأنمي بعد التحميل'), findsOneWidget);
      // Scroll into the lower sections to confirm they remain available.
      final scrollable = tester.state<ScrollableState>(
        find
            .descendant(
              of: find.byType(DetailsDesktopHero),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
      await tester.pump();
      expect(find.byType(AnimeInformationSection), findsOneWidget);
      expect(find.byType(DetailsExtraTabs), findsOneWidget);

    },
  );

  testWidgets(
    'HomeHeroCarousel pauses autoplay during CardFlight open and close without mid-flight repaints',
    (tester) async {
      tester.view.physicalSize = _viewport;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      late NavigatorState nav;
      final slides = [
        MultimediaItem(
          title: 'عرض أول',
          url: 'https://animewitcher.com/watch/hero-1',
          posterUrl: '',
          contentType: MultimediaContentType.anime,
        ),
        MultimediaItem(
          title: 'عرض ثاني',
          url: 'https://animewitcher.com/watch/hero-2',
          posterUrl: '',
          contentType: MultimediaContentType.anime,
        ),
      ];

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Column(
                children: [
                  SizedBox(
                    height: 360,
                    child: HomeHeroCarousel(movies: slides),
                  ),
                  const SizedBox(height: 24),
                  CardFlightSource.builder(
                    builder: (context) => GestureDetector(
                      key: _sourceKey,
                      onTap: () {
                        nav = Navigator.of(context);
                        CardFlight.run(
                          context,
                          () => nav.push(
                            CardFlight.route<void>(
                              builder: (_) => const ColoredBox(
                                key: _destKey,
                                color: Colors.black,
                              ),
                            ),
                          ),
                        );
                      },
                      child: const SizedBox(
                        width: 112,
                        height: 162,
                        child: ColoredBox(color: Colors.red),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      // Confirm autoplay ticker is running before flight (1 active ticker).
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.binding.transientCallbackCount, 1);

      await tester.tap(find.byKey(_sourceKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      expect(CardFlight.isAnimating.value, isTrue);
      // Only CardFlight's route controller should tick during open flight;
      // HomeHeroCarousel autoplay must be paused (would be 2 if still running).
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          tester.binding.transientCallbackCount,
          1,
          reason:
              'HomeHeroCarousel autoplay must remain paused during open flight',
        );
      }

      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(CardFlight.isAnimating.value, isFalse);
      expect(
        tester.binding.transientCallbackCount,
        0,
        reason: 'Covered HomeHeroCarousel must remain idle after landing',
      );

      // Pop back: only CardFlight should tick during the return flight.
      nav.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      expect(CardFlight.isAnimating.value, isTrue);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          tester.binding.transientCallbackCount,
          1,
          reason:
              'HomeHeroCarousel autoplay must remain paused during close flight',
        );
      }

      // After landing back on Home, autoplay resumes cleanly.
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(CardFlight.isAnimating.value, isFalse);
      expect(tester.binding.transientCallbackCount, 1);

      // Flush VisibilityDetector's 500ms debounce timer before teardown.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 600));
    },
  );

  testWidgets(
    'FallbackPosterImage reuseDecodedCache reuses compatible already-decoded width bucket',
    (tester) async {
      const url = 'https://cdn.example.com/posters/reuse-bucket-test.jpg';
      final cachedImage = await _solidImage(480, 720);
      addTearDown(cachedImage.dispose);

      // Seed imageCache with a 480px decoded ResizeImage bucket (same shape as
      // a home card decoded with memCacheWidth: 480).
      final cachedProvider = ResizeImage.resizeIfNeeded(
        480,
        null,
        CachedNetworkImageProvider(url, cacheManager: posterCacheManager),
      );
      final cachedKey = await cachedProvider.obtainKey(
        ImageConfiguration.empty,
      );
      PaintingBinding.instance.imageCache.putIfAbsent(
        cachedKey,
        () => OneFrameImageStreamCompleter(
          Future.value(ImageInfo(image: cachedImage.clone())),
        ),
      );
      addTearDown(() => PaintingBinding.instance.imageCache.clear());

      // First render a card at 480px so the bucket is recorded, then a details
      // hero at 360px with reuseDecodedCache: true.
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Column(
              children: [
                FallbackPosterImage(
                  imageUrl: url,
                  malId: null,
                  memCacheWidth: 480,
                  width: 120,
                  height: 180,
                  placeholder: (_) => const SizedBox(),
                  errorWidget: (_) => const SizedBox(),
                ),
                FallbackPosterImage(
                  imageUrl: url,
                  malId: null,
                  memCacheWidth: 360,
                  reuseDecodedCache: true,
                  width: 120,
                  height: 180,
                  placeholder: (_) => const SizedBox(),
                  errorWidget: (_) => const SizedBox(),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      // The 360px hero reused the already-cached 480px ResizeImage instead of
      // adding a second 360px bucket into imageCache.
      final freshKey360 = await ResizeImage.resizeIfNeeded(
        360,
        null,
        CachedNetworkImageProvider(url, cacheManager: posterCacheManager),
      ).obtainKey(ImageConfiguration.empty);
      expect(
        PaintingBinding.instance.imageCache.statusForKey(freshKey360).keepAlive,
        isFalse,
      );
      expect(
        PaintingBinding.instance.imageCache.statusForKey(cachedKey).keepAlive,
        isTrue,
      );
    },
  );
}
