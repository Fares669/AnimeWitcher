import 'dart:async';
import 'dart:collection';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/more/presentation/global_statistics_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';
import 'package:animewitcher/shared/widgets/cards_wrapper.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:animewitcher/shared/widgets/native_details_warmup.dart';
import 'package:animewitcher/shared/widgets/thumbnail_error_placeholder.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../../support/memory_storage_service.dart';

const _stock = bool.fromEnvironment('RANKING_CARD_PRESENTATION_BASELINE');
const _rank = AnimeWitcherGlobalRanking.all;
const _frame = ValueKey('ranking-presentation-frame');
const _details = ValueKey('ranking-opened-details');
const _count = 6;

class _VirtualItem extends MultimediaItem {
  _VirtualItem() : super(title: 'عنوان متغير', url: 'https://example.test/virtual', posterUrl: '', tmdbId: 45);
  String currentUrl = 'https://example.test/virtual';
  @override
  String get url => currentUrl;
}

class _VirtualSync extends MapBase<String, String> {
  final data = <String, String>{'awMalScore': '6.1'};
  @override
  Iterable<String> get keys => data.keys;
  @override
  String? operator [](Object? key) => data[key];
  @override
  void operator []=(String key, String value) => data[key] = value;
  @override
  void clear() => data.clear();
  @override
  String? remove(Object? key) => data.remove(key);
}

MultimediaItem _plain(int index, {Map<String, String>? sync}) => MultimediaItem(
  title: 'عنوان الترتيب $index',
  url: 'https://example.test/rank/$index',
  posterUrl: '',
  tmdbId: index + 1,
  contentType: MultimediaContentType.anime,
  syncData: sync,
);

typedef _Request = ({int offset, int limit, Completer<ProviderMediaPage> response});

class _Provider extends AnimeWitcherNativeProvider {
  _Provider(StorageService storage) : super(
    Dio()..interceptors.add(InterceptorsWrapper(onRequest: (request, handler) =>
      handler.reject(DioException(requestOptions: request)))),
    SettingsRepository(storage),
  );

  final requests = <_Request>[];

  @override
  Future<ProviderMediaPage> getGlobalRankingPage(
    AnimeWitcherGlobalRanking ranking, {
    int offset = 0,
    int limit = animeWitcherRankingPageSize,
  }) {
    if (ranking != _rank) throw StateError('Unexpected fixture ranking $ranking');
    final response = Completer<ProviderMediaPage>();
    requests.add((offset: offset, limit: limit, response: response));
    return response.future;
  }

  void accept(List<MultimediaItem> items, {required int next, required bool more}) {
    requests.last.response.complete(ProviderMediaPage(items: items, nextOffset: next, hasMore: more));
  }

  void fail() => requests.last.response.completeError(StateError('fixture ranking append unavailable'));
  List<int> get offsets => requests.map((r) => r.offset).toList();
}

class _Fixture {
  _Fixture(this.english, this.reduced);
  final bool english;
  final bool reduced;
  final storage = MemoryStorageService();
  late final provider = _Provider(storage);
  final sync = <String, String>{'englishTitle': 'Artwork lookup', 'awEnglishTitle': 'Original display', 'awMalScore': '7.1'};
  final mangaSync = <String, String>{'mangaId': 'conflicting-id'};
  final virtual = _VirtualItem();
  final virtualSync = _VirtualSync();
  late final rows = [
    _plain(0),
    _plain(1, sync: <String, String>{'awMalScore': '7.2'}),
    _plain(2, sync: sync),
    MultimediaItem(title: 'عمل مانغا', url: 'https://animewitcher.com/manga/rank-fixture',
      posterUrl: '', provider: 'AnimeWitcher', contentType: MultimediaContentType.manga, tmdbId: 40,
      syncData: mangaSync),
    virtual,
    _plain(5, sync: virtualSync),
    _plain(6),
  ];
  final opened = <DetailsRouteExtra>[];
  final hashes = <String>[];
  late final GoRouter router;

  Finder get grid => find.byKey(PageStorageKey<String>('global-ranking-${_rank.queryType}'));
  Finder card(int index) => find.byKey(ValueKey((_rank, index, rows[index].url)));
  Finder wrapper(int index) => find.descendant(of: card(index), matching: find.byType(CardsWrapper));
  Finder retry(bool failed) => find.text(english
    ? (failed ? 'Try again' : 'Load more')
    : (failed ? 'إعادة المحاولة' : 'تحميل المزيد')).hitTestable();

