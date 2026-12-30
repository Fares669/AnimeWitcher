import 'dart:async';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/search/presentation/search_screen.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_header_bar.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/animated_sort_menu_button.dart';
import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _stock = bool.fromEnvironment('SEARCH_SCROLL_ADMISSION_BASELINE');
const _frame = ValueKey('search-scroll-admission-frame');
const _query = 'حارس السماء';
const _nextQuery = 'رحلة جديدة';
const _retry = 'إعادة محاولة تحميل المزيد';

MultimediaItem _item(String scope, int id) => MultimediaItem(
  title: 'عمل $scope $id',
  url: '/catalog/$scope/$id',
  posterUrl: '',
  provider: 'fixture',
  contentType: MultimediaContentType.anime,
);

ProviderMediaPage _page(
  String scope, int offset, int count, {required bool more}
) => ProviderMediaPage(
  items: [for (var i = offset; i < offset + count; i++) _item(scope, i)],
  nextOffset: offset + count,
  hasMore: more,
);

typedef _Call = ({
  String query,
  int offset,
  String sort,
  Completer<ProviderMediaPage> reply,
});

final class _Catalog extends WitanimeProvider {
  _Catalog() : super((_, {cancelToken}) async {
    throw StateError('Uncontrolled catalogue request');
  });
  final calls = <_Call>[];

  @override
  Future<ProviderMediaPage> searchPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) {
    final response = Completer<ProviderMediaPage>();
    calls.add((query: query, offset: offset, sort: filters.sort, reply: response));
    return response.future;
  }

  @override
  Future<List<MultimediaItem>> search(
    String query, {CancelToken? cancelToken}
  ) async => const [];
}

final class _Registry extends ExtensionManager {
  _Registry(this.source);
  final _Catalog source;
  @override
  List<AnimeWitcherProvider> build() => [source];
}

// Count every invocation at the real presentation/notifier boundary, then
// run the original notifier including its generation, state, retry, cursor
// and transport-window logic. No fake admission behavior or fake list state.
final class _CountedPager extends PagedSearchNotifier {
  int automaticCalls = 0;
  int retryCalls = 0;

  @override
  Future<void> loadMore({bool retry = false}) {
    if (retry) {
      retryCalls++;
    } else {
      automaticCalls++;
    }
    return super.loadMore(retry: retry);
  }
}

class _Route {
  _Route(this.tv);
  final bool tv;
  final catalog = _Catalog();
  late final ProviderContainer container;
  final pager = _CountedPager();
  final samples = <String, int>{};
  final frames = <String>[];

  SearchAggregateState get state => container.read(searchPagedResultsProvider);
  List<int> get offsets => catalog.calls.map((c) => c.offset).toList();

