import 'package:animewitcher/core/widgets/m3_toast_overlay.dart';

import 'dart:async';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/navigation/app_layout_style.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/home/presentation/home_provider.dart';
import 'package:animewitcher/features/home/presentation/home_screen.dart';
import 'package:animewitcher/features/home/presentation/home_state.dart';
import 'package:animewitcher/features/home/presentation/widgets/news_card.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/news/presentation/news_list_screen.dart';
import 'package:animewitcher/features/onboarding/first_run_setup_screen.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/app_navigation_bars.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../support/memory_storage_service.dart';

const _area = ValueKey<String>('news-pagination-frame');
final _route = find.byType(NewsListScreen);
final _grid = find.descendant(of: _route, matching: find.byType(GridView));
final _scroll = find.descendant(of: _route, matching: find.byType(Scrollable));

final class _FakeLauncher extends UrlLauncherPlatform {
  _FakeLauncher([this.result]);
  final Future<bool> Function(int attempt)? result;
  final urls = <String>[];

  @override
  Null get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    urls.add(url);
    expect(options.mode, PreferredLaunchMode.externalApplication);
    return result?.call(urls.length) ?? true;
  }
}

final class _SignedOut extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

final class _EmptyHistory extends ContinueWatchingNotifier {
  @override
  List<HistoryItem> build() => const <HistoryItem>[];

  @override
  Future<void> refreshFromServer() async {}
}

final class _HomeNews extends HomeData {
  _HomeNews(this.seed);
  final List<NewsItem> seed;

  @override
  HomeState build() =>
      HomeSuccess(const {'Trending': <MultimediaItem>[]}, news: seed);
}

final class _Call {
  _Call(this.offset, this.limit);

  final int offset;
  final int limit;
  final response = Completer<ProviderNewsPage>();

  void finish(List<NewsItem> items, {int next = 0, bool more = false}) {
    response.complete(
      ProviderNewsPage(items: items, nextOffset: next, hasMore: more),
    );
  }

  void fail() => response.completeError(StateError('offline fixture failure'));
}

final class _Source extends AnimeWitcherProvider {
  final calls = <_Call>[];

  @override
  String get packageName => 'fixture.news';

  @override
  String get name => 'News fixture';

  @override
  String get mainUrl => 'https://news.fixture.invalid';

  @override
  String get version => '1';

  @override
  List<String> get languages => const ['ar'];

  @override
  Set<ProviderType> get supportedTypes => const {ProviderType.anime};

  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async => const {};

  @override
  Future<ProviderNewsPage> getNewsPage({int offset = 0, int limit = 20}) {
    final call = _Call(offset, limit);
    calls.add(call);
    return call.response.future;
  }

  @override
  Future<MultimediaItem> getDetails(String url) async =>
      throw StateError('Unexpected fixture details call');

  @override
  Future<List<StreamResult>> loadStreams(String url) async => const [];

  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async => const [];
}

NewsItem _article(String id, String edition) => NewsItem(
  id: id,
  title: 'خبر $id · $edition',
  imageUrl: '',
  newsUrl: 'https://news.fixture.invalid/$id/$edition',
);

List<NewsItem> _series(String prefix, int size) => [
  for (var i = 0; i < size; i++) _article('$prefix$i', 'edition'),
];