  MultimediaCard config(WidgetTester t, int index) => t.widget<MultimediaCard>(card(index));
  FocusNode focus(WidgetTester t, int index) => t.widget<Focus>(
    find.descendant(of: wrapper(index), matching: find.byType(Focus)).first,
  ).focusNode!;

  Future<void> frames(WidgetTester t) async {
    await t.pump(const Duration(milliseconds: 16));
    await t.pump(const Duration(milliseconds: 120));
  }

  Future<void> mount(WidgetTester t) async {
    final platform = debugDefaultTargetPlatformOverride;
    final highlight = FocusManager.instance.highlightStrategy;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    t.view.physicalSize = const Size(390, 1000);
    t.view.devicePixelRatio = 1;
    final warmup = NativeDetailsWarmupCoordinator(prefetch: (_) async {}, isReady: (_) => true);
    router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, _) => const GlobalStatisticsScreen()),
      GoRoute(path: '/details', builder: (_, state) {
        final extra = state.extra! as DetailsRouteExtra;
        if (!opened.contains(extra)) opened.add(extra);
        return Scaffold(body: Center(child: Text(extra.item.url, key: _details)));
      }),
    ]);
    addTearDown(() {
      warmup.dispose();
      router.dispose();
      t.view.reset();
      debugDefaultTargetPlatformOverride = platform;
      FocusManager.instance.highlightStrategy = highlight;
    });
    await t.pumpWidget(ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        activeProviderProvider.overrideWithValue(provider),
        nativeDetailsWarmupCoordinatorProvider.overrideWithValue(warmup),
      ],
      child: MaterialApp.router(
        routerConfig: router,
        locale: Locale(english ? 'en' : 'ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null).copyWith(platform: TargetPlatform.android),
        builder: (context, child) => RepaintBoundary(key: _frame, child: MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced, navigationMode: NavigationMode.traditional),
          child: child!,
        )),
      ),
    ));
    await frames(t);
    expect(provider.offsets, [0]);
    provider.accept(rows.take(_count).toList(), next: 24, more: true);
    await frames(t);
    // The real ranking fills its viewport, automatically admitting this
    // second page. Hold and then fail it so Retry is a real footer action.
    await frames(t);
    expect(provider.offsets, [0, 24]);
    provider.fail();
    await t.pumpAndSettle();
    expect(retry(true), findsOneWidget);
    expect(Directionality.of(t.element(grid)), english ? TextDirection.ltr : TextDirection.rtl);
    for (var i = 0; i < _count; i++) {
      expect(card(i).hitTestable(), findsOneWidget);
      expect(wrapper(i), findsOneWidget);
      expect(config(t, i).heroTag, heroTagWithId('global-ranking-${_rank.queryType}', rows[i], i, dashed: true));
    }
    final first = t.getCenter(card(0)).dx;
    final second = t.getCenter(card(1)).dx;
    expect(english ? first < second : first > second, isTrue);
    expect(config(t, 2).catalogRating?.score, 7.1);
    expect(t.widget<CardsWrapper>(wrapper(3)).onLongPress, isNull);
  }

  Future<void> capture(WidgetTester t) async {
    final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
    hashes.add((await t.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return sha256.convert(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes)).toString();
      } finally { image.dispose(); }
    }))!);
  }
}

class _Trace {
  _Trace(WidgetTester t, this.f)
      : cards = [for (var i = 0; i < _count; i++) t.element(f.card(i))],
        wrappers = [for (var i = 0; i < _count; i++) t.element(f.wrapper(i))],
        geometry = [for (var i = 0; i < _count; i++) t.getRect(f.card(i))];
  final _Fixture f;
  final List<Element> cards;
  final List<Element> wrappers;
  final List<Rect> geometry;
  final totalCards = List<int>.filled(_count, 0);
  final totalWrappers = List<int>.filled(_count, 0);
  int edges = 0;

