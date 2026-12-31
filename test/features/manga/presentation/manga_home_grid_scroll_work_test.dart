import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_section_header.dart';
import 'package:animewitcher/features/home/presentation/widgets/latest_manga_chapters_section.dart';
import 'package:animewitcher/features/manga/presentation/manga_home_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../support/memory_storage_service.dart';

const _stock = bool.fromEnvironment('MANGA_HOME_GRID_BASELINE');
const _instrumented = bool.fromEnvironment('MANGA_HOME_GRID_PROBE');
const _frame = ValueKey('manga-home-grid-work-frame');
const _home = PageStorageKey<String>('manga-home');

MultimediaItem _manga(String id, String title) => MultimediaItem(
  title: title,
  url: 'https://manga.fixture.invalid/manga/$id',
  posterUrl: '',
  contentType: MultimediaContentType.manga,
  provider: 'fixture.manga',
);

List<MultimediaItem> _popular({bool updated = false}) => [
  for (var i = 0; i < 30; i++)
    _manga('popular-$i', updated && i == 0 ? 'Revised popular manga' : 'Popular manga $i'),
];

List<MangaLatestChapter> _latest({bool updated = false}) => [
  for (var i = 0; i < 8; i++) MangaLatestChapter(
    manga: _manga('latest-$i', updated && i == 0 ? 'Revised latest manga' : 'Latest manga $i'),
    chapter: MangaChapter(id: 'chapter-$i', mangaId: 'latest-$i', url: '', name: 'الفصل ${i + 1}', number: (i + 1).toDouble()),
  ),
];

class _Source extends AnimeWitcherProvider {
  final popularCalls = <(String, int, int)>[];
  final latestCalls = <(int, int)>[];
  final initialPopular = _popular();
  final initialLatest = _latest();
  Completer<ProviderMediaPage>? pendingPopular;
  Completer<MangaLatestChapterPage>? pendingLatest;

  @override
  String get packageName => 'fixture.manga';
  @override
  String get name => 'Manga fixture';
  @override
  String get mainUrl => 'https://manga.fixture.invalid';
  @override
  String get version => '1';
  @override
  List<String> get languages => const ['ar', 'en'];
  @override
  Set<ProviderType> get supportedTypes => const {ProviderType.manga};

  @override
  Future<List<MultimediaItem>> search(String query, {CancelToken? cancelToken}) async => const [];
  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async => const {};
  @override
  Future<MultimediaItem> getDetails(String url) async => throw StateError('Unexpected real details request');
  @override
  Future<List<StreamResult>> loadStreams(String url) async => const [];

  @override
  Future<ProviderMediaPage> searchMangaPage(String query, ProviderSearchFilters filters, {
    int offset = 0, int limit = 30, CancelToken? cancelToken,
  }) async {
    popularCalls.add((query, offset, limit));
    if (pendingPopular case final pending?) return pending.future;
    return ProviderMediaPage(items: initialPopular, nextOffset: initialPopular.length, hasMore: false);
  }

  @override
  Future<MangaLatestChapterPage> getLatestMangaPage({int offset = 0, int limit = 30}) async {
    latestCalls.add((offset, limit));
    if (pendingLatest case final pending?) return pending.future;
    return MangaLatestChapterPage(items: initialLatest, nextOffset: initialLatest.length, hasMore: false);
  }
}

class _Manager extends ExtensionManager {
  _Manager(this.source);
  final _Source source;
  @override
  List<AnimeWitcherProvider> build() => [source];
}

typedef _Appearance = ({Locale locale, double scale, bool dark});

class _Fixture {
  _Fixture(this.wide) : appearance = ValueNotifier((locale: Locale(wide ? 'en' : 'ar'), scale: 1.0, dark: true));
  final bool wide;
  final ValueNotifier<_Appearance> appearance;
  final source = _Source();
  final opened = <MultimediaItem>[];
  final frames = <String>[];
  final geometry = <String>[];
  late final GoRouter router;
  late final ProviderContainer container;
  late final ThemeData dark = AppTheme.createDarkTheme(null);
  late final ThemeData light = AppTheme.createLightTheme(null);
  Size get originalSize => wide ? const Size(1280, 620) : const Size(390, 620);

