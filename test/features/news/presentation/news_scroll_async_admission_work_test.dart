import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/home/presentation/widgets/news_card.dart';
import 'package:animewitcher/features/news/presentation/news_list_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _stock = bool.fromEnvironment('NEWS_SCROLL_ASYNC_BASELINE');
const _instrumented = bool.fromEnvironment('NEWS_SCROLL_ASYNC_PROBE');
const _frame = ValueKey('news-scroll-async-work-frame');
const _open = ValueKey('news-scroll-open');
const _scrollMarker = 'NEWS_SCROLL_ASYNC_DISPATCH';
const _entryMarker = 'NEWS_SCROLL_ASYNC_LOADER_ENTRY';

NewsItem _article(String id, String title) => NewsItem(
  id: id, title: title, imageUrl: '', newsUrl: 'https://news.fixture.invalid/$id',
);

List<NewsItem> _rows(String prefix) => [
  for (var i = 0; i < 24; i++) _article('$prefix-$i', '$prefix article $i'),
];

class _Call {
  _Call(this.offset, this.limit);
  final int offset;
  final int limit;
  final response = Completer<ProviderNewsPage>();

  void finish(List<NewsItem> rows, {required int next, required bool more}) => response.complete(
    ProviderNewsPage(items: rows, nextOffset: next, hasMore: more),
  );
  void fail() => response.completeError(StateError('Fixture offline'));
}

class _Source {
  final calls = <_Call>[];
  late final Future<ProviderNewsPage> Function(int, int) load = (offset, limit) {
    final call = _Call(offset, limit);
    calls.add(call);
    return call.response.future;
  };
  List<(int, int)> get requests => [for (final call in calls) (call.offset, call.limit)];
}

typedef _Feed = ({_Source source, List<NewsItem> seed, int cursor});
typedef _Work = ({int events, int dispatches, int entries});

class _Fixture {
  _Fixture(this.wide) {
    feed = ValueNotifier((source: source, seed: seed, cursor: 20));
  }
  final bool wide;
  final source = _Source();
  final seed = _rows('Initial');
  late final ValueNotifier<_Feed> feed;
  final opened = <NewsItem>[];
  final frames = <String>[];
  final geometry = <String>[];
  final work = <String, _Work>{};
  final admitted = <(int, int)>[];

  Finder get screen => find.byType(NewsListScreen);
  Finder get scroll => find.descendant(of: screen, matching: find.byType(Scrollable));
  Finder get spinner => find.descendant(of: screen, matching: find.byType(CircularProgressIndicator));
  Finder get retry => find.text(wide ? 'Retry loading more' : 'إعادة محاولة تحميل المزيد');
  Finder get more => find.text(wide ? 'Load more' : 'تحميل المزيد');
  Finder get cards => find.descendant(of: screen, matching: find.byType(NewsCard));
  Finder row(NewsItem item) => find.descendant(of: screen, matching: find.byWidgetPredicate((w) => w is NewsCard && identical(w.item, item)));
  ScrollPosition position(WidgetTester t) => t.state<ScrollableState>(scroll).position;

