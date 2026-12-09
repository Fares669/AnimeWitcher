import 'dart:async';

import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/item_provider_resolution.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_comments_screen.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_anime_news.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_section_header.dart';
import 'package:animewitcher/features/home/presentation/widgets/news_card.dart';
import 'package:animewitcher/features/home/presentation/widgets/news_section.dart';
import 'package:animewitcher/features/news/presentation/news_list_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

ProviderNewsPage _page(
  String animeId, {
  int offset = 0,
  int count = 1,
  bool more = false,
}) => ProviderNewsPage(
  items: List.generate(count, (i) {
    final id = '$animeId-${offset + i}';
    return NewsItem(
      id: id,
      title: id,
      imageUrl: '',
      newsUrl: 'https://example.test/$id',
      animeId: animeId,
    );
  }),
  nextOffset: offset + 10,
  hasMore: more,
);

Widget _app(Widget body, {List<NavigatorObserver> observers = const []}) =>
    ProviderScope(
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        navigatorObservers: observers,
        home: Scaffold(body: body),
      ),
    );

class _NewsObserver extends NavigatorObserver {
  late Route<dynamic> topRoute;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    topRoute = route;
  }
}

class _FixtureCatalog extends AnimeWitcherNativeProvider {
  _FixtureCatalog() : super(Dio(), SettingsRepository(StorageService()));
  final ids = <String>[];

  @override
  Future<ProviderNewsPage> getAnimeNewsPage(
    String animeId, {
    int offset = 0,
  }) async {
    ids.add(animeId);
    return _page(animeId);
  }
}

class _NewsTraceController extends ScrollController {
  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _NewsTracePosition(
    physics: physics,
    context: context,
    oldPosition: oldPosition,
  );
}

class _NewsTracePosition extends ScrollPositionWithSingleContext {
  _NewsTracePosition({
    required super.physics,
    required super.context,
    super.oldPosition,
  });

  final _newsCallbacks = <VoidCallback, VoidCallback>{};
  int newsDispatches = 0;

  int get newsListeners => _newsCallbacks.length;

  @override
  void addListener(VoidCallback listener) {
    if (!listener.toString().contains('_scheduleVisibilityCheck')) {
      super.addListener(listener);
      return;
    }
    final wrapped = () {
      newsDispatches++;
      listener();
    };
    assert(!_newsCallbacks.containsKey(listener));
    _newsCallbacks[listener] = wrapped;
    super.addListener(wrapped);
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(_newsCallbacks.remove(listener) ?? listener);
  }
}