  Finder get home => find.byKey(_home);
  Finder get grid => find.descendant(of: home, matching: find.byType(SliverGrid));
  Finder get scrollable => find.descendant(of: home, matching: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down));
  Finder get cards => find.descendant(of: grid, matching: find.byType(MultimediaCard));
  Finder get first => find.byKey(ValueKey<String>('manga-home-${source.initialPopular.first.url}'));
  ScrollPosition position(WidgetTester t) => t.state<ScrollableState>(scrollable).position;
  SliverGrid config(WidgetTester t) => t.widget<SliverGrid>(grid);
  RenderSliverGrid render(WidgetTester t) => t.renderObject<RenderSliverGrid>(grid);

  Future<void> mount(WidgetTester t) async {
    final platform = debugDefaultTargetPlatformOverride;
    final highlight = FocusManager.instance.highlightStrategy;
    final visibility = VisibilityDetectorController.instance.updateInterval;
    final fallback = artworkFallbackEnabled.value;
    final unreachable = malArtworkUnreachable.value;
    final quality = highQualityArtwork.value;
    final lowRam = artworkUsesLowRamAndroid;
    debugDefaultTargetPlatformOverride = wide ? TargetPlatform.android : TargetPlatform.iOS;
    FocusManager.instance.highlightStrategy = wide ? FocusHighlightStrategy.alwaysTraditional : FocusHighlightStrategy.alwaysTouch;
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
    artworkFallbackEnabled.value = false;
    malArtworkUnreachable.value = false;
    highQualityArtwork.value = false;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = originalSize;
    final oldCacheSize = imageCache.maximumSize;
    final oldCacheBytes = imageCache.maximumSizeBytes;
    router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, _) => const MangaHomeScreen()),
      GoRoute(path: '/manga-details', builder: (_, state) {
        final item = (state.extra! as MangaDetailsRouteExtra).item;
        if (opened.isEmpty || !identical(opened.last, item)) opened.add(item);
        return Scaffold(body: Center(child: Text('Opened ${item.title}')));
      }),
    ]);
    container = ProviderContainer(overrides: [
      storageServiceProvider.overrideWithValue(MemoryStorageService()),
      extensionManagerProvider.overrideWith(() => _Manager(source)),
    ]);
    addTearDown(() {
      router.dispose();
      container.dispose();
      appearance.dispose();
      t.view.reset();
      debugDefaultTargetPlatformOverride = platform;
      FocusManager.instance.highlightStrategy = highlight;
      VisibilityDetectorController.instance.updateInterval = visibility;
      artworkFallbackEnabled.value = fallback;
      malArtworkUnreachable.value = unreachable;
      highQualityArtwork.value = quality;
      configureArtworkMemoryClass(lowRamAndroid: lowRam);
      imageCache.maximumSize = oldCacheSize;
      imageCache.maximumSizeBytes = oldCacheBytes;
    });
    await t.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: ValueListenableBuilder<_Appearance>(
        valueListenable: appearance,
        builder: (_, visual, _) => MaterialApp.router(
          routerConfig: router,
          debugShowCheckedModeBanner: false,
          locale: visual.locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: visual.dark ? dark : light,
          builder: (context, child) => RepaintBoundary(
            key: _frame,
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(
                navigationMode: wide ? NavigationMode.directional : NavigationMode.traditional,
                textScaler: TextScaler.linear(visual.scale),
              ),
              child: child!,
            ),
          ),
        ),
      ),
    ));
    await t.pumpAndSettle();
    expect(find.byType(MangaHomeScreen), findsOneWidget);
    expect(source.popularCalls, [('', 0, 30)]);
    expect(source.latestCalls, [(0, 30)]);
    expect(find.byType(LatestMangaChaptersSection), findsOneWidget);
    expect(grid, findsOneWidget);
  }

  void verifyGrid(WidgetTester t, List<MultimediaItem> items) {
    final sliver = render(t);
    final layout = config(t).gridDelegate.getLayout(sliver.constraints) as SliverGridRegularTileLayout;
    final count = (layout.crossAxisCount * 2).clamp(0, items.length);
    expect(config(t).delegate.estimatedChildCount, count);
    // The supplied grid still lays out real child geometry; this assertion
    // uses the same public grid delegate but no production probe counter.
    expect(sliver.geometry!.scrollExtent, closeTo(layout.computeMaxScrollOffset(count), .01));
    final mounted = t.widgetList<MultimediaCard>(cards).toList();
    for (final card in mounted) {
      expect(items.take(count).any((item) => card.title == item.title), isTrue);
    }
  }

  String actualGeometry(WidgetTester t) {
    final sliver = render(t);
    final mounted = <String>[];
    for (final element in cards.evaluate()) {
      final card = element.widget as MultimediaCard;
      final finder = find.byKey(card.key!);
      final rect = t.getRect(finder);
      mounted.add('${card.key}:$rect:${finder.hitTestable().evaluate().isNotEmpty}');
    }
    return '${position(t).pixels.toStringAsFixed(4)}:${position(t).maxScrollExtent.toStringAsFixed(4)}:${sliver.constraints.crossAxisExtent}:${sliver.geometry!.scrollExtent}:${config(t).delegate.estimatedChildCount}:${mounted.join('|')}';
  }

  Future<void> capture(WidgetTester t) async {
    final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
    frames.add((await t.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return sha256.convert(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes)).toString();
      } finally {
        image.dispose();
      }
    }))!);
  }

  Future<void> nearEnd(WidgetTester t) async {
    final scroll = position(t);
    expect(scroll.maxScrollExtent, greaterThan(60));
    scroll.jumpTo(scroll.maxScrollExtent - 40);
    await t.pumpAndSettle();
    expect(cards.hitTestable(), findsWidgets);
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

  for (final wide in [false, true]) {
    testWidgets('Manga Home popular grid scroll work (wide=$wide)', (t) async {
      final f = _Fixture(wide);
      await f.mount(t);
      await f.nearEnd(t);
      f.verifyGrid(t, f.source.initialPopular);
      final position = f.position(t);
      final sliver = f.render(t);
      final children = f.config(t).delegate;
      final width = sliver.constraints.crossAxisExtent;
      final extent = position.maxScrollExtent;
      final a = position.pixels;
      final b = a + 20;
      expect(a, greaterThanOrEqualTo(0));
      expect(b, lessThan(extent));
      f.geometry.add(f.actualGeometry(t));
      await f.capture(t);

      var events = 0;
      var configs = 0;
      var delegates = 0;
      var probes = 0;
      void observeScroll() => events++;
      position.addListener(observeScroll);
      final oldPrint = debugPrint;
      try {
        debugPrint = (message, {wrapWidth}) {
          if (message == 'MANGA_HOME_GRID_LAYOUT_PROBE') {
            probes++;
          } else {
            oldPrint(message, wrapWidth: wrapWidth);
          }
        };
        for (var i = 0; i < 60; i++) {
          final before = f.config(t);
          final target = i.isEven ? b : a;
          position.jumpTo(target);
          await t.pump(const Duration(milliseconds: 16));
          final after = f.config(t);
          if (!identical(before, after)) configs++;
          if (!identical(before.gridDelegate, after.gridDelegate)) delegates++;
          expect(after.delegate, same(children));
          expect(f.render(t), same(sliver));
          expect(f.render(t).constraints.crossAxisExtent, width);
          expect(f.position(t), same(position));
          expect(position.pixels, closeTo(target, .01));
          expect(position.maxScrollExtent, closeTo(extent, .01));
          f.verifyGrid(t, f.source.initialPopular);
          // Record every mounted/visible cohort and actual layout. The test
          // does not demand that naturally entering/leaving rows stay mounted.
          f.geometry.add(f.actualGeometry(t));
          if (i % 9 == 0 || i == 59) await f.capture(t);
        }
      } finally {
        debugPrint = oldPrint;
        position.removeListener(observeScroll);
      }
      expect(events, 60);
      expect(configs, _stock ? 60 : 0);
      expect(delegates, _stock ? 60 : 0);
      if (_instrumented) expect(probes, _stock ? 60 : 0);
      expect(f.frames.toSet().length, greaterThan(1));
      expect(f.source.popularCalls, [('', 0, 30)]);
      expect(f.source.latestCalls, [(0, 30)]);
      final traceFrames = f.frames.length;
      final traceGeometry = f.geometry.length;

      // A real width/orientation change must compute new layout and count.
      // Neither the actual sliver nor the existing navigation is replaced.
      final beforeResize = f.config(t);
      t.view.physicalSize = wide ? const Size(900, 740) : const Size(844, 390);
      await t.pumpAndSettle();
      expect(f.config(t), isNot(same(beforeResize)));
      expect(f.render(t), same(sliver));
      expect(f.render(t).constraints.crossAxisExtent, isNot(width));
      f.verifyGrid(t, f.source.initialPopular);
      await f.nearEnd(t);
      f.geometry.add(f.actualGeometry(t));
      await f.capture(t);
      t.view.physicalSize = f.originalSize;
      await t.pumpAndSettle();
      await f.nearEnd(t);
      f.verifyGrid(t, f.source.initialPopular);
      expect(f.render(t).constraints.crossAxisExtent, width);
      f.geometry.add(f.actualGeometry(t));
      await f.capture(t);

      // Inherited appearance is independent of a scroll-only cache hit.
      // Quality/tier do not change grid geometry; existing artwork children
      // remain subscribed to their own inputs. This no-network fixture uses
      // the same on-device missing-art placeholder in each mode.
      final original = f.appearance.value;
      f.appearance.value = (locale: Locale(wide ? 'ar' : 'en'), scale: 1.4, dark: false);
      highQualityArtwork.value = true;
      if (wide) configureArtworkMemoryClass(lowRamAndroid: true);
      await t.pumpAndSettle();
      // Enlarged headings obtain their Text from a LayoutBuilder. In the
      // wide fixture the header can be above the lazily measured viewport
      // after a locale change. Return to the top before looking up even the
      // keyed section; viewport traversal excludes a fully offscreen sliver.
      f.position(t).jumpTo(0);
      await t.pumpAndSettle();
      final header = find.byKey(const ValueKey<String>('manga-popular-header'));
      final expectedTitle = wide ? 'الأكثر قراءة' : 'Most read';
      if (header.evaluate().isEmpty) {
        await t.scrollUntilVisible(header, 100, scrollable: f.scrollable, maxScrolls: 12);
        await t.pumpAndSettle();
      }
      expect(header, findsOneWidget);
      expect(AppLocalizations.of(t.element(header))!.localeName, wide ? 'ar' : 'en');
      expect(t.widget<HomeSectionHeader>(header).title, expectedTitle);
      await t.ensureVisible(header);
      await t.pumpAndSettle();
      final heading = find.descendant(of: header, matching: find.text(expectedTitle));
      expect(heading.hitTestable(), findsOneWidget);
      await f.capture(t);
      await f.nearEnd(t);
      f.verifyGrid(t, f.source.initialPopular);
      f.geometry.add(f.actualGeometry(t));
      await f.capture(t);
      f.appearance.value = original;
      highQualityArtwork.value = false;
      await t.pumpAndSettle();

      // Hold refresh with the previous catalogue visible. Accept a new
      // title at the same URL and independently accept the latest rail.
      f.position(t).jumpTo(0);
      await t.pumpAndSettle();
      f.source.pendingPopular = Completer<ProviderMediaPage>();
      f.source.pendingLatest = Completer<MangaLatestChapterPage>();
      unawaited(t.state<RefreshIndicatorState>(find.byType(RefreshIndicator)).show());
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      await t.pump(const Duration(milliseconds: 16));
      expect(f.source.popularCalls, [('', 0, 30), ('', 0, 30)]);
      expect(f.source.latestCalls, [(0, 30), (0, 30)]);
      expect(t.widget<MultimediaCard>(f.first).title, f.source.initialPopular.first.title);
      expect(t.widget<LatestMangaChaptersSection>(find.byType(LatestMangaChaptersSection)).items.first.manga.title, f.source.initialLatest.first.manga.title);
      await f.capture(t);
      final revised = _popular(updated: true);
      expect(revised.first.url, f.source.initialPopular.first.url);
      f.source.pendingPopular!.complete(ProviderMediaPage(items: revised, nextOffset: revised.length, hasMore: false));
      await t.pumpAndSettle();
      expect(t.widget<MultimediaCard>(f.first).title, revised.first.title);
      expect(t.widget<LatestMangaChaptersSection>(find.byType(LatestMangaChaptersSection)).items.first.manga.title, f.source.initialLatest.first.manga.title);
      f.verifyGrid(t, revised);
      await f.capture(t);
      final latest = _latest(updated: true);
      f.source.pendingLatest!.complete(MangaLatestChapterPage(items: latest, nextOffset: latest.length, hasMore: false));
      await t.pumpAndSettle();
      expect(t.widget<LatestMangaChaptersSection>(find.byType(LatestMangaChaptersSection)).items.first.manga.title, latest.first.manga.title);
      expect(t.widget<MultimediaCard>(f.first).title, revised.first.title);
      await t.ensureVisible(f.first);
      await t.pumpAndSettle();
      expect(f.first.hitTestable(), findsOneWidget);
      await f.capture(t);
      if (wide) {
        final node = t.widget<Focus>(find.descendant(of: f.first, matching: find.byWidgetPredicate((w) => w is Focus && w.focusNode != null)).first).focusNode!;
        node.requestFocus();
        await t.pumpAndSettle();
        expect(node.hasFocus, isTrue);
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
      } else {
        await t.tap(f.first);
      }
      await t.pumpAndSettle();
      expect(find.text('Opened ${revised.first.title}'), findsOneWidget);
      expect(f.opened, hasLength(1));
      expect(f.opened.single, same(revised.first));
      await f.capture(t);
      f.router.pop();
      await t.pumpAndSettle();
      expect(f.first.hitTestable(), findsOneWidget);
      expect(t.widget<MultimediaCard>(f.first).title, revised.first.title);
      expect(f.source.popularCalls, [('', 0, 30), ('', 0, 30)]);
      expect(f.source.latestCalls, [(0, 30), (0, 30)]);
      await f.capture(t);
      expect(t.takeException(), isNull);
      print('MANGA_HOME_GRID_SCROLL_WORK wide=$wide events=$events configs=$configs delegates=$delegates duplicate_layout_probes=${_instrumented ? probes : 'not-instrumented'} trace_frames=$traceFrames trace_geometry=$traceGeometry frames=${f.frames.join(',')} geometry=${sha256.convert(utf8.encode(f.geometry.join('\n')))}');
      await t.pumpWidget(const SizedBox.shrink());
    });
  }
}
