import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/home/presentation/view_all_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';
import 'package:animewitcher/shared/widgets/catalog_page.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _stock = bool.fromEnvironment('VIEW_ALL_SCROLL_ADMISSION_BASELINE');
const _instrumented = bool.fromEnvironment('VIEW_ALL_SCROLL_ADMISSION_TRACE');
const _entry = 'VIEW_ALL_SCROLL_DISPATCH_TRACE';
const _frame = ValueKey('view-all-scroll-admission-frame');

MultimediaItem _row(int id, {String prefix = 'Catalogue'}) => MultimediaItem(
  title: '$prefix $id',
  url: 'https://animewitcher.com/watch/$prefix-$id',
  posterUrl: '',
  contentType: MultimediaContentType.anime,
);

class _Loader {
  final pending = <Completer<ProviderMediaPage>>[];
  final offsets = <int>[];

  Future<ProviderMediaPage> load(int offset) {
    offsets.add(offset);
    final gate = Completer<ProviderMediaPage>();
    pending.add(gate);
    return gate.future;
  }

  void accept(List<MultimediaItem> items, int next, {required bool more}) =>
      pending.last.complete(ProviderMediaPage(items: items, nextOffset: next, hasMore: more));

  void fail() => pending.last.completeError(StateError('Fixture page unavailable'));
}

typedef _Dispatch = ({int real, int pagination});

class _Fixture {
  _Fixture(this.english);
  final bool english;
  bool get reduced => english;
  Size get initialSize => english ? const Size(844, 650) : const Size(390, 844);
  final frames = <String>[];
  final samples = <String, _Dispatch>{};
  final extents = <String, ({double before, double settled, double layout})>{};
  final opened = <MultimediaItem>[];
  final seed = [for (var i = 0; i < 60; i++) _row(i)];
  final loader = _Loader();

  Finder get grid => find.byType(GridView);
  Finder get body => find.byType(CatalogBody);
  Finder get retry => find.text(english ? 'Retry' : 'إعادة المحاولة').hitTestable();
  ScrollController controller(WidgetTester t) => t.widget<GridView>(grid).controller!;
  CatalogFooter footer(WidgetTester t) => t.widget<CatalogBody>(body).footer;
  int count(WidgetTester t) => t.widget<CatalogBody>(body).itemCount;
  Finder card(MultimediaItem item) => find.byKey(ValueKey('animewitcher:watch:${item.url.split('/').last}'));