  Future<void> edge(WidgetTester t, Future<void> Function() operation) async {
    final cardBuilds = List<int>.filled(_count, 0);
    final wrapperBuilds = List<int>.filled(_count, 0);
    final original = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      original?.call(element, builtOnce);
      final cardIndex = cards.indexOf(element);
      if (cardIndex >= 0) cardBuilds[cardIndex]++;
      final wrapperIndex = wrappers.indexOf(element);
      if (wrapperIndex >= 0) wrapperBuilds[wrapperIndex]++;
    };
    try { await operation(); } finally { debugOnRebuildDirtyWidget = original; }
    final expected = [for (var i = 0; i < _count; i++) _stock || i >= 4 ? 1 : 0];
    expect(cardBuilds, expected);
    // On this admitted pointer path no row receives focus or hover changes.
    expect(wrapperBuilds, expected);
    for (var i = 0; i < _count; i++) {
      expect(t.element(f.card(i)), same(cards[i]));
      expect(t.element(f.wrapper(i)), same(wrappers[i]));
      expect(t.getRect(f.card(i)), geometry[i]);
      totalCards[i] += cardBuilds[i];
      totalWrappers[i] += wrapperBuilds[i];
    }
    edges++;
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
    final reduced = english;
    testWidgets('ranking retry and append retain unchanged mounted cards (english=$english reduced=$reduced)', (t) async {
      final f = _Fixture(english, reduced);
      await f.mount(t);
      final trace = _Trace(t, f);
      await f.capture(t);
      for (var attempt = 0; attempt < 4; attempt++) {
        await trace.edge(t, () async {
          await t.tap(f.retry(true));
          await f.frames(t);
          expect(find.byType(AnimePosterShimmer), findsNWidgets(3));
          expect(f.provider.offsets, [0, ...List.filled(attempt + 2, 24)]);
        });
        await f.capture(t);
        await trace.edge(t, () async {
          f.provider.fail();
          await t.pumpAndSettle();
          expect(f.retry(true), findsOneWidget);
        });
        await f.capture(t);
      }

      // A real duplicate-only response advances the cursor but changes no
      // existing title, and the original manual-continuation footer stays.
      await trace.edge(t, () async {
        await t.tap(f.retry(true));
        await f.frames(t);
        expect(find.byType(AnimePosterShimmer), findsNWidgets(3));
      });
      await f.capture(t);
      await trace.edge(t, () async {
        f.provider.accept([MultimediaItem(title: 'Duplicate ignored', url: f.rows.first.url,
          posterUrl: '')], next: 48, more: true);
        await t.pumpAndSettle();
        expect(find.text('Duplicate ignored'), findsNothing);
        expect(f.retry(false), findsOneWidget);
      });
      await f.capture(t);
      await trace.edge(t, () async {
        await t.tap(f.retry(false));
        await f.frames(t);
        expect(find.byType(AnimePosterShimmer), findsNWidgets(3));
      });
      await f.capture(t);
      expect(f.provider.offsets, [0, ...List.filled(6, 24), 48]);
      expect(f.provider.requests.every((r) => r.limit == 24), isTrue);
      debugPrint('RANKING_CARD_PRESENTATION_WORK english=$english reduced=$reduced stock=$_stock '
        'edges=${trace.edges} cards=${trace.totalCards} wrappers=${trace.totalWrappers} requests=${f.provider.offsets}');

      // Mutations during the admitted append must invalidate exactly their
      // own ordinary visual inputs. Also keep a dynamic URL item and virtual
      // sync map on the old direct path; the former retires its original key.
      final staleKey = f.card(4);
      final oldVirtualKey = configKeyFor(f.rows[4], 4);
      expect(staleKey, findsOneWidget);
      final oldVirtual = t.element(staleKey);
      final oldManga = t.element(f.card(3));
      final oldMutable = t.element(f.card(2));
      f.sync['awEnglishTitle'] = 'Updated display';
      f.sync['awMalScore'] = '9.1';
      f.sync['malId'] = '88';
      f.mangaSync['mangaId'] = 'rank-fixture';
      f.virtual.currentUrl = 'https://example.test/virtual-new';
      f.virtualSync['awMalScore'] = '8.2';
      final acceptedCards = List<int>.filled(_count, 0);
      final acceptedWrappers = List<int>.filled(_count, 0);
      final newCards = <Key?, int>{};
      final before = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        before?.call(element, builtOnce);
        final cardIndex = trace.cards.indexOf(element);
        if (cardIndex >= 0) {
          acceptedCards[cardIndex]++;
        } else if (element.widget is MultimediaCard) {
          newCards.update(element.widget.key, (count) => count + 1, ifAbsent: () => 1);
        }
        final wrapperIndex = trace.wrappers.indexOf(element);
        if (wrapperIndex >= 0) acceptedWrappers[wrapperIndex]++;
      };
      try {
        f.provider.accept([f.rows[6]], next: 72, more: false);
        await t.pumpAndSettle();
      } finally {
        debugOnRebuildDirtyWidget = before;
      }
      expect(acceptedCards, [_stock ? 1 : 0, _stock ? 1 : 0, 1, 1, 0, 1]);
      expect(newCards, {configKeyFor(f.rows[4], 4): 1, configKeyFor(f.rows[6], 6): 1});
      expect(acceptedWrappers.take(2), List.filled(2, _stock ? 1 : 0));
      debugPrint('RANKING_CARD_PRESENTATION_ACCEPT english=$english reduced=$reduced stock=$_stock '
        'retained_cards=$acceptedCards retained_wrappers=$acceptedWrappers new_cards=${newCards.length}');
      expect(f.retry(true), findsNothing);
      expect(f.retry(false), findsNothing);
      expect(find.byType(AnimePosterShimmer), findsNothing);
      expect(f.card(6).hitTestable(), findsOneWidget);
      expect(t.element(f.card(0)), same(trace.cards[0]));
      expect(t.element(f.card(1)), same(trace.cards[1]));
      expect(t.element(f.card(2)), same(oldMutable));
      expect(t.element(f.card(3)), same(oldManga));
      expect(find.byKey(oldVirtualKey), findsNothing);
      expect(t.element(f.card(4)), isNot(same(oldVirtual)));
      expect(f.config(t, 2).catalogRating?.score, 9.1);
      expect(f.config(t, 2).malId, 88);
      expect(f.config(t, 2).lookupTitle, 'Artwork lookup');
      if (english) {
        // The missing-artwork label and the caption both use the current
        // English display title. Check each actual surface separately.
        final caption = find.descendant(
          of: f.card(2),
          matching: find.byWidgetPredicate((widget) => widget is Text &&
            widget.data == 'Updated display' && widget.maxLines == 1 &&
            widget.textAlign == TextAlign.left),
        );
        final placeholder = find.descendant(
          of: f.card(2), matching: find.byType(ThumbnailErrorPlaceholder),
        );
        expect(caption, findsOneWidget);
        expect(placeholder, findsOneWidget);
        expect(t.widget<ThumbnailErrorPlaceholder>(placeholder).label, 'Updated display');
        expect(find.descendant(of: placeholder, matching: find.text('Updated display')), findsOneWidget);
        expect(find.text('Original display'), findsNothing);
      }
      expect(f.config(t, 5).catalogRating?.score, 8.2);
      expect(t.widget<CardsWrapper>(f.wrapper(3)).onLongPress, isNotNull);
      expect(t.widget<CardsWrapper>(f.wrapper(3)).onKeyboardContextAction, isNotNull);
      for (var i = 0; i < _count; i++) {
        expect(t.getRect(f.card(i)), trace.geometry[i]);
        expect(f.config(t, i).heroTag, heroTagWithId('global-ranking-${_rank.queryType}', f.rows[i], i, dashed: true));
      }
      await f.capture(t);

      // Exercise a real focused card and spatial D-pad step, then the
      // existing typed route and CardFlight payload from that exact card.
      final first = f.focus(t, 0);
      final second = f.focus(t, 1);
      first.requestFocus();
      await t.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus, same(first));
      await t.sendKeyEvent(english ? LogicalKeyboardKey.arrowRight : LogicalKeyboardKey.arrowLeft);
      await t.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus, same(second));
      await f.capture(t);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(find.byKey(_details), findsOneWidget);
      expect(f.opened.single.item, same(f.rows[1]));
      expect(f.opened.single.flight, isNotNull);
      f.router.pop();
      await t.pumpAndSettle();
      expect(f.card(1), findsOneWidget);
      expect(f.focus(t, 1), same(second));
      await t.tap(f.card(4));
      await t.pumpAndSettle();
      expect(f.opened.last.item, same(f.virtual));
      expect(t.widget<Text>(find.byKey(_details)).data, f.virtual.currentUrl);
      f.router.pop();
      await t.pumpAndSettle();
      expect(f.provider.offsets, [0, ...List.filled(6, 24), 48]);
      expect(t.takeException(), isNull);
      debugPrint('RANKING_CARD_PRESENTATION_FRAMES english=$english reduced=$reduced hashes=${f.hashes.join(",")}');
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump();
    });
  }
}

Key configKeyFor(MultimediaItem item, int index) => ValueKey((_rank, index, item.url));
