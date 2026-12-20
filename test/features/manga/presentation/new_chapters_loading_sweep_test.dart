import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_section_header.dart';
import 'package:animewitcher/features/home/presentation/widgets/latest_manga_chapters_section.dart';
import 'package:animewitcher/features/manga/presentation/manga_home_screen.dart';
import 'package:animewitcher/features/manga/presentation/manga_view_all_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:animewitcher/shared/widgets/shimmer_placeholder.dart';
import 'package:dio/dio.dart';
// Exercise the app's production Material route and theme.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show TransformLayer;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/debug_shots.dart';
import '../../../support/memory_storage_service.dart';

const _phone = Size(390, 844);
const _desktop = Size(1280, 900);
const _sweep = Duration(milliseconds: 1500);
const _steps = 24;

MultimediaItem _manga(String id) => MultimediaItem(
  title: 'Book $id',
  url: 'https://example.test/manga/$id',
  posterUrl: '',
  contentType: MultimediaContentType.manga,
);

MangaLatestChapter _chapter(String id) => MangaLatestChapter(
  manga: _manga(id),
  chapter: MangaChapter(
    id: 'chapter-$id',
    mangaId: id,
    url: 'https://example.test/chapter/$id',
    name: 'الفصل الأول',
  ),
);

class _HeldFeed extends AnimeWitcherNativeProvider {
  _HeldFeed(Dio dio, StorageService storage)
    : super(dio, SettingsRepository(storage));

  final requested = <int>[];
  final ready = Completer<MangaLatestChapterPage>();

  @override
  Future<MangaLatestChapterPage> getLatestMangaPage({
    int offset = 0,
    int limit = 30,
  }) async => MangaLatestChapterPage(
    items: [for (var i = 0; i < 7; i++) _chapter('preview-$i')],
    nextOffset: 7,
    hasMore: false,
  );

  @override
  Future<MangaLatestChapterPage> getLatestMangaViewAllPage({int offset = 0}) {
    requested.add(offset);
    return ready.future;
  }

  @override
  Future<ProviderMediaPage> searchMangaPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async => ProviderMediaPage(
    items: [_manga('popular')],
    nextOffset: 1,
    hasMore: false,
  );
}

class _FixtureArtwork extends ArtworkFallbackService {
  _FixtureArtwork(super.dio, super.storage);

  @override
  ({String? cover, String? banner}) cachedManga(int? malId, String title) =>
      (cover: null, banner: null);
}

typedef _ShapePoint = ({int row, int column, int part, Offset point});
typedef _Rgb = (int, int, int);

List<_ShapePoint> _visiblePoints(WidgetTester tester, Finder page) {
  final grid = find.descendant(
    of: page,
    matching: find.byType(CustomScrollView),
  );
  final logicalSize = tester.view.physicalSize / tester.view.devicePixelRatio;
  final viewport = tester.getRect(grid).intersect(Offset.zero & logicalSize);
  final appBar = tester.getRect(
    find.descendant(of: page, matching: find.byType(AppPageAppBar)),
  );
  final clip = Rect.fromLTRB(
    viewport.left,
    appBar.bottom.clamp(viewport.top, viewport.bottom).toDouble(),
    viewport.right,
    viewport.bottom,
  );
  final cards = find.descendant(
    of: page,
    matching: find.byType(AnimePosterShimmer),
  );
  final cardRects = [
    for (var index = 0; index < cards.evaluate().length; index++)
      tester.getRect(cards.at(index)),
  ];
  final xs = cardRects.map((rect) => rect.left.round()).toSet().toList()
    ..sort();
  final ys = cardRects.map((rect) => rect.top.round()).toSet().toList()..sort();
  expect(xs.length, greaterThanOrEqualTo(3));
  final points = <_ShapePoint>[];
  for (var index = 0; index < cardRects.length; index++) {
    final rect = cardRects[index];
    final parts = find.descendant(
      of: cards.at(index),
      matching: find.byType(ShimmerPlaceholder),
    );
    expect(parts, findsNWidgets(3));
    for (var part = 0; part < 3; part++) {
      // Do not sample kept-alive/paint-clipped elements, a rounded border,
      // or the app bar scrim above this scrolled viewport.
      final interior = tester
          .getRect(parts.at(part))
          .deflate(2)
          .intersect(clip);
      if (interior.isEmpty || interior.height < 6 || interior.width < 8) {
        continue;
      }
      points.add((
        row: ys.indexOf(rect.top.round()),
        column: xs.indexOf(rect.left.round()),
        part: part,
        point: interior.center,
      ));
    }
  }
  final posterRows = points.where((p) => p.part == 0).map((p) => p.row).toSet();
  expect(posterRows.length, greaterThanOrEqualTo(2));
  for (final row in posterRows) {
    expect(
      points.where((p) => p.row == row && p.part == 0).map((p) => p.column),
      unorderedEquals(List<int>.generate(xs.length, (index) => index)),
    );
  }
  return points;
}