  Widget app({required List<MultimediaItem> initial, required _Loader? source,
    required bool more, ViewAllCategory category = ViewAllCategory.providerContent}) => MaterialApp(
    debugShowCheckedModeBanner: false,
    locale: Locale(english ? 'en' : 'ar'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    theme: AppTheme.createDarkTheme(null).copyWith(platform: TargetPlatform.android),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        disableAnimations: reduced,
        navigationMode: NavigationMode.traditional,
      ),
      child: child!,
    ),
    home: RepaintBoundary(
      key: _frame,
      child: ViewAllScreen(
        title: english ? 'All catalogue titles' : 'جميع أعمال الكتالوج',
        initialMediaList: initial,
        category: category,
        initialOffset: initial.length,
        initialHasMore: more,
        forcePortrait: true,
        loadPage: source?.load,
        onTap: opened.add,
      ),
    ),
  );

  Future<void> mount(WidgetTester t) async {
    final platform = debugDefaultTargetPlatformOverride;
    final fallback = artworkFallbackEnabled.value;
    final highlight = FocusManager.instance.highlightStrategy;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    artworkFallbackEnabled.value = false;
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTouch;
    t.view.physicalSize = initialSize;
    t.view.devicePixelRatio = 1;
    addTearDown(() {
      t.view.reset();
      artworkFallbackEnabled.value = fallback;
      debugDefaultTargetPlatformOverride = platform;
      FocusManager.instance.highlightStrategy = highlight;
    });
    await t.pumpWidget(app(initial: seed, source: loader, more: true));
    await t.pumpAndSettle();
    expect(loader.offsets, isEmpty);
    expect(count(t), seed.length);
    expect(controller(t).position.maxScrollExtent, greaterThan(600));
    expect(Directionality.of(t.element(grid)), english ? TextDirection.ltr : TextDirection.rtl);
  }

  Future<void> heldFrames(WidgetTester t) async {
    await t.pump();
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 16));
    }
  }

  Future<void> bottom(WidgetTester t, {required bool held}) async {
    final scroll = controller(t);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    if (held) {
      await heldFrames(t);
    } else {
      await t.pumpAndSettle();
    }
  }

  Future<void> capture(WidgetTester t) async {
    final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
    frames.add((await t.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return sha256.convert(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes)).toString();
      } finally { image.dispose(); }
    }))!);
  }

  // The GridView owns real scroll physics/layout. The second listener only
  // observes delivered events for a fixed series of distinct scroll offsets.
  // Paired CI instruments the very first statement of the actual production
  // `_onScroll` callback in both trees, rather than estimating its execution.
  // Uninstrumented broad tests still run every interaction/geometry assertion.
  Future<void> trace(WidgetTester t, String phase, {
    required bool admitted,
    required bool nearEnd,
    bool stockObserves = true,
  }) async {
    final scroll = controller(t);
    final before = scroll.position.maxScrollExtent;
    expect(before, greaterThan(600));
    scroll.jumpTo(nearEnd ? before - 44 : 80.0);
    await t.pump(const Duration(milliseconds: 16));
    // A lazy grid can retain its previous scroll extent after accepting a
    // distant append until the next real layout/scroll. Sample the newly
    // laid-out geometry before the measured 24 events. Verify its exact
    // extent against the real fixed-grid delegate and child count (including
    // any loading/retry cells), rather than assuming the old extent survived.
    final gridWidget = t.widget<GridView>(grid);
    final sliver = t.renderObject<RenderSliverGrid>(find.descendant(
      of: grid, matching: find.byType(SliverGrid),
    ));
    final catalog = t.widget<CatalogBody>(body);
    final children = gridWidget.childrenDelegate.estimatedChildCount!;
    expect(children, catalog.itemCount + switch (catalog.footer) {
      CatalogFooter.none => 0,
      CatalogFooter.loading => catalog.footerCount ?? AnimeCatalogShimmer.loadMoreCount,
      CatalogFooter.retry || CatalogFooter.continuation => catalog.footerCount ?? 1,
    });
    final childExtent = gridWidget.gridDelegate.getLayout(sliver.constraints)
        .computeMaxScrollOffset(children);
    final layout = math.max(0.0, childExtent + gridWidget.padding!
        .resolve(Directionality.of(t.element(grid))).vertical - scroll.position.viewportDimension);
    final max = scroll.position.maxScrollExtent;
    expect(max, closeTo(layout, .01));
    expect(max, greaterThan(600));
    final base = nearEnd ? max - 44 : 80.0;
    if ((scroll.offset - base).abs() > .01) {
      scroll.jumpTo(base);
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(scroll.offset, closeTo(base, .01));
    expect(scroll.position.maxScrollExtent, max);
    extents[phase] = (before: before, settled: max, layout: layout);
    expect(nearEnd ? scroll.position.extentAfter < 500 : scroll.position.extentAfter > 500, isTrue);

    var real = 0;
    var pagination = 0;
    void countEvent() => real++;
    final original = debugPrint;
    debugPrint = (message, {wrapWidth}) {
      if (message == _entry) {
        pagination++;
      } else {
        original(message, wrapWidth: wrapWidth);
      }
    };
    scroll.addListener(countEvent);
    try {
      for (var i = 0; i < 24; i++) {
        final offset = base + (i.isEven ? 8 : 16);
        expect(scroll.offset, isNot(offset));
        scroll.jumpTo(offset);
        await t.pump(const Duration(milliseconds: 16));
        expect(scroll.offset, closeTo(offset, .01));
        expect(scroll.position.maxScrollExtent, max);
      }
    } finally {
      scroll.removeListener(countEvent);
      debugPrint = original;
    }
    expect(real, greaterThanOrEqualTo(24));
    expect(pagination, _instrumented && (_stock ? stockObserves : admitted) ? real : 0);
    expect(controller(t), same(scroll));
    samples[phase] = (real: real, pagination: pagination);
    await capture(t);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final loader = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      loader.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await loader.load();
    await (FontLoader('MaterialIcons')..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  for (final english in [false, true]) {
    testWidgets('View All scroll admission real paging (english=$english)', (t) async {
      final f = _Fixture(english);
      await f.mount(t);
      final scroll = f.controller(t);
      await f.capture(t);

      await f.trace(t, 'ready', admitted: true, nearEnd: false);
      expect(f.loader.offsets, isEmpty);
      await f.bottom(t, held: true);
      expect(f.loader.offsets, [60]);
      expect(f.footer(t), CatalogFooter.loading);
      await f.trace(t, 'held', admitted: false, nearEnd: true);
      expect(find.byType(AnimePosterShimmer), findsWidgets);
      expect(f.loader.offsets, [60]);

      f.loader.fail();
      await t.pumpAndSettle();
      expect(f.footer(t), CatalogFooter.retry);
      await f.trace(t, 'failed', admitted: false, nearEnd: true);
      expect(f.loader.offsets, [60]);
      await f.bottom(t, held: false);
      expect(f.retry, findsOneWidget);
      await t.tap(f.retry);
      await f.heldFrames(t);
      expect(f.loader.offsets, [60, 60]);
      expect(f.footer(t), CatalogFooter.loading);
      await f.trace(t, 'retry-held', admitted: false, nearEnd: true);
      expect(f.loader.offsets, [60, 60]);

      // A duplicate-only page still advances its cursor. The existing
      // post-load fill must immediately request the next sparse page because
      // the actual viewport remains at the end, without another user scroll.
      f.loader.accept([f.seed.first], 65, more: true);
      await f.heldFrames(t);
      expect(f.loader.offsets, [60, 60, 65]);
      expect(f.count(t), 60);
      expect(f.footer(t), CatalogFooter.loading);
      await f.trace(t, 'sparse-followup-held', admitted: false, nearEnd: true);
      expect(f.loader.offsets, [60, 60, 65]);

      // Real scroll back while the page is pending: accepting new rows must
      // rearm pagination without asking for a distant following page.
      scroll.jumpTo(100);
      await f.heldFrames(t);
      final append = [for (var i = 60; i < 72; i++) _row(i)];
      f.loader.accept(append, 77, more: true);
      await t.pumpAndSettle();
      expect(f.loader.offsets, [60, 60, 65]);
      expect(f.footer(t), CatalogFooter.none);
      expect(f.count(t), 72);
      expect(scroll.offset, closeTo(100, .01));
      await f.trace(t, 'ready-after-append', admitted: true, nearEnd: false);
      expect(f.loader.offsets, [60, 60, 65]);

      await f.bottom(t, held: true);
      expect(f.loader.offsets, [60, 60, 65, 77]);
      await f.trace(t, 'terminal-held', admitted: false, nearEnd: true);
      final lastPage = [for (var i = 72; i < 84; i++) _row(i)];
      f.loader.accept(lastPage, 90, more: false);
      await t.pumpAndSettle();
      expect(f.footer(t), CatalogFooter.none);
      expect(f.count(t), 84);
      await f.trace(t, 'exhausted-end', admitted: false, nearEnd: true);
      await f.trace(t, 'exhausted-interior', admitted: false, nearEnd: false);
      expect(f.loader.offsets, [60, 60, 65, 77]);
      await f.bottom(t, held: false);
      expect(f.card(lastPage.last).hitTestable(), findsOneWidget);
      expect(t.widget<MultimediaCard>(f.card(lastPage.last)).title, lastPage.last.title);
      await t.tap(f.card(lastPage.last));
      await t.pumpAndSettle();
      expect(f.opened, [lastPage.last]);
      expect(f.opened.single, same(lastPage.last));
      await f.capture(t);

      // Same state/controller reset to an initial provider shelf without a
      // loader, then to an ordinary non-provider collection. The old API
      // admitted neither, and there must not be a stale pagination listener.
      await t.pumpWidget(f.app(initial: f.seed, source: null, more: true));
      await t.pumpAndSettle();
      expect(f.controller(t), same(scroll));
      expect(f.count(t), 60);
      await f.trace(t, 'no-loader', admitted: false, nearEnd: true);
      await t.pumpWidget(f.app(initial: f.seed, source: null, more: false, category: ViewAllCategory.trending));
      await t.pumpAndSettle();
      expect(f.controller(t), same(scroll));
      await f.trace(t, 'non-provider', admitted: false, nearEnd: true, stockObserves: false);
      expect(f.loader.offsets, [60, 60, 65, 77]);
      expect(t.takeException(), isNull);

      final marker = _instrumented ? 'VIEW_ALL_SCROLL_ADMISSION_WORK' : 'VIEW_ALL_SCROLL_ADMISSION_BEHAVIOR';
      print('$marker english=$english reduced=${f.reduced} samples=${f.samples} extents=${f.extents} requests=${f.loader.offsets} frames=${f.frames.join(',')}');
      await t.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('View All scroll admission metrics and replaced position (english=$english)', (t) async {
      final f = _Fixture(english);
      await f.mount(t);
      final scroll = f.controller(t);
      final originalPosition = scroll.position;
      final metrics = _Loader();
      final small = [for (var i = 0; i < 12; i++) _row(i, prefix: 'Resize')];
      t.view.physicalSize = const Size(390, 420);
      await t.pumpAndSettle();
      await t.pumpWidget(f.app(initial: small, source: metrics, more: true));
      await t.pumpAndSettle();
      expect(f.controller(t), same(scroll));
      expect(scroll.position.maxScrollExtent, greaterThan(500));
      expect(metrics.offsets, isEmpty);
      await f.capture(t);

      // Growing the viewport removes its scrollable extent. This is the
      // real ScrollMetricsNotification fill entry, not a synthetic call.
      t.view.physicalSize = const Size(800, 1200);
      await f.heldFrames(t);
      expect(metrics.offsets, [12]);
      expect(f.count(t), 12);
      expect(f.footer(t), CatalogFooter.loading);
      expect(scroll.position.maxScrollExtent, 0);
      await f.capture(t);

      // Retire that pending generation, then complete its old response.
      // The original controller must detach/reuse its current position as
      // usual; stale data or a pending-listener edge cannot change the seed.
      final retired = _row(900, prefix: 'Retired');
      final replacement = [for (var i = 0; i < 60; i++) _row(i, prefix: 'Replacement')];
      final terminal = _Loader();
      await t.pumpWidget(f.app(initial: replacement, source: terminal, more: false));
      await t.pumpAndSettle();
      metrics.accept([retired], 13, more: false);
      await t.pumpAndSettle();
      expect(metrics.offsets, [12]);
      expect(terminal.offsets, isEmpty);
      expect(f.count(t), replacement.length);
      expect(f.card(retired), findsNothing);
      t.view.physicalSize = f.initialSize;
      await t.pumpAndSettle();
      await f.trace(t, 'replacement-terminal', admitted: false, nearEnd: true);
      expect(terminal.offsets, isEmpty);

      // Empty initial page shows the actual Catalogue shimmer (a separate
      // scrollable without the View All controller), then a new real grid
      // position attaches to the same controller upon successful load.
      final newSource = _Loader();
      await t.pumpWidget(f.app(initial: const [], source: newSource, more: true));
      await f.heldFrames(t);
      expect(newSource.offsets, [0]);
      expect(find.byType(AnimeCatalogShimmer), findsOneWidget);
      expect(scroll.hasClients, isFalse);
      await f.capture(t);
      newSource.accept(f.seed, 60, more: true);
      await t.pumpAndSettle();
      expect(f.controller(t), same(scroll));
      expect(scroll.position, isNot(same(originalPosition)));
      expect(f.count(t), 60);
      expect(newSource.offsets, [0]);
      await f.trace(t, 'new-position-admitted', admitted: true, nearEnd: false);
      expect(newSource.offsets, [0]);
      await f.bottom(t, held: true);
      expect(newSource.offsets, [0, 60]);
      await f.trace(t, 'new-position-held', admitted: false, nearEnd: true);
      newSource.accept([], 60, more: false);
      await t.pumpAndSettle();
      expect(f.count(t), 60);
      expect(f.footer(t), CatalogFooter.none);
      await f.trace(t, 'new-position-terminal', admitted: false, nearEnd: true);
      expect(newSource.offsets, [0, 60]);
      expect(t.takeException(), isNull);
      final marker = _instrumented ? 'VIEW_ALL_SCROLL_LIFECYCLE_WORK' : 'VIEW_ALL_SCROLL_LIFECYCLE_BEHAVIOR';
      print('$marker english=$english reduced=${f.reduced} samples=${f.samples} extents=${f.extents} metrics=${metrics.offsets} retiredRequests=${terminal.offsets} newRequests=${newSource.offsets} frames=${f.frames.join(',')}');
      await t.pumpWidget(const SizedBox.shrink());
    });
  }
}