Future<void> _mount(
  WidgetTester tester,
  _Source source,
  List<NewsItem> seed, {
  bool handset = false,
  bool openList = true,
}) async {
  final oldPlatform = debugDefaultTargetPlatformOverride;
  final oldVisibility = VisibilityDetectorController.instance.updateInterval;
  debugDefaultTargetPlatformOverride = handset
      ? TargetPlatform.iOS
      : TargetPlatform.android;
  VisibilityDetectorController.instance.updateInterval = Duration.zero;
  tester.view.physicalSize = handset
      ? const Size(390, 844)
      : const Size(1400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    debugDefaultTargetPlatformOverride = oldPlatform;
    VisibilityDetectorController.instance.updateInterval = oldVisibility;
    tester.view.reset();
  });

  final storage = MemoryStorageService()
    ..settings[FirstRunSetup.storageKey] = 'done'
    ..settings[AppLayoutStyleNotifier.storageKey] =
        AppLayoutStyle.sideRail.name;
  final container = ProviderContainer(
    overrides: [
      storageServiceProvider.overrideWithValue(storage),
      extensionManagerProvider.overrideWithValue([source]),
      activeProviderProvider.overrideWithValue(source),
      animeWitcherAccountControllerProvider.overrideWith(_SignedOut.new),
      continueWatchingProvider.overrideWith(_EmptyHistory.new),
      homeDataProvider.overrideWith(() => _HomeNews(seed)),
      mangaHasOwnTabProvider.overrideWithValue(false),
      deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
    ],
  );
  final router = container.read(appRouterProvider);
  addTearDown(() {
    router.dispose();
    container.dispose();
  });
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        routerConfig: router,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData.dark(),
        builder: (context, child) => RepaintBoundary(
          key: _area,
          child: M3ToastOverlay(child: child!),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(find.byType(HomeScreen), findsOneWidget);
  if (!openList) return;
  await _openNewsFromShell(tester);
  await tester.pumpAndSettle();
  expect(_route, findsOneWidget);
  expect(_grid, findsOneWidget);
  expect(Directionality.of(tester.element(_grid)), TextDirection.rtl);
}

Future<void> _openNewsFromShell(WidgetTester tester) async {
  final entry = find.descendant(
    of: find.byType(AppSideRail),
    matching: find.byIcon(Icons.newspaper_rounded),
  );
  await tester.tap(entry.hitTestable());
  await tester.pump();
}

_FakeLauncher _installLauncher([Future<bool> Function(int attempt)? result]) {
  final previous = UrlLauncherPlatform.instance;
  final isolated = _FakeLauncher(result);
  UrlLauncherPlatform.instance = isolated;
  addTearDown(() => UrlLauncherPlatform.instance = previous);
  return isolated;
}

ScrollPosition _position(WidgetTester tester) =>
    tester.state<ScrollableState>(_scroll).position;

List<NewsItem> _allCards(WidgetTester tester) {
  final context = tester.element(_grid);
  final delegate =
      tester.widget<GridView>(_grid).childrenDelegate
          as SliverChildBuilderDelegate;
  return [
    for (var index = 0; index < delegate.childCount!; index++)
      if (delegate.builder(context, index) case NewsCard(:final item)) item,
  ];
}

Future<void> _append(WidgetTester tester, _Source source, int offset) async {
  final count = source.calls.length;
  final scroll = _position(tester);
  if (scroll.pixels != 0) scroll.jumpTo(0);
  scroll.jumpTo(scroll.maxScrollExtent);
  await tester.pump(const Duration(milliseconds: 50));
  expect(source.calls, hasLength(count + 1));
  expect(source.calls.last.offset, offset);
  expect(source.calls.last.limit, 20);
  // The lazy grid can defer mounting its new last row, particularly while
  // correcting the viewport after a refresh that shortened the feed.
  final context = tester.element(_grid);
  final delegate =
      tester.widget<GridView>(_grid).childrenDelegate
          as SliverChildBuilderDelegate;
  final tail = delegate.builder(context, delegate.childCount! - 1);
  expect(tail, isA<Padding>());
  expect((tail as Padding).child, isA<Center>());
  expect((tail.child! as Center).child, isA<CircularProgressIndicator>());
}

Future<void> _pull(WidgetTester tester, _Source source) async {
  final count = source.calls.length;
  final scroll = _position(tester);
  if (scroll.pixels != 0) scroll.jumpTo(0);
  await tester.pump();
  final rect = tester.getRect(_grid);
  await tester.dragFrom(
    Offset(rect.center.dx, rect.top + 200),
    const Offset(0, 420),
  );
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(source.calls, hasLength(count + 1));
  expect(source.calls.last.offset, 0);
  expect(source.calls.last.limit, 20);
  expect(find.byType(RefreshProgressIndicator), findsOneWidget);
}