  Future<void> mount(WidgetTester t) async {
    final platform = debugDefaultTargetPlatformOverride;
    final fallback = artworkFallbackEnabled.value;
    final highlight = FocusManager.instance.highlightStrategy;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    artworkFallbackEnabled.value = false;
    FocusManager.instance.highlightStrategy = tv
        ? FocusHighlightStrategy.alwaysTraditional
        : FocusHighlightStrategy.alwaysTouch;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = tv ? const Size(1024, 600) : const Size(390, 844);
    addTearDown(() {
      t.view.reset();
      debugDefaultTargetPlatformOverride = platform;
      artworkFallbackEnabled.value = fallback;
      FocusManager.instance.highlightStrategy = highlight;
    });
    container = ProviderContainer(overrides: [
      activeProviderProvider.overrideWithValue(catalog),
      extensionManagerProvider.overrideWith(() => _Registry(catalog)),
      storageServiceProvider.overrideWithValue(MemoryStorageService()),
      deviceProfileProvider.overrideWith((_) async => DeviceProfile(isTv: tv)),
      searchPagedResultsProvider.overrideWith(() => pager),
    ]);
    addTearDown(container.dispose);
    container.read(searchQueryProvider.notifier).set(_query);
    await t.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('ar'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: AppTheme.createDarkTheme(null).copyWith(platform: TargetPlatform.android),
        builder: (context, child) => RepaintBoundary(
          key: _frame,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: tv,
              navigationMode: tv ? NavigationMode.directional : NavigationMode.traditional,
            ),
            child: child!,
          ),
        ),
        home: const SearchScreen(),
      ),
    ));
    await tick(t);
    expect(offsets, [0]);
    expect(catalog.calls.single.query, _query);
    catalog.calls.single.reply.complete(_page('old', 0, 30, more: true));
    await t.pumpAndSettle();
    expect(state.results.single.results, hasLength(30));
    expect(state.hasMore, isTrue);
    expect(offsets, [0]);
    expect(Directionality.of(t.element(find.byType(SearchScreen))), TextDirection.rtl);
    expect(find.byType(SearchHeaderBar), tv ? findsOneWidget : findsNothing);
    expect(position(t).maxScrollExtent, greaterThan(650));
  }

  ScrollPosition position(WidgetTester t) {
    final scroll = find.byWidgetPredicate(
      (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
    ).first;
    return t.state<ScrollableState>(scroll).position;
  }

  TextField field(WidgetTester t) =>
      t.widget<TextField>(find.byType(TextField));

  Finder card(String title) => find.byWidgetPredicate(
    (w) => w is MultimediaCard && w.title == title,
  );

  void expectHeader(WidgetTester t, bool under) {
    if (tv) return;
    final backdrop = t.widget<AppProgressiveHeaderBackdrop>(
      find.byType(AppProgressiveHeaderBackdrop),
    );
    expect(backdrop.blurEnabled?.value, under);
  }

  Future<void> tick(WidgetTester t) async {
    await t.pump();
    await t.pump(const Duration(milliseconds: 16));
  }

  Future<void> triggerAppend(WidgetTester t) async {
    final before = catalog.calls.length;
    final calls = pager.automaticCalls;
    final pos = position(t);
    pos.jumpTo(pos.maxScrollExtent - 30);
    await tick(t);
    expect(catalog.calls, hasLength(before + 1));
    expect(pager.automaticCalls, greaterThan(calls));
    expect(state.isLoadingMore, isTrue);
  }

  // Use actual attached viewport pixels and the production controller,
  // not direct calls to the pager. Each event meets the original <600
  // threshold, but the pager's own guard is currently guaranteed to refuse.
  Future<void> storm(WidgetTester t, String label) async {
    final pos = position(t);
    final origin = pos.maxScrollExtent - 160;
    final requests = catalog.calls.length;
    pos.jumpTo(origin);
    if (state.isLoading || state.isLoadingMore) {
      await tick(t);
    } else {
      await t.pumpAndSettle();
    }
    expect(position(t), same(pos));
    expect(pos.pixels, origin);
    final retryCalls = pager.retryCalls;
    final before = pager.automaticCalls;
    for (var i = 1; i <= 24; i++) {
      final next = origin + 2 * i;
      expect(next, lessThan(pos.maxScrollExtent));
      pos.jumpTo(next);
      expect(pos.extentAfter, lessThan(600));
      await t.pump(const Duration(milliseconds: 16));
    }
    final count = pager.automaticCalls - before;
    samples[label] = count;
    expect(count, _stock ? 24 : 0, reason: label);
    expect(pager.retryCalls, retryCalls);
    expect(catalog.calls, hasLength(requests), reason: 'no duplicate or automatic retry');
    expect(pos.pixels, origin + 48);
    expectHeader(t, true);
  }

  Future<void> capture(WidgetTester t) async {
    final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
    frames.add((await t.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return sha256.convert(bytes.buffer.asUint8List(
          bytes.offsetInBytes, bytes.lengthInBytes,
        )).toString();
      } finally {
        image.dispose();
      }
    }))!);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final fonts = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      fonts.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await fonts.load();
    await (FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    await AppProgressiveHeaderBackdrop.preload();
  });

  for (final tv in [false, true]) {
    testWidgets('Search scroll skips refused async appends (TV=$tv)', (t) async {
      final h = _Route(tv);
      await h.mount(t);
      final editor = h.field(t).controller!;
      final focus = h.field(t).focusNode!;
      if (tv) {
        // Real DPAD entry through the existing first-card owner.
        focus.requestFocus();
        await t.pump();
        expect(focus.hasPrimaryFocus, isTrue);
        await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await t.pumpAndSettle();
        final first = h.card('عمل old 0');
        expect(first.hitTestable(), findsOneWidget);
        final firstNode = t.widget<MultimediaCard>(first).focusNode;
        expect(firstNode?.hasPrimaryFocus, isTrue);

        // The wide search toolbar is centred, unlike the first RTL poster.
        // CardsWrapper uses ordinary directional traversal for arrows: move
        // along the real first row to the tile beneath the editor, then Up.
        // Do not programmatically return focus or assume that Up from the
        // outermost poster can reach a control outside its horizontal beam.
        final editorRect = t.getRect(find.byType(TextField));
        final firstRect = t.getRect(first);
        final firstRow = <({int index, Rect rect})>[];
        for (var i = 0; i < 30; i++) {
          final card = h.card('عمل old $i');
          if (card.hitTestable().evaluate().isEmpty) break;
          final rect = t.getRect(card);
          if ((rect.center.dy - firstRect.center.dy).abs() > 0.5) break;
          firstRow.add((index: i, rect: rect));
        }
        expect(firstRow.length, greaterThan(2));
        final aligned = firstRow.reduce((a, b) =>
            (a.rect.center.dx - editorRect.center.dx).abs() <=
                (b.rect.center.dx - editorRect.center.dx).abs()
            ? a
            : b);
        expect(aligned.index, greaterThan(0));
        expect(aligned.rect.center.dx, inExclusiveRange(editorRect.left, editorRect.right));
        for (var i = 1; i <= aligned.index; i++) {
          final dx = firstRow[i].rect.center.dx - firstRow[i - 1].rect.center.dx;
          expect(dx.abs(), greaterThan(1));
          await t.sendKeyEvent(dx < 0
              ? LogicalKeyboardKey.arrowLeft
              : LogicalKeyboardKey.arrowRight);
          await t.pumpAndSettle();
          final focused = FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<MultimediaCard>();
          expect(focused?.title, 'عمل old $i');
          expect(focus.hasFocus, isFalse);
        }
        await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await t.pumpAndSettle();
        expect(focus.hasPrimaryFocus, isTrue);
        expect(h.field(t).focusNode, same(focus));
        expect(h.field(t).controller, same(editor));
        expect(editor.text, _query);
        expect(h.offsets, [0]);
        focus.unfocus();
        await t.pumpAndSettle();
      }
      h.position(t).jumpTo(16);
      await t.pumpAndSettle();
      h.expectHeader(t, true);
      expect(h.offsets, [0]);
      h.position(t).jumpTo(0);
      await t.pumpAndSettle();
      h.expectHeader(t, false);
      await h.capture(t);

      await h.triggerAppend(t);
      expect(h.offsets, [0, 30]);
      await h.storm(t, 'append-held');
      expect(find.byType(AnimePosterShimmer), findsWidgets);
      await h.capture(t);
      final original = h.state.results.single.results;
      h.catalog.calls[1].reply.completeError(StateError('held append failed'));
      await t.pumpAndSettle();
      expect(h.state.loadMoreFailed, isTrue);
      expect(h.state.results.single.results, same(original));
      await h.storm(t, 'append-failed');
      await h.capture(t);
      final retry = find.text(_retry);
      expect(retry, findsOneWidget);
      await t.ensureVisible(retry);
      await t.pumpAndSettle();
      expect(retry.hitTestable(), findsOneWidget);
      await t.tap(retry);
      await h.tick(t);
      expect(h.pager.retryCalls, 1);
      expect(h.offsets, [0, 30, 30]);
      await h.storm(t, 'retry-held');
      await h.capture(t);
      h.catalog.calls[2].reply.complete(_page('old', 30, 30, more: true));
      await t.pumpAndSettle();
      expect(h.state.results.single.results, hasLength(60));
      expect(h.state.hasMore, isTrue);
      expect(h.offsets, [0, 30, 30]);
      await h.triggerAppend(t);
      expect(h.offsets, [0, 30, 30, 60]);
      h.catalog.calls[3].reply.complete(_page('old', 60, 4, more: false));
      await t.pumpAndSettle();
      expect(h.state.results.single.results, hasLength(64));
      expect(h.state.hasMore, isFalse);
      await h.storm(t, 'exhausted');
      await h.capture(t);
      h.position(t).jumpTo(0);
      await t.pumpAndSettle();
      h.expectHeader(t, false);
      await h.capture(t);

      // A real sort command retains the previous posters while page zero is
      // pending. Scrolling those posters still must not start an append.
      await t.tap(find.byType(AnimatedSortMenuButton));
      await t.pumpAndSettle();
      final sort = find.text('الاسم من ي إلى أ');
      expect(sort.hitTestable(), findsOneWidget);
      await t.tap(sort);
      await t.pump();
      await t.pump(const Duration(milliseconds: 450));
      expect(h.offsets, [0, 30, 30, 60, 0]);
      expect(h.catalog.calls[4].sort, 'name_desc');
      expect(h.state.isLoading, isTrue);
      expect(h.state.results.single.results, hasLength(64));
      await h.storm(t, 'reload-held');
      await h.capture(t);

      // Query retirement exercises the real notifier's request window.
      // A newly accepted page must admit pagination even after all of the
      // previous query's refusal states, and an obsolete result stays absent.
      await t.enterText(find.byType(TextField), _nextQuery);
      await t.testTextInput.receiveAction(TextInputAction.search);
      await h.tick(t);
      expect(h.catalog.calls, hasLength(6));
      expect(h.catalog.calls[5].query, _nextQuery);
      expect(h.state.results, isEmpty);
      h.catalog.calls[4].reply.complete(_page('retired', 0, 30, more: true));
      h.catalog.calls[5].reply.complete(_page('new', 0, 30, more: true));
      await t.pumpAndSettle();
      expect(h.state.results.single.results.map((item) => item.title),
        [for (var i = 0; i < 30; i++) 'عمل new $i']);
      expect(h.field(t).controller, same(editor));
      expect(h.field(t).focusNode, same(focus));
      expect(editor.text, _nextQuery);
      focus.unfocus();
      await t.pumpAndSettle();
      await h.triggerAppend(t);
      expect(h.offsets, [0, 30, 30, 60, 0, 0, 30]);
      await h.storm(t, 'replacement-held');
      await h.capture(t);
      h.catalog.calls[6].reply.complete(_page('new', 30, 4, more: false));
      await t.pumpAndSettle();
      expect(h.state.results.single.results, hasLength(34));
      expect(h.state.hasMore, isFalse);
      expect(h.state.results.single.results.last.title, 'عمل new 33');
      expect(h.pager.retryCalls, 1);
      expect(h.catalog.calls.map((c) => c.query),
        [_query, _query, _query, _query, _query, _nextQuery, _nextQuery]);
      await h.capture(t);
      expect(h.frames.toSet().length, greaterThan(5));
      expect(t.takeException(), isNull);
      debugPrint('SEARCH_SCROLL_ADMISSION_WORK tv=$tv stock=$_stock '
          'noOpCalls=${h.samples} '
          'total=${h.samples.values.fold(0, (sum, n) => sum + n)} '
          'offsets=${h.offsets} retries=${h.pager.retryCalls}');
      debugPrint('SEARCH_SCROLL_ADMISSION_FRAMES tv=$tv hashes=${h.frames.join(",")}');
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump();
    });
  }
}
