import 'dart:async';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/features/home/presentation/view_all_screen.dart';
import 'package:animewitcher/features/home/presentation/widgets/media_horizontal_list.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

ProviderMediaPage _page(List<MultimediaItem> items, {bool hasMore = false}) {
  return ProviderMediaPage(
    items: items,
    nextOffset: items.length,
    hasMore: hasMore,
  );
}

MultimediaItem _item(String title, String id) {
  return MultimediaItem(
    title: title,
    url: 'https://animewitcher.com/watch/$id',
    posterUrl: '',
  );
}

void main() {
  testWidgets('native watch IDs preserve aliases and external URLs', (
    tester,
  ) async {
    MultimediaItem item(String label, String url) =>
        MultimediaItem(title: label, url: url, posterUrl: '');
    await tester.pumpWidget(
      MaterialApp(
        home: ViewAllScreen(
          title: 'Mixed catalogue',
          initialMediaList: [
            item('Native winner', 'https://animewitcher.com/watch/ep-A9_~'),
            item(
              'Encoded alias',
              'https://www.animewitcher.com/watch/%65p-A9_~',
            ),
            item(
              'With query',
              'https://animewitcher.com/watch/ep-A9_~?episode=2',
            ),
            item(
              'Dots resolved',
              'https://animewitcher.com/watch/unused/../ep-A9_~',
            ),
            item('External original', 'https://elsewhere.test/watch/ep-A9_~'),
            item(
              'External variant',
              'https://elsewhere.test/watch/ep-A9_~?s=2',
            ),
          ],
          category: ViewAllCategory.providerContent,
          initialHasMore: false,
          forcePortrait: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Native winner'), findsWidgets);
    expect(find.text('Encoded alias'), findsNothing);
    expect(find.text('With query'), findsNothing);
    expect(find.text('Dots resolved'), findsNothing);
    expect(find.text('External original'), findsWidgets);
    expect(find.text('External variant'), findsWidgets);
  });

  testWidgets('changing the View All source ignores an earlier pending page', (
    tester,
  ) async {
    final oldPage = Completer<ProviderMediaPage>();
    final oldOffsets = <int>[];
    final newOffsets = <int>[];

    Future<ProviderMediaPage> loadOld(int offset) {
      oldOffsets.add(offset);
      return oldPage.future;
    }

    Future<ProviderMediaPage> loadNew(int offset) async {
      newOffsets.add(offset);
      return _page([_item('New provider title', 'new')]);
    }

    Widget source(Future<ProviderMediaPage> Function(int) loader) =>
        MaterialApp(
          home: ViewAllScreen(
            title: 'Anime catalogue',
            initialMediaList: const [],
            category: ViewAllCategory.providerContent,
            loadPage: loader,
            forcePortrait: true,
          ),
        );

    await tester.pumpWidget(source(loadOld));
    await tester.pump();
    expect(oldOffsets, [0]);

    await tester.pumpWidget(source(loadNew));
    await tester.pumpAndSettle();
    expect(newOffsets, [0]);
    expect(find.text('New provider title'), findsWidgets);

    oldPage.complete(_page([_item('Stale provider title', 'old')]));
    await tester.pumpAndSettle();
    expect(find.text('Stale provider title'), findsNothing);
    expect(find.text('New provider title'), findsWidgets);
  });

  testWidgets('changing the View All source ignores an earlier page failure', (
    tester,
  ) async {
    final oldPage = Completer<ProviderMediaPage>();
    Future<ProviderMediaPage> oldLoader(int _) => oldPage.future;
    Future<ProviderMediaPage> newLoader(int _) async =>
        _page([_item('Current provider title', 'current')]);

    Widget source(Future<ProviderMediaPage> Function(int) loader) =>
        MaterialApp(
          home: ViewAllScreen(
            title: 'Anime catalogue',
            initialMediaList: const [],
            category: ViewAllCategory.providerContent,
            loadPage: loader,
            forcePortrait: true,
          ),
        );

    await tester.pumpWidget(source(oldLoader));
    await tester.pump();

    await tester.pumpWidget(source(newLoader));
    await tester.pumpAndSettle();
    oldPage.completeError(StateError('Old provider is unavailable'));
    await tester.pumpAndSettle();

    expect(find.text('Current provider title'), findsWidgets);
    expect(find.text('تعذر تحميل النتائج.'), findsNothing);
    expect(find.text('إعادة المحاولة'), findsNothing);
  });

  testWidgets('rapid A-B-A switches keep only the latest View All page', (
    tester,
  ) async {
    final firstA = Completer<ProviderMediaPage>();
    final pendingB = Completer<ProviderMediaPage>();
    final offsets = <String>[];

    Future<ProviderMediaPage> loadFirstA(int offset) {
      offsets.add('A-old:$offset');
      return firstA.future;
    }

    Future<ProviderMediaPage> loadB(int offset) {
      offsets.add('B:$offset');
      return pendingB.future;
    }

    Future<ProviderMediaPage> loadLatestA(int offset) async {
      offsets.add('A-new:$offset');
      return _page([_item('Latest A title', 'latest-a')]);
    }

    Widget source(Future<ProviderMediaPage> Function(int) loader) =>
        MaterialApp(
          home: ViewAllScreen(
            title: 'Anime catalogue',
            initialMediaList: const [],
            category: ViewAllCategory.providerContent,
            loadPage: loader,
            forcePortrait: true,
          ),
        );

    await tester.pumpWidget(source(loadFirstA));
    await tester.pump();
    await tester.pumpWidget(source(loadB));
    await tester.pump();
    await tester.pumpWidget(source(loadLatestA));
    await tester.pumpAndSettle();

    expect(offsets, ['A-old:0', 'B:0', 'A-new:0']);
    expect(find.text('Latest A title'), findsWidgets);

    pendingB.complete(_page([_item('Stale B title', 'stale-b')]));
    firstA.complete(_page([_item('Stale A title', 'stale-a')]));
    await tester.pumpAndSettle();

    expect(find.text('Latest A title'), findsWidgets);
    expect(find.text('Stale B title'), findsNothing);
    expect(find.text('Stale A title'), findsNothing);
  });

  Future<void> pumpSeeded(
    WidgetTester tester,
    Future<ProviderMediaPage> Function(int) load,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: ViewAllScreen(
          title: 'رائج الآن',
          initialMediaList: [
            for (var i = 0; i < 10; i++) _item('Anime $i', '$i'),
          ],
          initialOffset: 10,
          category: ViewAllCategory.providerContent,
          loadPage: load,
          forcePortrait: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> scrollToBottom(WidgetTester tester) async {
    final grid = tester.widget<GridView>(find.byType(GridView));
    grid.controller!.jumpTo(grid.controller!.position.maxScrollExtent);
    await tester.pump();
  }

  for (final title in ['الأفضل', 'رائج الآن', 'الأكثر مشاهدة']) {
    testWidgets('Home View all keeps the seeded cursor for $title', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final offsets = <int>[];
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => Scaffold(
              body: MediaHorizontalList(
                title: title,
                mediaList: [
                  for (var i = 0; i < 10; i++) _item('Anime $i', '$i'),
                ],
                category: ViewAllCategory.providerContent,
                forcePortrait: true,
                initialViewAllOffset: 10,
                loadViewAllPage: (offset) async {
                  offsets.add(offset);
                  return ProviderMediaPage(
                    items: [_item('Next anime', 'next')],
                    nextOffset: 20,
                    hasMore: false,
                  );
                },
              ),
            ),
          ),
          GoRoute(
            path: '/view-all',
            builder: (context, state) =>
                ViewAllRoute($extra: state.extra! as ViewAllRouteExtra)
                    .build(context, state),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        MaterialApp.router(
          routerConfig: router,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      );
      await tester.tap(find.text('عرض الكل'));
      await tester.pumpAndSettle();
      expect(find.byType(ViewAllScreen), findsOneWidget);
      expect(offsets, isEmpty);
      await scrollToBottom(tester);
      await tester.pumpAndSettle();
      expect(offsets, [10]);
      expect(find.text('Next anime'), findsWidgets);
    });
  }

  testWidgets('an exhausted seeded page never requests another source page', (
    tester,
  ) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: ViewAllScreen(
          title: 'الأفضل',
          initialMediaList: [_item('Final result', 'final')],
          category: ViewAllCategory.providerContent,
          initialOffset: 10,
          initialHasMore: false,
          forcePortrait: true,
          loadPage: (_) async {
            calls++;
            return _page([]);
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await scrollToBottom(tester);
    await tester.pumpAndSettle();
    expect(calls, 0);
    expect(find.text('Final result'), findsWidgets);
  });

  testWidgets(
    'an empty Home rail opens View all at the saved discovery cursor',
    (tester) async {
      final offsets = <int>[];
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => Scaffold(
              body: MediaHorizontalList(
                title: 'رائج الآن',
                mediaList: const [],
                category: ViewAllCategory.providerContent,
                forcePortrait: true,
                showWhenEmpty: true,
                initialViewAllOffset: 30,
                loadViewAllPage: (offset) async {
                  offsets.add(offset);
                  return ProviderMediaPage(
                    items: [_item('Discovered rank', 'rank-31')],
                    nextOffset: 40,
                    hasMore: false,
                  );
                },
              ),
            ),
          ),
          GoRoute(
            path: '/view-all',
            builder: (context, state) =>
                ViewAllRoute($extra: state.extra! as ViewAllRouteExtra)
                    .build(context, state),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        MaterialApp.router(
          routerConfig: router,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      );
      await tester.tap(find.text('عرض الكل'));
      await tester.pumpAndSettle();
      expect(offsets, [30]);
      expect(find.text('Discovered rank'), findsWidgets);
    },
  );

  testWidgets(
    'ten seeded titles load the next real page only near the bottom',
    (tester) async {
      final offsets = <int>[];
      final response = Completer<ProviderMediaPage>();
      await pumpSeeded(tester, (offset) {
        offsets.add(offset);
        return response.future;
      });
      expect(offsets, isEmpty);
      await scrollToBottom(tester);
      await scrollToBottom(tester);
      expect(offsets, [10]);
      response.complete(
        ProviderMediaPage(
          items: [for (var i = 10; i < 20; i++) _item('Anime $i', '$i')],
          nextOffset: 20,
          hasMore: false,
        ),
      );
      await tester.pumpAndSettle();
      await scrollToBottom(tester);
      await tester.pumpAndSettle();
      expect(find.text('Anime 19'), findsWidgets);
      expect(offsets, [10]);
      expect(
        tester
            .widget<GridView>(find.byType(GridView))
            .childrenDelegate
            .estimatedChildCount,
        20,
      );
    },
  );

  testWidgets(
    'terminal View All keeps deep card order across retry and reset',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const boundaryKey = ValueKey('view-all-index-pixels');
      final rows = [for (var i = 0; i < 1500; i++) _item('Rank $i', '$i')];
      final seed = rows.take(1200).toList(growable: false);
      final offsets = <int>[];
      MultimediaItem? opened;
      Future<ProviderMediaPage> load(int offset) async {
        offsets.add(offset);
        switch (offset) {
          case 1200:
            return ProviderMediaPage(
              items: const [],
              nextOffset: 1210,
              hasMore: true,
            );
          case 1210:
            if (offsets.length == 2) throw StateError('offline fixture');
            return ProviderMediaPage(
              items: [
                MultimediaItem(
                  title: 'Terminal duplicate',
                  url: 'https://www.animewitcher.com/watch/%31',
                  posterUrl: '',
                ),
                ...rows.skip(1200),
              ],
              nextOffset: 1511,
              hasMore: false,
            );
          default:
            throw StateError('Unexpected page $offset');
        }
      }

      Widget source(
        List<MultimediaItem> seed,
        Future<ProviderMediaPage> Function(int) loader, {
        required int initialOffset,
      }) => MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: RepaintBoundary(
          key: boundaryKey,
          child: ViewAllScreen(
            title: 'أعمال طويلة',
            initialMediaList: seed,
            category: ViewAllCategory.providerContent,
            initialOffset: initialOffset,
            loadPage: loader,
            forcePortrait: true,
            onTap: (item) => opened = item,
          ),
        ),
      );
      Future<String> pixels() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(boundaryKey),
        );
        final result = await tester.runAsync(() async {
          final image = await boundary.toImage();
          try {
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            );
            return sha256.convert(bytes!.buffer.asUint8List()).toString();
          } finally {
            image.dispose();
          }
        });
        return result!;
      }

      final grid = find.byType(GridView);
      ScrollPosition position() =>
          tester.widget<GridView>(grid).controller!.position;
      void assertOrder(List<MultimediaItem> expected) {
        final children =
            tester.widget<GridView>(grid).childrenDelegate
                as SliverChildBuilderDelegate;
        expect(children.estimatedChildCount, expected.length);
        final gridContext = tester.element(grid);
        for (var i = 0; i < expected.length; i++) {
          final card = children.builder(gridContext, i)! as MultimediaCard;
          expect(card.title, expected[i].title);
          expect(
            card.key,
            ValueKey('animewitcher:watch:${expected[i].url.split('/').last}'),
          );
        }
      }

      await tester.pumpWidget(source(seed, load, initialOffset: seed.length));
      await tester.pumpAndSettle();
      expect(Directionality.of(tester.element(grid)), TextDirection.rtl);
      expect(offsets, isEmpty);
      await scrollToBottom(tester);
      await tester.pumpAndSettle();
      expect(offsets, [1200, 1210]);
      // The retry footer adds a row after the first bottom jump.
      await scrollToBottom(tester);
      await tester.pumpAndSettle();
      final retry = find.text('إعادة المحاولة').hitTestable();
      expect(retry, findsOneWidget);
      final errorPixels = await pixels();
      final oldPosition = position().pixels;
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(offsets, [1200, 1210, 1210]);
      expect(position().pixels, closeTo(oldPosition, 0.5));
      assertOrder(rows);
      await scrollToBottom(tester);
      await tester.pumpAndSettle();
      expect(find.text('Terminal duplicate'), findsNothing);
      final terminalPixels = await pixels();
      final lastCard = find
          .byKey(const ValueKey('animewitcher:watch:1499'))
          .hitTestable();
      expect(lastCard, findsOneWidget);
      await tester.tap(lastCard);
      expect(opened, same(rows.last));
      expect(offsets, [1200, 1210, 1210]);

      // Same route/source after resizing remains exhausted and keeps its rows.
      tester.view.physicalSize = const Size(844, 390);
      await tester.pumpAndSettle();
      await scrollToBottom(tester);
      await tester.pumpAndSettle();
      assertOrder(rows);
      expect(offsets, [1200, 1210, 1210]);

      // A genuine reset starts fresh, then dedupes within its own generation.
      final replacementOffsets = <int>[];
      final replacement = _item('Replacement Rank 1', '1');
      final fresh = _item('New Rank 2', '2');
      Future<ProviderMediaPage> loadReplacement(int offset) async {
        replacementOffsets.add(offset);
        return ProviderMediaPage(
          items: [replacement, _item('Reset duplicate', '1'), fresh],
          nextOffset: 3,
          hasMore: false,
        );
      }

      await tester.pumpWidget(
        source(const [], loadReplacement, initialOffset: 0),
      );
      await tester.pumpAndSettle();
      assertOrder([replacement, fresh]);
      expect(replacementOffsets, [0]);
      expect(find.text('Reset duplicate'), findsNothing);
      expect(find.text('Rank 1499'), findsNothing);
      debugPrint('NAV_VIEWALL_TERMINAL_RGBA $errorPixels $terminalPixels');
    },
  );

  testWidgets('sparse and duplicate pages continue at the current bottom', (
    tester,
  ) async {
    final offsets = <int>[];
    await pumpSeeded(tester, (offset) async {
      offsets.add(offset);
      return ProviderMediaPage(
        items: offset == 10
            ? []
            : offset == 20
            ? [
                MultimediaItem(
                  title: 'Duplicate',
                  url: 'https://animewitcher.com/watch/9/?ref=rank',
                  posterUrl: '',
                ),
              ]
            : [_item('Next ranked title', 'next')],
        nextOffset: offset + 10,
        hasMore: offset < 30,
      );
    });
    await scrollToBottom(tester);
    await tester.pumpAndSettle();
    expect(offsets, [10, 20, 30]);
    expect(find.text('Next ranked title'), findsWidgets);
    expect(find.text('Duplicate'), findsNothing);
    expect(
      tester
          .widget<GridView>(find.byType(GridView))
          .childrenDelegate
          .estimatedChildCount,
      11,
    );
  });

  testWidgets(
    'repeated empty pages stop with retry instead of fetching forever',
    (tester) async {
      final offsets = <int>[];
      await pumpSeeded(tester, (offset) async {
        offsets.add(offset);
        return ProviderMediaPage(
          items: [],
          nextOffset: offset + 10,
          hasMore: true,
        );
      });
      await scrollToBottom(tester);
      await tester.pumpAndSettle();
      expect(offsets, [10, 20, 30]);
      expect(find.text('تعذر تحميل المزيد من النتائج.'), findsOneWidget);
      await scrollToBottom(tester);
      await tester.pumpAndSettle();
      expect(offsets, [10, 20, 30]);
      await tester.tap(find.text('إعادة المحاولة'));
      await tester.pumpAndSettle();
      expect(offsets, [10, 20, 30, 40, 50, 60]);
    },
  );

  testWidgets('a failed seeded page waits for retry and keeps its offset', (
    tester,
  ) async {
    final offsets = <int>[];
    await pumpSeeded(tester, (offset) async {
      offsets.add(offset);
      if (offsets.length == 1) throw StateError('offline');
      return ProviderMediaPage(
        items: [_item('Recovered next title', 'next')],
        nextOffset: 20,
        hasMore: false,
      );
    });
    await scrollToBottom(tester);
    await tester.pumpAndSettle();
    expect(find.text('تعذر تحميل المزيد من النتائج.'), findsOneWidget);
    await scrollToBottom(tester);
    await tester.pumpAndSettle();
    expect(offsets, [10]);
    await tester.tap(find.text('إعادة المحاولة'));
    await tester.pumpAndSettle();
    expect(offsets, [10, 10]);
    expect(find.text('Recovered next title'), findsWidgets);
    expect(find.byType(MultimediaCard), findsWidgets);
  });

  testWidgets('a loader that never finishes becomes retryable', (tester) async {
    await pumpSeeded(tester, (_) => Completer<ProviderMediaPage>().future);
    await scrollToBottom(tester);
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(find.text('تعذر تحميل المزيد من النتائج.'), findsOneWidget);
    expect(find.text('إعادة المحاولة'), findsOneWidget);
  });

  testWidgets('a late timed-out page cannot append after a successful retry', (
    tester,
  ) async {
    final late = Completer<ProviderMediaPage>();
    var calls = 0;
    await pumpSeeded(tester, (offset) {
      calls++;
      if (calls == 1) return late.future;
      return Future.value(
        ProviderMediaPage(
          items: [_item('Retry result', 'retry')],
          nextOffset: 20,
          hasMore: false,
        ),
      );
    });
    await scrollToBottom(tester);
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    await tester.tap(find.text('إعادة المحاولة'));
    await tester.pumpAndSettle();
    late.complete(
      ProviderMediaPage(
        items: [_item('Stale late result', 'late')],
        nextOffset: 20,
        hasMore: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.text('Retry result'), findsWidgets);
    expect(find.text('Stale late result'), findsNothing);
    expect(
      tester
          .widget<GridView>(find.byType(GridView))
          .childrenDelegate
          .estimatedChildCount,
      11,
    );
  });

  testWidgets(
    'a non-advancing cursor cannot create an automatic request loop',
    (tester) async {
      final offsets = <int>[];
      await pumpSeeded(tester, (offset) async {
        offsets.add(offset);
        return ProviderMediaPage(
          items: [_item('Existing', '0')],
          nextOffset: offset,
          hasMore: true,
        );
      });
      await scrollToBottom(tester);
      await tester.pumpAndSettle();
      expect(offsets, [10]);
      expect(find.text('تعذر تحميل المزيد من النتائج.'), findsOneWidget);
    },
  );

  testWidgets('view all content scrolls under the progressive header', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: ViewAllScreen(
          title: 'All titles',
          initialMediaList: <MultimediaItem>[_item('First', 'first')],
          category: ViewAllCategory.popularTV,
          forcePortrait: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
    expect(scaffold.extendBodyBehindAppBar, isTrue);
    expect(find.byType(AppPageAppBar), findsOneWidget);

    final grid = tester.widget<GridView>(find.byType(GridView).first);
    final padding = grid.padding!.resolve(TextDirection.ltr);
    expect(padding.top, greaterThan(kToolbarHeight));
  });

  testWidgets('a failed first page can be retried', (tester) async {
    var calls = 0;

    Future<ProviderMediaPage> loadPage(int offset) async {
      calls += 1;
      if (calls == 1) throw StateError('offline');
      return _page(<MultimediaItem>[_item('Recovered result', 'recovered')]);
    }

    await tester.pumpWidget(
      MaterialApp(
        home: ViewAllScreen(
          title: 'All titles',
          initialMediaList: const <MultimediaItem>[],
          category: ViewAllCategory.providerContent,
          loadPage: loadPage,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('تعذر تحميل النتائج.'), findsOneWidget);
    expect(find.text('إعادة المحاولة'), findsOneWidget);

    await tester.tap(find.text('إعادة المحاولة'));
    await tester.pumpAndSettle();

    expect(calls, 2);
    expect(find.text('Recovered result'), findsWidgets);
  });

  testWidgets('a failed later page keeps results and can be retried', (
    tester,
  ) async {
    var calls = 0;

    Future<ProviderMediaPage> loadPage(int offset) async {
      calls += 1;
      if (calls == 1) {
        return _page(<MultimediaItem>[
          _item('First result', 'first'),
        ], hasMore: true);
      }
      if (calls == 2) throw StateError('offline');
      return _page(<MultimediaItem>[_item('Second result', 'second')]);
    }

    await tester.pumpWidget(
      MaterialApp(
        home: ViewAllScreen(
          title: 'All titles',
          initialMediaList: const <MultimediaItem>[],
          category: ViewAllCategory.providerContent,
          loadPage: loadPage,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('First result'), findsWidgets);
    expect(find.text('تعذر تحميل المزيد من النتائج.'), findsOneWidget);

    await tester.tap(find.text('إعادة المحاولة'));
    await tester.pumpAndSettle();

    expect(calls, 3);
    expect(find.text('First result'), findsWidgets);
    expect(find.text('Second result'), findsWidgets);
  });
}