void main() {
  testWidgets('news preview only listens while waiting for visibility', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final scroller = _NewsTraceController();
    addTearDown(scroller.dispose);
    final mode = ValueNotifier((id: 'a', bounce: false));
    addTearDown(mode.dispose);
    final pending = {
      for (final id in ['a', 'b', 'c']) id: Completer<ProviderNewsPage>(),
    };
    final requests = <(String, int)>[];
    const stock = bool.fromEnvironment('AW_DETAILS06_STOCK');
    _NewsTracePosition active() => scroller.position as _NewsTracePosition;
    await tester.pumpWidget(
      _app(
        ValueListenableBuilder(
          valueListenable: mode,
          builder: (_, value, _) => SingleChildScrollView(
            controller: scroller,
            physics: value.bounce
                ? const BouncingScrollPhysics()
                : const ClampingScrollPhysics(),
            child: Column(
              children: [
                const SizedBox(height: 1600),
                DetailsAnimeNewsSection(
                  animeId: value.id,
                  animeTitle: value.id,
                  loadPage: (offset) {
                    requests.add((value.id, offset));
                    return pending[value.id]!.future;
                  },
                ),
                const SizedBox(height: 800),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(active().newsListeners, 1);
    expect(requests, isEmpty);
    final offscreen = active().newsDispatches;
    for (var n = 1; n <= 8; n++) {
      scroller.jumpTo(n.toDouble());
      await tester.pump();
    }
    expect(active().newsDispatches - offscreen, 8);
    expect(requests, isEmpty);

    scroller.jumpTo(1000);
    await tester.pump();
    expect(requests, [('a', 0)]);
    expect(active().newsListeners, stock ? 1 : 0);

    Future<int> storm(double start) async {
      final position = active();
      final before = position.newsDispatches;
      for (var n = 1; n <= 24; n++) {
        scroller.jumpTo(start + n);
        await tester.pump();
      }
      return position.newsDispatches - before;
    }

    final pendingDispatches = await storm(1000);
    expect(pendingDispatches, stock ? 24 : 0);
    expect(requests, [('a', 0)]);
    scroller.jumpTo(0);
    await tester.pump();
    mode.value = (id: 'b', bounce: false);
    await tester.pumpAndSettle();
    expect(active().newsListeners, 1);
    final previous = active();
    mode.value = (id: 'b', bounce: true);
    await tester.pumpAndSettle();
    expect(active(), isNot(same(previous)));
    expect(active().newsListeners, 1);
    expect(requests, [('a', 0)]);
    pending['a']!.complete(_page('stale'));
    await tester.pumpAndSettle();
    expect(find.byType(NewsSection), findsNothing);

    scroller.jumpTo(1000);
    await tester.pump();
    expect(requests, [('a', 0), ('b', 0)]);
    pending['b']!.complete(_page('fresh'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<NewsSection>(find.byType(NewsSection)).items.single.id,
      'fresh-0',
    );
    final ready = active();
    mode.value = (id: 'b', bounce: false);
    await tester.pumpAndSettle();
    expect(active(), isNot(same(ready)));
    expect(active().newsListeners, stock ? 1 : 0);
    final readyDispatches = await storm(1000);
    expect(readyDispatches, stock ? 24 : 0);
    expect(requests, [('a', 0), ('b', 0)]);

    scroller.jumpTo(0);
    await tester.pumpAndSettle();
    mode.value = (id: 'c', bounce: false);
    await tester.pumpAndSettle();
    expect(active().newsListeners, 1);
    scroller.jumpTo(1000);
    await tester.pump();
    expect(requests, [('a', 0), ('b', 0), ('c', 0)]);
    pending['c']!.completeError(StateError('fixture failure'));
    await tester.pumpAndSettle();
    expect(find.byType(NewsSection), findsNothing);
    final failedDispatches = await storm(1000);
    expect(failedDispatches, stock ? 24 : 0);
    expect(requests, [('a', 0), ('b', 0), ('c', 0)]);
    final mounted = active();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(mounted.newsListeners, 0);
    debugPrint(
      'DETAILS06_NEWS pending=$pendingDispatches '
      'ready=$readyDispatches failed=$failedDispatches',
    );
  });
  testWidgets('stable Details news avoids heading-only rail rebuilds', (
    tester,
  ) async {
    final heading = ValueNotifier('عنوان 0');
    addTearDown(heading.dispose);
    final requests = <int>[];
    final feed = _page('heading', count: 11);
    await tester.pumpWidget(
      _app(
        ValueListenableBuilder<String>(
          valueListenable: heading,
          builder: (_, title, _) => DetailsAnimeNewsSection(
            animeId: 'heading',
            animeTitle: title,
            loadPage: (offset) async {
              requests.add(offset);
              return feed;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(requests, [0]);
    final section = find.byType(NewsSection);
    expect(tester.widget<NewsSection>(section).items, hasLength(10));
    var builds = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is NewsSection) builds++;
    };
    try {
      for (var n = 1; n <= 8; n++) {
        heading.value = 'عنوان $n';
        await tester.pumpAndSettle();
        expect(find.text('عرض الكل'), findsOneWidget);
      }
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    debugPrint(
      'DETAILS0242 stable news rail builds over heading changes=$builds',
    );
    const stock = bool.fromEnvironment('AW_CYCLE0242_STOCK');
    expect(builds, stock ? 8 : 0);
    await tester.tap(find.text('عرض الكل'));
    await tester.pumpAndSettle();
    expect(find.text('أخبار عنوان 8'), findsOneWidget);
    expect(requests, [0]);
    final screen = tester.widget<NewsListScreen>(find.byType(NewsListScreen));
    expect(screen.initialItems, orderedEquals(feed.items));
    expect(screen.initialNextOffset, feed.nextOffset);
    expect(screen.initialHasMore, isFalse);
  });

  testWidgets('equivalent nonempty lookahead news keeps the rail stable', (
    tester,
  ) async {
    final requests = [
      for (var i = 0; i <= 10; i++) Completer<ProviderNewsPage>(),
    ];
    final offsets = <int>[];
    await tester.pumpWidget(
      _app(
        DetailsAnimeNewsSection(
          animeId: 'dup',
          animeTitle: 'عنوان الاختبار',
          loadPage: (offset) {
            offsets.add(offset);
            return requests[offset ~/ 10].future;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    requests.first.complete(_page('dup', count: 10, more: true));
    await tester.pumpAndSettle();
    final section = find.byType(NewsSection);
    expect(tester.widget<NewsSection>(section).items.first.title, 'dup-0');
    expect(find.text('عرض الكل'), findsNothing);
    var rebuilds = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is NewsSection) rebuilds++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    List<NewsItem> lastDuplicates = const [];
    for (var i = 1; i <= 8; i++) {
      lastDuplicates = _page('dup', count: 2, more: true).items;
      requests[i].complete(
        ProviderNewsPage(
          items: lastDuplicates,
          nextOffset: (i + 1) * 10,
          hasMore: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('عرض الكل'), findsNothing);
    }
    debugPrint('DETAILS0231 equivalent nonempty news rebuilds=$rebuilds');
    const stock = bool.fromEnvironment('AW_CYCLE0231_STOCK');
    expect(rebuilds, stock ? 8 : 0);

    const edited = NewsItem(
      id: 'dup-0',
      title: 'Revised story title',
      imageUrl: '',
      newsUrl: 'https://example.test/dup-0',
      animeId: 'dup',
    );
    requests[9].complete(
      const ProviderNewsPage(items: [edited], nextOffset: 100, hasMore: true),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<NewsSection>(section).items.first, same(edited));
    expect(find.text('عرض الكل'), findsNothing);
    requests[10].complete(_page('dup', offset: 100));
    await tester.pumpAndSettle();
    expect(offsets, [for (var i = 0; i <= 10; i++) i * 10]);
    await tester.tap(find.text('عرض الكل'));
    await tester.pumpAndSettle();
    final list = tester.widget<NewsListScreen>(find.byType(NewsListScreen));
    expect(list.initialItems, hasLength(11));
    expect(list.initialItems.first, same(edited));
    expect(list.initialItems[1], same(lastDuplicates[1]));
    expect(list.initialNextOffset, 110);
    expect(list.initialHasMore, isFalse);
  });

  testWidgets(
    'visible news rail does not rebuild for empty continuation pages',
    (tester) async {
      final deferred = [
        for (var i = 0; i <= 9; i++) Completer<ProviderNewsPage>(),
      ];
      final offsets = <int>[];
      await tester.pumpWidget(
        _app(
          DetailsAnimeNewsSection(
            animeId: 'staged',
            animeTitle: 'عنوان الاختبار',
            loadPage: (offset) {
              offsets.add(offset);
              return deferred[offset ~/ 10].future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(offsets, [0]);
      deferred[0].complete(_page('staged', count: 10, more: true));
      await tester.pumpAndSettle();
      expect(offsets, [0, 10]);
      final news = find.byType(NewsSection);
      expect(tester.widget<NewsSection>(news).items, hasLength(10));
      expect(find.text('عرض الكل'), findsNothing);

      var rebuilds = 0;
      debugOnRebuildDirtyWidget = (element, _) {
        if (element.widget is NewsSection) rebuilds++;
      };
      addTearDown(() => debugOnRebuildDirtyWidget = null);
      for (var i = 1; i <= 8; i++) {
        deferred[i].complete(
          _page('staged', offset: i * 10, count: 0, more: true),
        );
        await tester.pumpAndSettle();
        expect(tester.widget<NewsSection>(news).items, hasLength(10));
        expect(find.text('عرض الكل'), findsNothing);
      }
      debugOnRebuildDirtyWidget = null;
      debugPrint('DETAILS0197 empty lookahead rail builds=$rebuilds');
      const stock = bool.fromEnvironment('AW_CYCLE0197_STOCK');
      expect(rebuilds, stock ? 8 : 0);

      deferred[9].complete(_page('staged', offset: 90, count: 1));
      await tester.pumpAndSettle();
      expect(offsets, [for (var i = 0; i <= 9; i++) i * 10]);
      expect(find.text('عرض الكل'), findsOneWidget);
      expect(tester.widget<NewsSection>(news).items, hasLength(10));
      await tester.tap(find.text('عرض الكل'));
      await tester.pumpAndSettle();
      final list = tester.widget<NewsListScreen>(find.byType(NewsListScreen));
      expect(list.initialItems, hasLength(11));
      expect(list.initialItems.last.id, 'staged-90');
      expect(list.initialNextOffset, 100);
      expect(list.initialHasMore, isFalse);
    },
  );

  testWidgets(
    'waits for viewport, requests once, and keeps pagination scoped',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final offsets = <int>[];
      final scroller = ScrollController();
      addTearDown(scroller.dispose);
      await tester.pumpWidget(
        _app(
          SingleChildScrollView(
            controller: scroller,
            child: Column(
              children: [
                const SizedBox(height: 1600),
                DetailsAnimeNewsSection(
                  animeId: 'naruto',
                  animeTitle: 'ناروتو',
                  loadPage: (offset) async {
                    offsets.add(offset);
                    return _page(
                      'naruto',
                      offset: offset,
                      count: offset <= 10 ? 10 : 1,
                      more: offset <= 10,
                    );
                  },
                ),
                const SizedBox(height: 240),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(offsets, isEmpty);
      scroller.jumpTo(scroller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(offsets, [0, 10]);
      expect(find.text('أخبار الأنمي'), findsOneWidget);
      expect(
        tester.widget<NewsSection>(find.byType(NewsSection)).items,
        hasLength(10),
      );
      expect(
        tester
            .widget<HomeSectionHeader>(find.byType(HomeSectionHeader))
            .showAccent,
        isFalse,
      );
      expect(find.byIcon(Icons.link_rounded), findsNothing);
      await tester.tap(find.text('عرض الكل'));
      await tester.pumpAndSettle();
      expect(find.byType(NewsListScreen), findsOneWidget);
      expect(find.text('أخبار ناروتو'), findsOneWidget);
      expect(offsets, [0, 10]);
      final screen = tester.widget<NewsListScreen>(find.byType(NewsListScreen));
      expect(screen.initialItems, hasLength(20));
      expect(screen.initialNextOffset, 20);
      final list = tester.widget<ListView>(find.byType(ListView));
      list.controller!.jumpTo(list.controller!.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(offsets, [0, 10, 20]);
      expect(tester.takeException(), isNull);
    },
  );

  for (final count in [1, 9, 10, 11]) {
    testWidgets('the rail shows View All only above ten: $count', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          DetailsAnimeNewsSection(
            animeId: 's',
            animeTitle: 'Series',
            loadPage: (_) async => _page('s', count: count),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final rail = tester.widget<NewsSection>(find.byType(NewsSection));
      expect(rail.items, hasLength(count > 10 ? 10 : count));
      expect(find.text('عرض الكل'), count > 10 ? findsOneWidget : findsNothing);
      expect(find.text('عرض المزيد'), findsNothing);
    });
  }

  testWidgets(
    'ten stories stay visible when the continuation is empty, duplicated, or fails',
    (tester) async {
      for (final outcome in ['empty', 'duplicate', 'error']) {
        final next = Completer<ProviderNewsPage>();
        await tester.pumpWidget(
          _app(
            DetailsAnimeNewsSection(
              animeId: outcome,
              animeTitle: 'Series',
              loadPage: (offset) => offset == 0
                  ? Future.value(_page('s', count: 10, more: true))
                  : next.future,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(NewsSection), findsOneWidget);
        expect(find.text('عرض الكل'), findsNothing);
        if (outcome == 'error') {
          next.completeError(StateError('offline'));
        } else {
          next.complete(_page('s', count: outcome == 'duplicate' ? 1 : 0));
        }
        await tester.pumpAndSettle();
        expect(
          tester.widget<NewsSection>(find.byType(NewsSection)).items,
          hasLength(10),
        );
        expect(find.text('عرض الكل'), findsNothing);
      }
    },
  );

  testWidgets(
    'short provider pages count distinct stories and stop at the first confirmed overflow',
    (tester) async {
      final offsets = <int>[];
      await tester.pumpWidget(
        _app(
          DetailsAnimeNewsSection(
            animeId: 's',
            animeTitle: 'Series',
            loadPage: (offset) async {
              offsets.add(offset);
              return switch (offset) {
                0 => _page('s', count: 5, more: true),
                10 => _page('s', offset: 4, count: 6, more: true),
                14 => _page('s', offset: 9, count: 2, more: true),
                _ => throw StateError('Should stop once the eleventh is known'),
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(offsets, [0, 10, 14]);
      final rail = tester.widget<NewsSection>(find.byType(NewsSection));
      expect(rail.items.map((i) => i.id), [
        for (var i = 0; i < 10; i++) 's-$i',
      ]);
      expect(find.text('عرض الكل'), findsOneWidget);
    },
  );

  testWidgets(
    'old results cannot replace a new anime and empty/error rails disappear',
    (tester) async {
      final oldResult = Completer<ProviderNewsPage>();
      Widget section(String id, Future<ProviderNewsPage> Function(int) load) =>
          _app(
            DetailsAnimeNewsSection(
              animeId: id,
              animeTitle: id,
              loadPage: load,
            ),
          );
      await tester.pumpWidget(section('old', (_) => oldResult.future));
      await tester.pumpWidget(section('new', (_) async => _page('new')));
      await tester.pumpAndSettle();
      oldResult.complete(_page('old'));
      await tester.pumpAndSettle();
      expect(find.text('new-0'), findsOneWidget);
      expect(find.text('old-0'), findsNothing);
      expect(find.text('عرض الكل'), findsNothing);

      for (final fail in [false, true]) {
        await tester.pumpWidget(
          section('empty-$fail', (_) async {
            if (fail) throw StateError('offline');
            return _page('empty', count: 0);
          }),
        );
        await tester.pumpAndSettle();
        expect(find.text('أخبار الأنمي'), findsNothing);
        expect(find.byType(NewsCard), findsNothing);
        expect(tester.getSize(find.byType(DetailsAnimeNewsSection)).height, 0);
      }
    },
  );

  testWidgets('same article opens its URL and comments for that news document', (
    tester,
  ) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final calls = <MethodCall>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final observer = _NewsObserver();
    await tester.pumpWidget(
      _app(
        DetailsAnimeNewsSection(
          animeId: 'series',
          animeTitle: 'عنوان',
          loadPage: (_) async => _page('series'),
        ),
        observers: [observer],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('series-0'));
    await tester.pump();
    expect(calls.single.arguments['url'], 'https://example.test/series-0');

    await tester.tap(find.byIcon(Icons.chat_bubble_outline_rounded));
    // Inspect the route before mounting a live account-backed comments screen.
    final route = observer.topRoute as MaterialPageRoute<void>;
    final target = (route.builder(
      tester.element(find.byType(NewsCard)),
    ) as AnimeWitcherCommentsScreen).target;
    expect(target.sourceDocumentPath, 'news/series-0');
    expect(target.collectionPath, 'news/series-0/comments');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a saved native item resolves its own catalog and decodes its ID once',
    (tester) async {
      final catalog = _FixtureCatalog();
      await tester.pumpWidget(
        _app(
          ProviderScope(
            overrides: [
              itemSourceProvider(animeWitcherNativeProviderId)
                  .overrideWithValue(catalog),
            ],
            child: DetailsAnimeNews(
              item: MultimediaItem(
                title: 'Shared title',
                provider: 'Local',
                posterUrl: '',
                contentType: MultimediaContentType.anime,
                url: 'https://animewitcher.com/watch/literal%2520id',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(catalog.ids, ['literal%20id']);
      expect(find.text('literal%20id-0'), findsOneWidget);
    },
  );

  testWidgets('other providers never expose the Anime Witcher section', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        DetailsAnimeNews(
          item: MultimediaItem(
            title: 'Different source',
            provider: 'other',
            posterUrl: '',
            contentType: MultimediaContentType.anime,
            url: 'https://animewitcher.com/watch/same-id',
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(DetailsAnimeNewsSection), findsNothing);
  });
}