Future<List<_Rgb>> _readPixels(
  WidgetTester tester,
  List<_ShapePoint> points, {
  String? capture,
}) async {
  // Unlike RepaintBoundary.toImage(pixelRatio: ...), this includes the
  // actual FlutterView root-layer scaling and native-size scene bounds.
  final view = tester.binding.renderViews.single;
  final ratio = tester.view.devicePixelRatio;
  final root = view.debugLayer! as TransformLayer;
  final physical = tester.view.physicalSize;
  expect(view.size, physical / ratio);
  expect(view.configuration.devicePixelRatio, ratio);
  expect(root.transform!.entry(0, 0), ratio);
  expect(root.transform!.entry(1, 1), ratio);
  final directory = capture == null ? null : debugShotDirectory();
  return (await tester.runAsync(() async {
    final frame = await root.toImage(Offset.zero & physical);
    expect(frame.width, physical.width.toInt());
    expect(frame.height, physical.height.toInt());
    try {
      final bytes = (await frame.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      if (directory != null) {
        final png = (await frame.toByteData(format: ui.ImageByteFormat.png))!;
        File('${directory.path}/$capture.png').writeAsBytesSync(
          png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
        );
      }
      return [
        for (final sample in points)
          () {
            final x = (sample.point.dx * ratio).floor();
            final y = (sample.point.dy * ratio).floor();
            final index = 4 * (y * frame.width + x);
            expect(bytes.getUint8(index + 3), 255);
            return (
              bytes.getUint8(index),
              bytes.getUint8(index + 1),
              bytes.getUint8(index + 2),
            );
          }(),
      ];
    } finally {
      frame.dispose();
    }
  }))!;
}

int _spread(List<_Rgb> samples) {
  var biggest = 0;
  for (final pick in <int Function(_Rgb)>[
    (v) => v.$1,
    (v) => v.$2,
    (v) => v.$3,
  ]) {
    var min = 255;
    var max = 0;
    for (final sample in samples) {
      final value = pick(sample);
      if (value < min) min = value;
      if (value > max) max = value;
    }
    if (max - min > biggest) biggest = max - min;
  }
  return biggest;
}

Future<List<({int row, int column, int part, int delta})>> _readSweep(
  WidgetTester tester,
  Finder page, {
  String? capturePrefix,
}) async {
  final points = _visiblePoints(tester, page);
  final evidence = [for (final _ in points) <_Rgb>[]];
  final step = Duration(microseconds: _sweep.inMicroseconds ~/ _steps);
  for (var phase = 0; phase < _steps; phase++) {
    if (phase > 0) await tester.pump(step);
    final values = await _readPixels(
      tester,
      points,
      capture: capturePrefix == null
          ? null
          : '$capturePrefix-${phase.toString().padLeft(2, '0')}',
    );
    for (var index = 0; index < values.length; index++) {
      evidence[index].add(values[index]);
    }
  }
  expect(_visiblePoints(tester, page), points);
  return [
    for (final (index, point) in points.indexed)
      (
        row: point.row,
        column: point.column,
        part: point.part,
        delta: _spread(evidence[index]),
      ),
  ];
}

void main() {
  for (final (locale, ratio, disabled, reduce, staged, desktop) in [
    (const Locale('ar'), 1.0, false, false, false, false),
    (const Locale('ar'), 2.0, false, false, false, false),
    (const Locale('ar'), 3.0, false, false, false, false),
    (const Locale('ar'), 3.0, false, false, true, false),
    (const Locale('en'), 3.0, false, false, true, false),
    (const Locale('en'), 3.0, true, false, true, false),
    (const Locale('ar'), 3.0, false, true, true, false),
    (const Locale('en'), 1.0, false, false, true, true),
  ]) {
    final tag = locale.languageCode;
    final noMotion = disabled || reduce;
    final size = desktop ? _desktop : _phone;
    testWidgets(
      'New chapters sweeps without scrolling ($tag, dpr=$ratio, '
      'staged=$staged, desktop=$desktop, disable=$disabled, reduce=$reduce)',
      (tester) async {
        final insets = desktop
            ? FakeViewPadding.zero
            : FakeViewPadding(top: 44 * ratio, bottom: 34 * ratio);
        tester.view
          ..devicePixelRatio = ratio
          ..physicalSize = size * ratio
          ..padding = insets
          ..viewPadding = insets;
        addTearDown(tester.view.reset);
        final store = MemoryStorageService();
        final unexpectedHttp = <Uri>[];
        final dio = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (r, h) {
                unexpectedHttp.add(r.uri);
                h.reject(
                  DioException(
                    requestOptions: r,
                    error: 'Unexpected fixture HTTP',
                  ),
                );
              },
            ),
          );
        addTearDown(() => dio.close(force: true));
        final source = _HeldFeed(dio, store);
        await tester.runAsync(loadArabicSurfaceFonts);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              storageServiceProvider.overrideWithValue(store),
              extensionManagerProvider.overrideWithValue([source]),
              activeProviderProvider.overrideWithValue(source),
              artworkFallbackServiceProvider.overrideWithValue(
                _FixtureArtwork(dio, store),
              ),
            ],
            child: MaterialApp(
              locale: locale,
              debugShowCheckedModeBanner: false,
              theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(disableAnimations: disabled, reduceMotion: reduce),
                child: child!,
              ),
              home: const MangaHomeScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final seeAll = find.descendant(
          of: find.byType(LatestMangaChaptersSection),
          matching: find.byType(HomeViewAllButton),
        );
        await tester.ensureVisible(seeAll);
        await tester.pump();
        expect(seeAll.hitTestable(), findsOneWidget);
        await tester.tap(seeAll);
        await tester.pump();
        final page = find.byType(MangaViewAllScreen<MangaLatestChapter>);
        final loadingCards = find.descendant(
          of: page,
          matching: find.byType(AnimePosterShimmer),
        );
        var paintedOutsideView = false;
        if (staged) {
          // The first loading frame is post-frame. A single pump to the end
          // bypasses the real iOS opening, where some retained cards first
          // paint outside the view and must wake after the slide finishes.
          for (var frame = 0; frame < 45; frame++) {
            await tester.pump(const Duration(milliseconds: 16));
            if (page.evaluate().isEmpty ||
                loadingCards.evaluate().length < 3 ||
                ModalRoute.of(tester.element(page))?.animation?.status !=
                    AnimationStatus.forward) {
              continue;
            }
            for (var index = 0; index < 3; index++) {
              if (tester.getRect(loadingCards.at(index)).left >= size.width) {
                paintedOutsideView = true;
                break;
              }
            }
          }
        } else {
          await tester.pump(const Duration(milliseconds: 420));
          await tester.pump();
        }
        expect(page, findsOneWidget);
        if (staged && !desktop && !noMotion) {
          expect(paintedOutsideView, isTrue);
        }
        expect(
          find.descendant(
            of: page,
            matching: find.text(tag == 'ar' ? 'فصول جديدة' : 'New chapters'),
          ),
          findsOneWidget,
        );
        final route = ModalRoute.of(tester.element(page));
        expect(route?.animation?.status, AnimationStatus.completed);
        expect(source.requested, [0]);
        expect(source.ready.isCompleted, isFalse);
        expect(ShimmerSweep.debugHasFrameCallback, !noMotion);
        final scroller = find.descendant(
          of: page,
          matching: find.byType(CustomScrollView),
        );
        final controller = tester
            .widget<CustomScrollView>(scroller)
            .controller!;
        final initialOffset = controller.offset;
        final firstRow = loadingCards.evaluate().take(3).toList();
        final early = await _readSweep(
          tester,
          page,
          capturePrefix: !noMotion && tag == 'ar' && ratio == 3 && staged
              ? 'new-chapters-staged-before-scroll'
              : null,
        );
        final poster = early.where((v) => v.part == 0).toList();
        expect(poster.length, greaterThanOrEqualTo(9));
        debugPrint(
          'SHIMMER_ROUTE locale=$tag dpr=$ratio static=$noMotion initial=$early',
        );
        expect(
          early.map((p) => p.delta),
          everyElement(noMotion ? 0 : greaterThanOrEqualTo(10)),
          reason:
              'Every visible poster and caption must animate without scroll.',
        );
        expect(controller.offset, initialOffset);
        await tester.pump(const Duration(seconds: 8));
        expect(ShimmerSweep.debugHasFrameCallback, !noMotion);
        if (!noMotion) {
          final held = await _readSweep(tester, page);
          debugPrint(
            'SHIMMER_ROUTE locale=$tag dpr=$ratio over8sWithoutInput=$held',
          );
          expect(
            held.map((p) => p.delta),
            everyElement(greaterThanOrEqualTo(10)),
          );
          expect(controller.offset, initialOffset);
          await tester.timedDrag(
            scroller,
            const Offset(0, -30),
            const Duration(milliseconds: 400),
          );
          await tester.pump(const Duration(milliseconds: 400));
          expect(controller.offset - initialOffset, inExclusiveRange(0, 60));
          expect(
            firstRow.map((element) => element.mounted),
            everyElement(isTrue),
          );
          final scrolled = await _readSweep(tester, page);
          debugPrint(
            'SHIMMER_ROUTE locale=$tag dpr=$ratio over8sScrolled=$scrolled',
          );
          expect(
            scrolled.map((p) => p.delta),
            everyElement(greaterThanOrEqualTo(10)),
          );
        }
        expect(source.requested, [0]);
        expect(unexpectedHttp, isEmpty);
        source.ready.complete(
          MangaLatestChapterPage(
            items: [for (var i = 0; i < 6; i++) _chapter('ready-$i')],
            nextOffset: 6,
            hasMore: false,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: page, matching: find.byType(AnimePosterShimmer)),
          findsNothing,
        );
        expect(
          find.descendant(
            of: page,
            matching: find.byType(LatestMangaChapterCard),
          ),
          findsWidgets,
        );
        expect(ShimmerSweep.debugHasFrameCallback, isFalse);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
      variant: TargetPlatformVariant({
        desktop ? TargetPlatform.windows : TargetPlatform.iOS,
      }),
    );
  }
}