Future<String> _frame(WidgetTester tester) async {
  await tester.pumpAndSettle();
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_area),
  );
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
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
  testWidgets('news page appends retain unchanged mounted cards', (tester) async {
    tester.view.physicalSize = const Size(1800, 1500);
    tester.view.devicePixelRatio = 1;
    final oldPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() {
      tester.view.reset();
      debugDefaultTargetPlatformOverride = oldPlatform;
    });
    final source = _Source();
    final seed = <NewsItem>[
      NewsItem(id: 'dated', title: 'خبر حديث', imageUrl: '',
        newsUrl: 'https://news.fixture.invalid/dated', animeId: 'linked-anime',
        publishedAt: DateTime.now().subtract(const Duration(hours: 2, minutes: 25))),
      NewsItem(id: 'future', title: 'خبر قادم', imageUrl: '',
        newsUrl: 'https://news.fixture.invalid/future',
        publishedAt: DateTime(2099, 6, 15, 12)),
    ];
    final rows = <NewsItem>[...seed];
    final opened = <NewsItem>[];
    final linked = <NewsItem>[];
    final otherOpened = <NewsItem>[];
    final otherLinked = <NewsItem>[];
    Future<ProviderNewsPage> load(int offset, int limit) => source.getNewsPage(offset: offset, limit: limit);
    Widget app({required Locale locale, required void Function(NewsItem)? onOpen, required void Function(NewsItem)? onAnimeTap}) => MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData.dark(),
      builder: (context, child) => RepaintBoundary(key: _area, child: child!),
      home: NewsListScreen(initialItems: seed, initialNextOffset: 20,
        loadPage: load, onOpen: onOpen, onAnimeTap: onAnimeTap),
    );
    Finder row(NewsItem item) => find.byWidgetPredicate((w) => w is NewsCard && identical(w.item, item));
    await tester.pumpWidget(app(locale: const Locale('ar'), onOpen: opened.add, onAnimeTap: linked.add));
    await tester.pumpAndSettle();
    expect(_grid, findsOneWidget);
    expect(Directionality.of(tester.element(_grid)), TextDirection.rtl);
    expect(find.text('منذ ساعتين'), findsOneWidget);
    expect(tester.getRect(row(seed[0])).center.dx, greaterThan(tester.getRect(row(seed[1])).center.dx));
    expect(source.calls, isEmpty);
    final frames = <String>[await _frame(tester)];
    final pendingCounts = <int>[];
    final settledCounts = <int>[];
    final oldHook = debugOnRebuildDirtyWidget;
    try {
      for (var i = 0; i < 3; i++) {
        final mounted = <Element>{for (final item in rows) tester.element(row(item))};
        final geometry = <NewsItem, Rect>{for (final item in rows) item: tester.getRect(row(item))};
        var count = 0;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          oldHook?.call(element, builtOnce);
          if (mounted.contains(element)) count++;
        };
        await tester.tap(find.text('تحميل المزيد').hitTestable());
        await tester.pump(const Duration(milliseconds: 16));
        pendingCounts.add(count);
        expect(source.calls, hasLength(i + 1));
        expect(source.calls.last.offset, (i + 1) * 20);
        expect(source.calls.last.limit, 20);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        count = 0;
        final added = _article('append$i', 'edition');
        source.calls.last.finish([added], next: (i + 2) * 20, more: true);
        await tester.pumpAndSettle();
        settledCounts.add(count);
        for (final item in rows) {
          expect(mounted, contains(tester.element(row(item))));
          expect(tester.getRect(row(item)), geometry[item]);
        }
        expect(_position(tester).pixels, 0);
        expect(row(added), findsOneWidget);
        rows.add(added);
        expect(find.byType(NewsCard), findsNWidgets(rows.length));
        frames.add(await _frame(tester));
      }
    } finally {
      debugOnRebuildDirtyWidget = oldHook;
    }
    debugPrint('NEWS_FEED_CARD_CACHE pending=$pendingCounts settled=$settledCounts frames=${frames.join(",")}');
    const baseline = bool.fromEnvironment('NEWS_FEED_CARD_CACHE_BASELINE');
    expect(pendingCounts, baseline ? [2, 3, 4] : [0, 0, 0]);
    expect(settledCounts, baseline ? [2, 3, 4] : [0, 0, 0]);
    expect(frames.toSet(), hasLength(4));

    final retired = tester.widget<NewsCard>(row(seed[0]));
    await tester.tap(find.text('تحميل المزيد').hitTestable());
    await tester.pump();
    final corrected = _article('dated', 'corrected');
    source.calls.last.finish([corrected]);
    await tester.pumpAndSettle();
    expect(row(seed[0]), findsNothing);
    expect(row(corrected), findsOneWidget);
    retired.onOpen!();
    retired.onAnimeTap!();
    expect(opened, isEmpty);
    expect(linked, isEmpty);
    await tester.tap(find.text(corrected.title));
    await tester.pumpAndSettle();
    expect(opened, [corrected]);
    debugPrint('NEWS_FEED_CARD_CORRECTED ${await _frame(tester)}');

    // Same seed/load identity, latest handlers and inherited locale still win.
    await tester.pumpWidget(app(locale: const Locale('en'), onOpen: otherOpened.add, onAnimeTap: otherLinked.add));
    await tester.pumpAndSettle();
    expect(Directionality.of(tester.element(_grid)), TextDirection.ltr);
    expect(tester.getRect(row(corrected)).center.dx, lessThan(tester.getRect(row(seed[1])).center.dx));
    expect(row(corrected), findsOneWidget);
    expect(tester.widget<NewsCard>(row(corrected)).onOpen, isNotNull);
    await tester.tap(find.text(corrected.title));
    await tester.pumpAndSettle();
    expect(otherOpened, [corrected]);
    expect(opened, [corrected]);
    tester.widget<NewsCard>(row(corrected)).onAnimeTap!();
    expect(otherLinked, [corrected]);
    await tester.pumpWidget(app(locale: const Locale('en'), onOpen: otherOpened.add, onAnimeTap: null));
    await tester.pumpAndSettle();
    expect(tester.widget<NewsCard>(row(corrected)).onAnimeTap, isNull);
    expect(source.calls, hasLength(4));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    '283 Home News does not advertise an external tap for a linkless headline',
    (t) async {
      final launcher = _installLauncher();
      final source = _Source();
      const article = NewsItem(
        id: 'missing',
        title: 'خبر بلا رابط خارجي',
        imageUrl: '',
        animeId: 'series-A',
      );
      await _mount(t, source, [article], handset: true, openList: false);
      final card = find.byType(NewsCard);
      expect(card, findsOneWidget);
      final headlineTap = t
          .widgetList<InkWell>(
            find.descendant(of: card, matching: find.byType(InkWell)),
          )
          .first;
      debugPrint('DISC283 linklessHomeTap=${headlineTap.onTap != null}');
      expect(headlineTap.onTap, isNull);
      expect(find.byTooltip('فتح الأنمي'), findsOneWidget);
      await t.tap(find.text(article.title));
      await t.pumpAndSettle();
      expect(launcher.urls, isEmpty);
      expect(source.calls, isEmpty);
    },
  );

  testWidgets(
    '284 a valid Home News link rejected by the OS gives an in-app explanation',
    (t) async {
      final launcher = _installLauncher((_) async => false);
      final source = _Source();
      final article = _article('unopened', 'original');
      await _mount(t, source, [article], handset: true, openList: false);
      await t.tap(find.text(article.title));
      await t.pumpAndSettle();
      final notice = find.text('تعذّر فتح رابط الخبر.');
      debugPrint(
        'DISC284 failureNotice=${notice.evaluate().length} urls=${launcher.urls}',
      );
      expect(launcher.urls, [article.newsUrl]);
      expect(notice.hitTestable(), findsOneWidget);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(source.calls, isEmpty);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '285 news failure action retries the same external article and clears after success',
    (t) async {
      final launcher = _installLauncher((request) async => request == 2);
      final source = _Source();
      final article = _article('retry', 'original');
      await _mount(t, source, [article], handset: true, openList: false);
      await t.tap(find.text(article.title));
      await t.pumpAndSettle();
      final retry = find
          .descendant(
            of: find.byType(M3ToastOverlay),
            matching: find.text('إعادة المحاولة'),
          )
          .hitTestable();
      expect(retry, findsOneWidget);
      await t.tap(retry);
      await t.pumpAndSettle();
      expect(launcher.urls, [article.newsUrl, article.newsUrl]);
      expect(find.text('تعذّر فتح رابط الخبر.'), findsNothing);
      expect(source.calls, isEmpty);
    },
  );

  testWidgets(
    '286 full News catches a launcher exception without crashing or blanking the feed',
    (t) async {
      final launcher = _installLauncher(
        (_) async => throw PlatformException(code: 'fixture-launch-error'),
      );
      final source = _Source();
      final article = _article('throw', 'original');
      await _mount(t, source, [article]);
      await t.tap(find.text(article.title));
      await t.pumpAndSettle();
      expect(launcher.urls, [article.newsUrl]);
      expect(find.byType(NewsListScreen), findsOneWidget);
      expect(find.text(article.title), findsOneWidget);
      expect(find.text('تعذّر فتح رابط الخبر.').hitTestable(), findsOneWidget);
      expect(find.textContaining('fixture-launch-error'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '287 rapid repeated taps cannot dispatch two external launches while the first is unresolved',
    (t) async {
      final pending = Completer<bool>();
      final launcher = _installLauncher((_) => pending.future);
      final source = _Source();
      final article = _article('pending', 'original');
      await _mount(t, source, [article]);
      await t.tap(find.text(article.title));
      await t.pump();
      await t.tap(find.text(article.title));
      await t.pump();
      debugPrint('DISC287 unresolvedNativeCalls=${launcher.urls.length}');
      pending.complete(true);
      await t.pumpAndSettle();
      expect(launcher.urls, [article.newsUrl]);
      expect(find.text('تعذّر فتح رابط الخبر.'), findsNothing);
    },
  );

  testWidgets(
    '288 result from a closed News route cannot display launch feedback in Home',
    (t) async {
      final pending = Completer<bool>();
      final launcher = _installLauncher((_) => pending.future);
      final source = _Source();
      final article = _article('cancelled', 'original');
      await _mount(t, source, [article]);
      await t.tap(find.text(article.title));
      await t.pump();
      expect(launcher.urls, [article.newsUrl]);
      await t.tap(find.byType(AppBackButton).hitTestable());
      await t.pumpAndSettle();
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byType(NewsListScreen), findsNothing);
      pending.complete(false);
      await t.pumpAndSettle();
      expect(find.text('تعذّر فتح رابط الخبر.'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '289 backing out of the first page and reopening News ignores the old failed fetch',
    (t) async {
      final source = _Source();
      await _mount(t, source, const [], openList: false);
      await _openNewsFromShell(t);
      await t.pump(const Duration(milliseconds: 450));
      expect(source.calls.map((call) => call.offset), [0]);
      await t.tap(find.byType(AppBackButton).hitTestable());
      await t.pumpAndSettle();
      expect(find.byType(HomeScreen), findsOneWidget);
      await _openNewsFromShell(t);
      await t.pump(const Duration(milliseconds: 450));
      expect(source.calls.map((call) => call.offset), [0, 0]);
      final fresh = _article('current', 'live');
      source.calls[1].finish([fresh]);
      await t.pumpAndSettle();
      source.calls[0].fail();
      await t.pumpAndSettle();
      expect(find.text(fresh.title).hitTestable(), findsOneWidget);
      expect(find.text('تعذّر تحميل الأخبار'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'a failed manual refresh keeps articles and can immediately retry the refresh',
    (tester) async {
      final source = _Source();
      final seed = _series('seed', 16);
      await _mount(tester, source, seed);
      await _pull(tester, source);
      source.calls.last.fail();
      await tester.pumpAndSettle();
      expect(_allCards(tester), seed);
      expect(find.text('تعذّر تحديث الأخبار'), findsOneWidget);
      final retry = find.descendant(
        of: find.byKey(const ValueKey('news-refresh-notice')),
        matching: find.byTooltip('إعادة المحاولة'),
      );
      await tester.tap(retry);
      await tester.pump();
      expect(source.calls.map((call) => call.offset), [0, 0]);
      final fresh = _series('fresh', 3);
      source.calls.last.finish(fresh);
      await tester.pumpAndSettle();
      expect(_allCards(tester), fresh);
    },
  );

  testWidgets(
    'side-rail News retries only the failed page without removing earlier articles',
    (tester) async {
      final source = _Source();
      final seed = _series('seed', 16);
      await _mount(tester, source, seed);
      await _append(tester, source, 0);
      final firstPage = _series('page', 8);
      source.calls.last.finish(firstPage, next: 73, more: true);
      await tester.pumpAndSettle();
      await _append(tester, source, 73);
      source.calls.last.fail();
      await tester.pumpAndSettle();
      expect(_allCards(tester), [...seed, ...firstPage]);
      final retry = find.widgetWithText(
        TextButton,
        'إعادة محاولة تحميل المزيد',
      );
      _position(tester).jumpTo(_position(tester).maxScrollExtent);
      await tester.pumpAndSettle();
      expect(retry.hitTestable(), findsOneWidget);
      expect(source.calls.length, 2); // Scrolling has not issued a retry.
      await tester.tap(retry);
      await tester.pump();
      expect(source.calls.map((call) => call.offset), [0, 73, 73]);
      final recovered = _series('recovered', 2);
      source.calls.last.finish(recovered);
      await tester.pumpAndSettle();
      expect(_allCards(tester), [...seed, ...firstPage, ...recovered]);
      expect(retry, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Arabic Home News append preserves latest payload in first slot',
    (tester) async {
      final launcher = _FakeLauncher();
      final oldLauncher = UrlLauncherPlatform.instance;
      UrlLauncherPlatform.instance = launcher;
      addTearDown(() => UrlLauncherPlatform.instance = oldLauncher);

      final source = _Source();
      final start = _series('seed', 12);
      final seedLast = _article('seed1', 'seedLast');
      final seed = [start[0], start[1], seedLast, ...start.skip(2)];
      await _mount(tester, source, seed);
      expect(source.calls, isEmpty);
      expect(_allCards(tester), seed);
      final frames = [await _frame(tester)];
      final headerElement = tester.element(
        find.descendant(of: _route, matching: find.byType(AppPageAppBar)),
      );
      final backdropElement = tester.element(
        find.descendant(
          of: _route,
          matching: find.byType(AppProgressiveHeaderBackdrop),
        ),
      );
      final previousRebuildHook = debugOnRebuildDirtyWidget;
      var headerRebuilds = 0;
      var backdropRebuilds = 0;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        previousRebuildHook?.call(element, builtOnce);
        if (identical(element, headerElement)) headerRebuilds++;
        if (identical(element, backdropElement)) backdropRebuilds++;
      };
      addTearDown(() => debugOnRebuildDirtyWidget = previousRebuildHook);

      // The reference expectation is maintained explicitly (not derived with
      // the production merge): old positions stay put, new IDs append once.
      final expected = [start[0], seedLast, ...start.skip(2)];
      for (var page = 0; page < 8; page++) {
        await _append(tester, source, page * 20);
        final added = _series('page${page}x', 18);
        final replacement = _article('seed0', 'replacement$page');
        final newLast = _article(added[0].id, 'newLast$page');
        source.calls.last.finish(
          [_article('seed0', 'old$page'), ...added, newLast, replacement],
          next: (page + 1) * 20,
          more: true,
        );
        await tester.pumpAndSettle();
        expected[0] = replacement;
        expected.addAll([newLast, ...added.skip(1)]);
        expect(_allCards(tester), expected);
      }
      expect(_allCards(tester), hasLength(156));

      await _append(tester, source, 160);
      source.calls.last.finish(const [], next: 180, more: true);
      await tester.pumpAndSettle();
      expect(_allCards(tester), expected);
      _position(tester).jumpTo(0);
      frames.add(await _frame(tester));
      final first = find.widgetWithText(NewsCard, expected.first.title);
      final second = find.widgetWithText(NewsCard, expected[1].title);
      expect(
        tester.getRect(first).center.dx,
        greaterThan(tester.getRect(second).center.dx),
      );
      await tester.tap(first.hitTestable());
      await tester.pumpAndSettle();
      expect(launcher.urls, [expected.first.newsUrl]);

      await _append(tester, source, 180);
      source.calls.last.fail();
      await tester.pumpAndSettle();
      expect(_allCards(tester), expected);
      await _pull(tester, source);
      source.calls.last.fail();
      await tester.pumpAndSettle();
      expect(_allCards(tester), expected);
      _position(tester).jumpTo(_position(tester).maxScrollExtent);
      await tester.pumpAndSettle();
      expect(
        source.calls,
        hasLength(11),
      ); // Scrolling alone must not retry a failed page.
      _position(tester).jumpTo(0);
      frames.add(await _frame(tester));

      final fresh = _series('fresh', 14);
      final refreshDuplicate = _article(fresh[2].id, 'freshLatest');
      await _pull(tester, source);
      source.calls.last.finish(
        [...fresh.take(3), refreshDuplicate, ...fresh.skip(3)],
        next: 320,
        more: true,
      );
      await tester.pumpAndSettle();
      expect(_allCards(tester), [
        ...fresh.take(3),
        refreshDuplicate,
        ...fresh.skip(3),
      ]);
      frames.add(await _frame(tester));

      // A refresh finishing while an append is pending replaces the old list.
      // The later append must normalize and merge that refreshed list, not
      // write into the prior owned feed.
      await _append(tester, source, 320);
      final pending = source.calls.last;
      await _pull(tester, source);
      final latest = _series('latest', 10);
      final lastDuplicate = _article(latest[2].id, 'latestLast');
      source.calls.last.finish(
        [...latest.take(3), lastDuplicate, ...latest.skip(3)],
        next: 400,
        more: true,
      );
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(milliseconds: 250));
      expect(_allCards(tester), [
        ...latest.take(3),
        lastDuplicate,
        ...latest.skip(3),
      ]);
      final article = _article('appended', 'fromPending');
      pending.finish([article], next: 340);
      await tester.pumpAndSettle();
      expect(_allCards(tester), [
        ...latest.take(2),
        lastDuplicate,
        ...latest.skip(3),
        article,
      ]);
      frames.add(await _frame(tester));

      expect(source.calls.map((c) => c.offset), [
        0,
        20,
        40,
        60,
        80,
        100,
        120,
        140,
        160,
        180,
        0,
        0,
        320,
        0,
      ]);
      debugPrint('C26_NEWS_RENDER ${frames.join(",")}');
      debugPrint(
        'NEWS_FEED_HEADER requests=${source.calls.length} '
        'header=$headerRebuilds backdrop=$backdropRebuilds',
      );
      const measuringStock = bool.fromEnvironment('AW_NEWS_HEADER_STOCK');
      expect(headerRebuilds, measuringStock ? greaterThan(0) : 0);
      expect(backdropRebuilds, measuringStock ? greaterThan(0) : 0);
      await tester.tap(find.byType(AppBackButton).hitTestable());
      await tester.pumpAndSettle();
      expect(_route, findsNothing);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