  Future<void> mount(WidgetTester t) async {
    final platform = debugDefaultTargetPlatformOverride;
    final highlight = FocusManager.instance.highlightStrategy;
    debugDefaultTargetPlatformOverride = wide ? TargetPlatform.android : TargetPlatform.iOS;
    FocusManager.instance.highlightStrategy = wide ? FocusHighlightStrategy.alwaysTraditional : FocusHighlightStrategy.alwaysTouch;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = wide ? const Size(1280, 720) : const Size(390, 844);
    addTearDown(() {
      feed.dispose();
      t.view.reset();
      debugDefaultTargetPlatformOverride = platform;
      FocusManager.instance.highlightStrategy = highlight;
    });
    await t.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: Locale(wide ? 'en' : 'ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: AppTheme.createDarkTheme(null),
      builder: (context, child) => RepaintBoundary(
        key: _frame,
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(navigationMode: wide ? NavigationMode.directional : NavigationMode.traditional),
          child: child!,
        ),
      ),
      home: Builder(builder: (context) => Scaffold(body: Center(child: TextButton(
        key: _open,
        onPressed: () => Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => ValueListenableBuilder<_Feed>(
          valueListenable: feed,
          builder: (context, current, _) => NewsListScreen(
            initialItems: current.seed,
            initialNextOffset: current.cursor,
            loadPage: current.source.load,
            refreshReplacesPagination: wide,
            onOpen: (item) {
              opened.add(item);
              Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => Scaffold(body: Center(child: Text('Opened ${item.title}')))));
            },
          ),
        ))),
        child: const Text('Open News'),
      )))),
    ));
    await t.pumpAndSettle();
    await t.tap(find.byKey(_open));
    await t.pumpAndSettle();
    expect(screen, findsOneWidget);
    expect(find.descendant(of: screen, matching: find.byType(wide ? GridView : ListView)), findsOneWidget);
    expect(Directionality.of(t.element(screen)), wide ? TextDirection.ltr : TextDirection.rtl);
    expect(row(seed.first).hitTestable(), findsOneWidget);
    expect(source.requests, isEmpty);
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

  String currentGeometry(WidgetTester t) {
    final p = position(t);
    final mounted = <String>[];
    for (final element in cards.evaluate()) {
      final item = (element.widget as NewsCard).item;
      final finder = row(item);
      mounted.add('${item.id}:${t.getRect(finder)}:${finder.hitTestable().evaluate().isNotEmpty}');
    }
    return '${p.pixels.toStringAsFixed(4)}:${p.maxScrollExtent.toStringAsFixed(4)}:${p.extentAfter.toStringAsFixed(4)}:${mounted.join('|')}';
  }

  Future<void> top(WidgetTester t, {bool spinning = false}) async {
    final p = position(t);
    if (p.pixels != p.minScrollExtent) p.jumpTo(p.minScrollExtent);
    await t.pump();
    if (spinning) {
      await t.pump(const Duration(milliseconds: 16));
    } else {
      await t.pumpAndSettle();
    }
  }

  Future<_Call> startAppend(WidgetTester t, _Source current, int cursor) async {
    await top(t);
    final p = position(t);
    expect(p.extentAfter, greaterThan(500));
    final count = current.calls.length;
    var dispatches = 0;
    var entries = 0;
    final oldPrint = debugPrint;
    try {
      debugPrint = (message, {wrapWidth}) {
        if (message == _scrollMarker) {
          dispatches++;
        } else if (message == _entryMarker) {
          entries++;
        } else {
          oldPrint(message, wrapWidth: wrapWidth);
        }
      };
      // Exactly one admitted real offset event. Capture its synchronous
      // dispatch/async entry, before any consequent viewport relayout.
      p.jumpTo(p.maxScrollExtent);
    } finally { debugPrint = oldPrint; }
    if (_instrumented) expect((dispatches, entries), (1, 1));
    admitted.add((dispatches, entries));
    await t.pump(const Duration(milliseconds: 50));
    expect(current.calls, hasLength(count + 1));
    expect(current.requests.last, (cursor, 20));
    return current.calls.last;
  }

  Future<void> nearTail(WidgetTester t) async {
    final p = position(t);
    // A variable-height lazy phone list can estimate its final extent until
    // actual tail rows have been laid out. Use the real post-layout extent,
    // not a guessed card height or an exact pre-append estimate.
    for (var i = 0; i < 12; i++) {
      final extent = p.maxScrollExtent;
      expect(extent, greaterThan(p.minScrollExtent + 100));
      final target = extent - 40;
      if ((p.pixels - target).abs() > .01) p.jumpTo(target);
      await t.pump(const Duration(milliseconds: 16));
      if ((p.maxScrollExtent - extent).abs() < .01 && (p.extentAfter - 40).abs() < .01) {
        expect(cards.hitTestable(), findsWidgets);
        return;
      }
    }
    fail('Could not settle the actual news tail geometry');
  }

  Future<void> trace(WidgetTester t, String phase, _Source current, List<(int, int)> expected) async {
    await nearTail(t);
    expect(current.requests, expected);
    if (phase == 'held') {
      expect(spinner, findsOneWidget);
    } else if (phase == 'error') {
      expect(retry, findsOneWidget);
    } else {
      expect(spinner, findsNothing);
      expect(retry, findsNothing);
      expect(more, findsNothing);
    }
    final p = position(t);
    final initial = p.pixels;
    var dispatches = 0;
    var entries = 0;
    var events = 0;
    void onEvent() => events++;
    p.addListener(onEvent);
    geometry.add('$phase:${currentGeometry(t)}');
    await capture(t);
    final oldPrint = debugPrint;
    try {
      debugPrint = (message, {wrapWidth}) {
        if (message == _scrollMarker) {
          dispatches++;
        } else if (message == _entryMarker) {
          entries++;
        } else {
          oldPrint(message, wrapWidth: wrapWidth);
        }
      };
      for (var i = 0; i < 60; i++) {
        // Always use actual current dimensions and stay strictly inside the
        // original 500pt pagination threshold. No fake scroll callbacks.
        final target = p.maxScrollExtent - (i.isEven ? 20 : 40);
        expect(target, isNot(p.pixels));
        expect(p.maxScrollExtent - target, lessThan(500));
        p.jumpTo(target);
        await t.pump(const Duration(milliseconds: 16));
        expect(position(t), same(p));
        expect(p.extentAfter, inInclusiveRange(0, 499));
        expect(current.requests, expected);
        geometry.add('$phase:${currentGeometry(t)}');
        if (i % 9 == 0 || i == 59) await capture(t);
      }
    } finally {
      debugPrint = oldPrint;
      p.removeListener(onEvent);
    }
    expect(events, 60);
    if (_instrumented) {
      expect(dispatches, 60);
      expect(entries, _stock ? 60 : 0);
    }
    expect(p.pixels, closeTo(initial, .01));
    work[phase] = (events: events, dispatches: dispatches, entries: entries);
    expect(t.takeException(), isNull);
  }

  Future<_Call> pull(WidgetTester t, _Source current, {bool appendHeld = false}) async {
    await top(t, spinning: appendHeld);
    final count = current.calls.length;
    final area = t.getRect(scroll);
    await t.dragFrom(Offset(area.center.dx, area.top + 180), const Offset(0, 420));
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(current.calls, hasLength(count + 1));
    expect(current.requests.last, (0, 20));
    expect(find.byType(RefreshProgressIndicator), findsOneWidget);
    return current.calls.last;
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
    await AppProgressiveHeaderBackdrop.preload();
  });

  for (final wide in [false, true]) {
    testWidgets('News scroll async admission work (wide snapshot=$wide)', (t) async {
      final f = _Fixture(wide);
      await f.mount(t);
      await f.capture(t);
      final first = await f.startAppend(t, f.source, 20);
      await f.trace(t, 'held', f.source, [(20, 20)]);
      first.fail();
      await t.pumpAndSettle();
      await f.trace(t, 'error', f.source, [(20, 20)]);

      // The actual retry remains available and retries the same cursor.
      f.position(t).jumpTo(f.position(t).maxScrollExtent);
      await t.pumpAndSettle();
      expect(f.retry.hitTestable(), findsOneWidget);
      if (wide) {
        final retryFocus = Focus.of(t.element(f.retry));
        retryFocus.requestFocus();
        await t.pumpAndSettle();
        expect(retryFocus.hasFocus, isTrue);
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
      } else {
        await t.tap(f.retry.hitTestable());
      }
      await t.pump(const Duration(milliseconds: 50));
      expect(f.source.requests, [(20, 20), (20, 20)]);
      final corrected = _article(f.seed.first.id, 'Corrected initial article');
      final appended = _article('appended', 'New appended article');
      f.source.calls.last.finish([corrected, appended], next: 40, more: false);
      await t.pumpAndSettle();
      await f.trace(t, 'exhausted', f.source, [(20, 20), (20, 20)]);
      await f.top(t);
      expect(f.row(corrected).hitTestable(), findsOneWidget);
      expect(f.row(f.seed.first), findsNothing);
      await f.capture(t);
      final traceFrames = f.frames.length;

      // Pull refresh reopens an exhausted cursor, so new scrolling can
      // issue a real load. No extra gating/cache state is introduced.
      final refreshed = _rows('Refreshed');
      final refresh = await f.pull(t, f.source);
      refresh.finish(refreshed, next: 60, more: true);
      await t.pumpAndSettle();
      expect(f.row(refreshed.first).hitTestable(), findsOneWidget);
      await f.capture(t);
      final pending = await f.startAppend(t, f.source, 60);
      final replacement = _rows('Replacement');
      final concurrentRefresh = await f.pull(t, f.source, appendHeld: true);
      expect(f.source.requests, [(20, 20), (20, 20), (0, 20), (60, 20), (0, 20)]);
      concurrentRefresh.finish(replacement, next: 100, more: true);
      await t.pump(const Duration(milliseconds: 300));
      await t.pump(const Duration(milliseconds: 16));
      expect(f.row(replacement.first).hitTestable(), findsOneWidget);
      final merged = _article(replacement.first.id, 'Merged continuation article');
      final late = _article('late-general', 'General continuation article');
      pending.finish([merged, late], next: 80, more: true);
      await t.pumpAndSettle();
      final acceptedFirst = wide ? replacement.first : merged;
      final rejectedFirst = wide ? merged : replacement.first;
      expect(f.row(acceptedFirst).hitTestable(), findsOneWidget);
      expect(f.row(rejectedFirst), findsNothing);
      final staleCard = t.widget<NewsCard>(f.row(acceptedFirst));
      await f.capture(t);
      // Snapshot refresh owns its new cursor; general News intentionally
      // permits the concurrent older append to merge and own its cursor.
      final retiring = await f.startAppend(t, f.source, wide ? 100 : 80);
      await f.nearTail(t);
      if (wide) {
        expect(f.row(late), findsNothing);
      } else {
        expect(f.row(late), findsOneWidget);
      }
      await f.top(t, spinning: true);

      // Source replacement retires the pending request and stale captured
      // row action. A new source still gets its own real scroll admission.
      final newSource = _Source();
      final newSeed = _rows('New source');
      f.feed.value = (source: newSource, seed: newSeed, cursor: 40);
      await t.pumpAndSettle();
      expect(f.row(newSeed.first).hitTestable(), findsOneWidget);
      expect(newSource.requests, isEmpty);
      final obsolete = _article('obsolete', 'Obsolete old feed article');
      retiring.finish([obsolete], next: 110, more: false);
      staleCard.onOpen!();
      await t.pumpAndSettle();
      expect(f.opened, isEmpty);
      expect(f.row(obsolete), findsNothing);
      expect(f.spinner, findsNothing);
      await f.capture(t);
      final newAppend = await f.startAppend(t, newSource, 40);
      final newest = _article('new-append', 'New source continuation');
      newAppend.finish([newest], next: 60, more: false);
      await t.pumpAndSettle();
      await f.nearTail(t);
      expect(f.row(newest), findsOneWidget);
      await f.top(t);
      expect(f.row(newSeed.first).hitTestable(), findsOneWidget);
      final headline = find.descendant(of: f.row(newSeed.first), matching: find.text(newSeed.first.title));
      expect(headline.hitTestable(), findsOneWidget);
      if (wide) {
        final headlineFocus = Focus.of(t.element(headline));
        headlineFocus.requestFocus();
        await t.pumpAndSettle();
        expect(headlineFocus.hasFocus, isTrue);
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
      } else {
        await t.tap(headline.hitTestable());
      }
      await t.pumpAndSettle();
      expect(find.text('Opened ${newSeed.first.title}'), findsOneWidget);
      expect(f.opened, [newSeed.first]);
      await f.capture(t);
      Navigator.of(t.element(find.text('Opened ${newSeed.first.title}'))).pop();
      await t.pumpAndSettle();
      expect(f.row(newSeed.first).hitTestable(), findsOneWidget);
      expect(newSource.requests, [(40, 20)]);
      expect(f.source.requests, [(20, 20), (20, 20), (0, 20), (60, 20), (0, 20), (wide ? 100 : 80, 20)]);
      await f.capture(t);
      await t.tap(find.byType(AppBackButton).hitTestable());
      await t.pumpAndSettle();
      expect(f.screen, findsNothing);
      expect(find.byKey(_open).hitTestable(), findsOneWidget);
      await f.capture(t);
      expect(t.takeException(), isNull);
      print('NEWS_SCROLL_ASYNC_WORK wide=$wide instrumented=$_instrumented work=${f.work} admitted=${_instrumented ? f.admitted : 'not-instrumented'} requests=${f.source.requests}/${newSource.requests} trace_frames=$traceFrames frames=${f.frames.join(',')} geometry=${sha256.convert(utf8.encode(f.geometry.join('\n')))}');
      await t.pumpWidget(const SizedBox.shrink());
    });
  }
}
