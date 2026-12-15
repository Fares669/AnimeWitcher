import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/features/library/presentation/widgets/bookmarks_tab.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/recoverable_network_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../../support/arabic_surface_capture.dart';

const _gridKeyForShot = ValueKey('shelf-page-shot');
const _retry = 'إعادة المحاولة';
const _loadMore = 'تحميل المزيد';
const _loadingMore = 'جارٍ تحميل المزيد';
const _gridKey = ValueKey('pagination-guard-grid');

typedef _Page = ({
  int loaded,
  int? total,
  bool more,
  bool active,
  bool enabled,
  String shelf,
  bool failed,
  bool loading,
});

_Page _page({
  int loaded = 21,
  int? total = 90,
  bool more = true,
  bool active = true,
  bool enabled = true,
  String shelf = 'anime',
  bool failed = false,
  bool loading = false,
}) => (
  loaded: loaded,
  total: total,
  more: more,
  active: active,
  enabled: enabled,
  shelf: shelf,
  failed: failed,
  loading: loading,
);

final _fixtureTitles = [
  for (var index = 0; index < 100; index++)
    MultimediaItem(
      title: 'Cached catalogue fixture $index',
      url: 'https://library.test/$index',
      posterUrl: '',
    ),
];

Future<void> _mountPage(
  WidgetTester t,
  ValueNotifier<_Page> view,
  Future<void> Function() next,
) async {
  addTearDown(view.dispose);
  t.view.physicalSize = const Size(390, 680);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: AppTheme.createDarkTheme(null),
      builder: (_, child) =>
          RepaintBoundary(key: _gridKeyForShot, child: child!),
      home: Scaffold(
        body: ValueListenableBuilder<_Page>(
          valueListenable: view,
          builder: (_, state, _) => TickerMode(
            enabled: state.active,
            child: LibraryItemsGrid(
              key: _gridKey,
              heroPrefix: state.shelf,
              items: _fixtureTitles.take(state.loaded).toList(),
              totalCount: state.total,
              hasMore: state.more,
              loadFailed: state.failed,
              loadingMore: state.loading,
              onLoadMore: state.enabled ? next : null,
            ),
          ),
        ),
      ),
    ),
  );
  await t.pump();
}

Finder _gridScroll() => find.descendant(
  of: find.byKey(_gridKey),
  matching: find.byType(Scrollable),
);

Finder _footerAction() => find.descendant(
  of: find.byKey(const ValueKey<String>('library-lazy-loading-0')),
  matching: find.byType(TextButton),
);

ScrollPosition _position(WidgetTester t) =>
    t.state<ScrollableState>(_gridScroll()).position;

Future<void> _reachFooter(WidgetTester t, String label) async {
  final target = find.widgetWithText(TextButton, label);
  final scroll = _gridScroll();
  await t.scrollUntilVisible(target, 275, scrollable: scroll);
  await Scrollable.ensureVisible(t.element(target), alignment: .66);
  await t.pumpAndSettle();
  expect(target.hitTestable(), findsOneWidget);
}

class _ShelfFetch extends Library {
  final requested = <(LibraryMediaKind?, LibraryCategory?)>[];
  final hold = Completer<void>();
  @override
  LibraryState build() =>
      const LibraryEmpty(LibraryCategory.watching, LibraryMediaKind.manga);
  @override
  Future<void> refreshVisibleFromServer({
    LibraryCategory? category,
    LibraryMediaKind? mediaKind,
  }) async {
    requested.add((mediaKind, category));
    await hold.future;
  }
}

Future<GoRouter> _mountError(
  WidgetTester t,
  _ShelfFetch fake, {
  ValueNotifier<bool>? foreground,
  ValueNotifier<LibraryCategory>? category,
}) async {
  final active = foreground ?? ValueNotifier(true);
  final selected = category ?? ValueNotifier(LibraryCategory.planToWatch);
  addTearDown(active.dispose);
  addTearDown(selected.dispose);
  final route = const DownloadsRoute().location;
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: active,
            builder: (_, enabled, child) =>
                TickerMode(enabled: enabled, child: child!),
            child: ValueListenableBuilder<LibraryCategory>(
              valueListenable: selected,
              builder: (_, shelf, _) => LibraryShelfNetworkError(
                mediaKind: LibraryMediaKind.manga,
                category: shelf,
              ),
            ),
          ),
        ),
      ),
      GoRoute(
        path: route,
        builder: (_, _) => const Scaffold(body: Text('Saved archive fixture')),
      ),
    ],
  );
  addTearDown(router.dispose);
  await t.pumpWidget(
    ProviderScope(
      overrides: [libraryProvider.overrideWith(() => fake)],
      child: MaterialApp.router(
        routerConfig: router,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
      ),
    ),
  );
  await t.pumpAndSettle();
  return router;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadArabicSurfaceFonts);
  group('Library offline actions', () {
    final retry = find.widgetWithText(FilledButton, _retry);
    final downloads = find.widgetWithText(OutlinedButton, 'التنزيلات');
    final redirect = find.text('Saved archive fixture');
    Future<NavigatorState> cover(WidgetTester t) async {
      final nav = Navigator.of(t.element(retry));
      unawaited(
        nav.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('صفحة أخرى')),
          ),
        ),
      );
      await t.pumpAndSettle();
      return nav;
    }

    testWidgets(
      'Retry on a covered offline shelf cannot request the old category until Back',
      (t) async {
        final fake = _ShelfFetch();
        await _mountError(t, fake);
        final press = t.widget<FilledButton>(retry).onPressed!;
        final nav = await cover(t);
        fake.hold.complete();
        press();
        await t.pumpAndSettle();
        expect(fake.requested, isEmpty);
        nav.pop();
        await t.pumpAndSettle();
        await t.tap(retry);
        await t.pumpAndSettle();
        expect(fake.requested, [
          (LibraryMediaKind.manga, LibraryCategory.planToWatch),
        ]);
      },
    );
    testWidgets(
      'A covered archive shortcut cannot replace the newer destination',
      (t) async {
        final fake = _ShelfFetch();
        await _mountError(t, fake);
        final press = t.widget<OutlinedButton>(downloads).onPressed!;
        final nav = await cover(t);
        press();
        await t.pumpAndSettle();
        expect(redirect, findsNothing);
        expect(find.text('صفحة أخرى'), findsOneWidget);
        nav.pop();
        await t.pumpAndSettle();
        await t.tap(downloads);
        await t.pumpAndSettle();
        expect(redirect, findsOneWidget);
      },
    );
    testWidgets(
      'A pull refresh finishing its drag after a shell switch is ignored',
      (t) async {
        final active = ValueNotifier(true);
        final fake = _ShelfFetch();
        await _mountError(t, fake, foreground: active);
        final refresh = t
            .widget<RefreshIndicator>(find.byType(RefreshIndicator))
            .onRefresh;
        active.value = false;
        await t.pumpAndSettle();
        fake.hold.complete();
        await refresh();
        await t.pumpAndSettle();
        expect(fake.requested, isEmpty);
        active.value = true;
        await t.pumpAndSettle();
        await refresh();
        await t.pumpAndSettle();
        expect(fake.requested, hasLength(1));
      },
    );
    testWidgets(
      'An outgoing retry cannot hydrate a different visible category with stale ownership',
      (t) async {
        final shelf = ValueNotifier(LibraryCategory.planToWatch);
        final fake = _ShelfFetch();
        await _mountError(t, fake, category: shelf);
        final fetch = t
            .widget<RecoverableNetworkState>(
              find.byType(RecoverableNetworkState),
            )
            .onRetry;
        shelf.value = LibraryCategory.completed;
        await t.pumpAndSettle();
        fake.hold.complete();
        await fetch();
        await t.pumpAndSettle();
        await t.tap(retry);
        await t.pumpAndSettle();
        expect(fake.requested, [
          (LibraryMediaKind.manga, LibraryCategory.completed),
        ]);
      },
    );
    testWidgets(
      'The archive action is inert once a successful navigation retired its route',
      (t) async {
        final fake = _ShelfFetch();
        await _mountError(t, fake);
        final press = t.widget<OutlinedButton>(downloads).onPressed!;
        await t.tap(downloads);
        await t.pumpAndSettle();
        expect(redirect, findsOneWidget);
        expect(press, returnsNormally);
        await t.pumpAndSettle();
        expect(redirect, findsOneWidget);
        expect(fake.requested, isEmpty);
      },
    );
    testWidgets(
      'Switching failed categories while awaiting a retry preserves the new recovery button',
      (t) async {
        final shelf = ValueNotifier(LibraryCategory.planToWatch);
        final fake = _ShelfFetch();
        await _mountError(t, fake, category: shelf);
        await t.tap(retry);
        await t.pump();
        expect(t.widget<FilledButton>(retry).onPressed, isNull);
        shelf.value = LibraryCategory.completed;
        await t.pumpAndSettle();
        expect(t.widget<FilledButton>(retry).onPressed, isNotNull);
        fake.hold.complete();
        await t.pumpAndSettle();
        expect(fake.requested, [
          (LibraryMediaKind.manga, LibraryCategory.planToWatch),
        ]);
        expect(t.takeException(), isNull);
      },
    );
  });
  group('Library page guard', () {
    final more = find.widgetWithText(TextButton, _loadMore);
    final retry = find.widgetWithText(TextButton, _retry);
    testWidgets(
      'A short new page advances again even when its next row has identical scroll geometry',
      (t) async {
        final view = ValueNotifier(_page(loaded: 1, total: 5));
        var count = 0;
        await _mountPage(t, view, () async {
          count++;
        });
        await t.pumpAndSettle();
        expect(count, 1);
        expect(_position(t).maxScrollExtent, 0);
        view.value = _page(loaded: 2, total: 5);
        await t.pumpAndSettle();
        expect(_position(t).maxScrollExtent, 0);
        expect(count, 2);
      },
    );
    testWidgets(
      'A short cached shelf starts when a later server total confirms more cards',
      (t) async {
        final view = ValueNotifier(_page(loaded: 1, total: 1));
        var count = 0;
        await _mountPage(t, view, () async {
          count++;
        });
        await t.pumpAndSettle();
        expect(count, 0);
        view.value = _page(loaded: 1, total: 3);
        await t.pumpAndSettle();
        expect(count, 1);
      },
    );
    testWidgets(
      'An adjacent cached tab requests once when it first gains its own callback',
      (t) async {
        final view = ValueNotifier(_page(loaded: 1, enabled: false));
        var count = 0;
        await _mountPage(t, view, () async {
          count++;
        });
        await t.pumpAndSettle();
        expect(count, 0);
        view.value = _page(loaded: 1);
        await t.pumpAndSettle();
        expect(count, 1);
      },
    );
    testWidgets(
      'An equally sized destination has a separate first underfill request',
      (t) async {
        final view = ValueNotifier(_page(loaded: 1));
        final owners = <String>[];
        await _mountPage(t, view, () async {
          owners.add(view.value.shelf);
        });
        await t.pumpAndSettle();
        view.value = _page(loaded: 1, shelf: 'manga');
        await t.pumpAndSettle();
        expect(owners, ['anime', 'manga']);
      },
    );
    testWidgets(
      'Leaving an already visible loading state can start a ready tiny shelf',
      (t) async {
        final view = ValueNotifier(_page(loaded: 1, loading: true));
        var count = 0;
        await _mountPage(t, view, () async {
          count++;
        });
        await t.pump();
        expect(count, 0);
        view.value = _page(loaded: 1);
        await t.pumpAndSettle();
        expect(count, 1);
      },
    );
    testWidgets(
      'Identical visible count does not make an endless request loop when a total alone changes',
      (t) async {
        final view = ValueNotifier(_page(loaded: 1));
        var count = 0;
        await _mountPage(t, view, () async {
          count++;
        });
        await t.pumpAndSettle();
        for (var index = 0; index < 5; index++) {
          view.value = _page(loaded: 1, total: 91 + index);
          await t.pumpAndSettle();
        }
        expect(count, 1);
      },
    );
    testWidgets(
      'Scroll update bursts cannot dispatch three simultaneous page requests',
      (t) async {
        final view = ValueNotifier(_page(loaded: 27));
        var count = 0;
        final gate = Completer<void>();
        await _mountPage(t, view, () async {
          count++;
          await gate.future;
        });
        await t.pumpAndSettle();
        final feed = _position(t);
        expect(feed.maxScrollExtent, greaterThan(500));
        for (final inset in [220, 120, 0]) {
          feed.jumpTo(feed.maxScrollExtent - inset);
        }
        gate.complete();
        await t.pumpAndSettle();
        expect(count, 1);
      },
    );
    testWidgets(
      'Two retry taps before repaint have a single owner even if progress has not published',
      (t) async {
        final view = ValueNotifier(_page(loaded: 1, failed: true));
        var count = 0;
        final gate = Completer<void>();
        await _mountPage(t, view, () async {
          count++;
          await gate.future;
        });
        await t.pumpAndSettle();
        await t.tap(retry);
        await t.tap(retry);
        gate.complete();
        await t.pumpAndSettle();
        expect(count, 1);
        await t.tap(retry);
        await t.pumpAndSettle();
        expect(count, 2);
      },
    );
    testWidgets(
      'The visible load button cannot duplicate the first pending automatic request',
      (t) async {
        final view = ValueNotifier(_page(loaded: 1));
        var count = 0;
        final gate = Completer<void>();
        await _mountPage(t, view, () async {
          count++;
          await gate.future;
        });
        await t.pump();
        expect(count, 1);
        final pending = t.widget<TextButton>(_footerAction()).onPressed;
        pending?.call();
        gate.complete();
        await t.pumpAndSettle();
        expect(pending, isNull);
        expect(count, 1);
        expect(t.widget<TextButton>(more).onPressed, isNotNull);
      },
    );
    testWidgets(
      'A covered failed shelf rejects a retained retry but accepts it when foregrounded',
      (t) async {
        final view = ValueNotifier(_page(loaded: 1, failed: true));
        var count = 0;
        await _mountPage(t, view, () async {
          count++;
        });
        await t.pumpAndSettle();
        final press = t.widget<TextButton>(retry).onPressed!;
        final nav = Navigator.of(t.element(retry));
        unawaited(
          nav.push<void>(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('صفحة أخرى')),
            ),
          ),
        );
        await t.pumpAndSettle();
        press();
        await t.pumpAndSettle();
        expect(count, 0);
        nav.pop();
        await t.pumpAndSettle();
        await t.tap(retry);
        await t.pumpAndSettle();
        expect(count, 1);
      },
    );
    testWidgets(
      'A retained retry cannot load after the shelf was fully exhausted',
      (t) async {
        final view = ValueNotifier(_page(loaded: 1, failed: true));
        var count = 0;
        await _mountPage(t, view, () async {
          count++;
        });
        await t.pumpAndSettle();
        final press = t.widget<TextButton>(retry).onPressed!;
        view.value = _page(loaded: 1, total: 1);
        await t.pumpAndSettle();
        press();
        await t.pumpAndSettle();
        expect(count, 0);
        expect(retry, findsNothing);
      },
    );
    testWidgets(
      'An obsolete page retry cannot request the next cursor once new cards arrive',
      (t) async {
        final view = ValueNotifier(_page(loaded: 1, failed: true));
        var count = 0;
        await _mountPage(t, view, () async {
          count++;
        });
        await t.pumpAndSettle();
        final press = t.widget<TextButton>(retry).onPressed!;
        view.value = _page(loaded: 2, failed: true);
        await t.pumpAndSettle();
        press();
        await t.pumpAndSettle();
        expect(count, 0);
        await t.tap(retry);
        await t.pumpAndSettle();
        expect(count, 1);
      },
    );
    testWidgets(
      'A pending old shelf does not block or release the next shelf retry',
      (t) async {
        final view = ValueNotifier(_page(loaded: 1, failed: true));
        final old = Completer<void>();
        final current = Completer<void>();
        final requested = <String>[];
        await _mountPage(t, view, () async {
          requested.add(view.value.shelf);
          await (view.value.shelf == 'anime' ? old.future : current.future);
        });
        await t.pumpAndSettle();
        await t.tap(retry);
        await t.pump();
        view.value = _page(loaded: 1, failed: true, shelf: 'manga');
        await t.pumpAndSettle();
        await t.tap(retry);
        await t.pump();
        old.complete();
        await t.pump();
        final pending = t.widget<TextButton>(_footerAction()).onPressed;
        pending?.call();
        current.complete();
        await t.pumpAndSettle();
        expect(requested, ['anime', 'manga']);
        expect(pending, isNull);
        expect(t.widget<TextButton>(retry).onPressed, isNotNull);
      },
    );
    testWidgets(
      'Programmatic scroll in a hidden branch does not start a page request',
      (t) async {
        final view = ValueNotifier(_page(loaded: 27, active: false));
        var count = 0;
        await _mountPage(t, view, () async {
          count++;
        });
        await t.pumpAndSettle();
        final feed = _position(t);
        feed.jumpTo(feed.maxScrollExtent);
        await t.pumpAndSettle();
        expect(count, 0);
        view.value = _page(loaded: 27);
        await t.pumpAndSettle();
        feed.jumpTo(feed.maxScrollExtent - 20);
        await t.pumpAndSettle();
        expect(count, 1);
      },
    );
    testWidgets(
      'A rejected callback leaves a retry instead of an uncaught error or private diagnostic',
      (t) async {
        final view = ValueNotifier(_page(loaded: 1));
        var count = 0;
        await _mountPage(t, view, () async {
          count++;
          if (count == 1) throw StateError('synthetic-private-error');
        });
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(retry.hitTestable(), findsOneWidget);
        expect(find.textContaining('synthetic-private-error'), findsNothing);
        await t.tap(retry);
        await t.pumpAndSettle();
        expect(count, 2);
        expect(more, findsOneWidget);
      },
    );
    testWidgets('A disposed shelf does not dispatch a queued manual retry', (
      t,
    ) async {
      final view = ValueNotifier(_page(loaded: 1, failed: true));
      var count = 0;
      await _mountPage(t, view, () async {
        count++;
      });
      await t.pumpAndSettle();
      final press = t.widget<TextButton>(retry).onPressed!;
      await t.pumpWidget(const SizedBox.shrink());
      press();
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(count, 0);
    });
    testWidgets(
      'A long list of newly appended cards does not trigger a no-scroll prefetch',
      (t) async {
        final view = ValueNotifier(_page(loaded: 1));
        var count = 0;
        await _mountPage(t, view, () async {
          count++;
        });
        await t.pumpAndSettle();
        expect(count, 1);
        view.value = _page(loaded: 30);
        await t.pumpAndSettle();
        expect(_position(t).maxScrollExtent, greaterThan(500));
        expect(count, 1);
      },
    );
    testWidgets(
      'Retrying can be done from a compact 320 point phone at 250 per cent text',
      (t) async {
        final view = ValueNotifier(_page(loaded: 0, failed: true));
        var count = 0;
        t.platformDispatcher.textScaleFactorTestValue = 2.5;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        await _mountPage(t, view, () async {
          count++;
        });
        t.view.physicalSize = const Size(320, 580);
        await t.pumpAndSettle();
        await captureArabicSurface(t, _gridKeyForShot, 'shelf-retry-large');
        expect(t.takeException(), isNull);
        expect(retry.hitTestable(), findsOneWidget);
        await t.tap(retry);
        await t.pumpAndSettle();
        expect(count, 1);
      },
    );
  });
  testWidgets(
    'Library page activity paints a loading message during a held retry',
    (t) async {
      final view = ValueNotifier(_page(loaded: 1, total: 3, failed: true));
      final hold = Completer<void>();
      var requests = 0;
      await _mountPage(t, view, () async {
        requests++;
        await hold.future;
        view.value = _page(loaded: 2, total: 2, more: false);
      });
      await t.pumpAndSettle();
      final poster = find.byKey(ValueKey(_fixtureTitles.first.url));
      final original = t.getRect(poster);
      final retry = find.widgetWithText(TextButton, _retry);
      expect(retry.hitTestable(), findsOneWidget);
      final retained = t.widget<TextButton>(retry).onPressed!;
      await t.tap(retry);
      await t.pumpAndSettle();

      final loading = find.text(_loadingMore);
      final live = find.byWidgetPredicate(
        (w) =>
            w is Semantics &&
            w.properties.liveRegion == true &&
            w.properties.label == _loadingMore,
      );
      debugPrint(
        'LIBRARY_PAGE_ACTIVITY painted=${loading.evaluate().length} '
        'retry=${retry.evaluate().length} live=${live.evaluate().length}',
      );
      expect(requests, 1);
      expect(live, findsOneWidget);
      expect(loading.hitTestable(), findsOneWidget);
      expect(retry, findsNothing);
      expect(t.widget<TextButton>(_footerAction()).onPressed, isNull);
      expect(t.getRect(poster), original);
      retained();
      expect(requests, 1);

      hold.complete();
      await t.pumpAndSettle();
      expect(loading, findsNothing);
      expect(live, findsNothing);
      expect(poster.hitTestable(), findsOneWidget);
      expect(find.byKey(ValueKey(_fixtureTitles[1].url)), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'UI632 an inactive Library grid does not auto-request an underfilled page',
    (t) async {
      var requests = 0;
      final view = ValueNotifier(_page(loaded: 1, total: 3, active: false));
      await _mountPage(t, view, () async {
        requests++;
      });
      await t.pumpAndSettle();
      expect(requests, 0);
      view.value = _page(loaded: 1, total: 3, active: true);
      await t.pumpAndSettle();
      expect(requests, 1);
      await t.pumpAndSettle();
      expect(
        requests,
        1,
        reason: 'revealing a short shelf resumes exactly once',
      );
    },
  );

  testWidgets(
    'UI695 retrying a failed page appends a result without displacing cached scroll position',
    (t) async {
      final view = ValueNotifier(_page(failed: true));
      final pending = Completer<void>();
      var requested = 0;
      await _mountPage(t, view, () async {
        requested++;
        view.value = _page(loading: true);
        await pending.future;
        view.value = _page(loaded: 30, more: false);
      });
      await _reachFooter(t, _retry);
      final before = _position(t).pixels;
      expect(before, greaterThan(200));
      await t.tap(find.widgetWithText(TextButton, _retry));
      await t.pump();
      expect(requested, 1);
      expect(_position(t).pixels, closeTo(before, 1));
      pending.complete();
      await t.pumpAndSettle();
      expect(_position(t).pixels, closeTo(before, 1));
      expect(
        t.widget<LibraryItemsGrid>(find.byKey(_gridKey)).items,
        hasLength(30),
      );
      expect(find.text(_retry), findsNothing);
    },
  );

  testWidgets(
    'UI696 a server total shrinking to the cached count disables both the footer and auto loading',
    (t) async {
      final view = ValueNotifier(_page(loaded: 26, total: 55, failed: true));
      var requested = 0;
      await _mountPage(t, view, () async {
        requested++;
      });
      await _reachFooter(t, _retry);
      view.value = _page(loaded: 26, total: 26);
      await t.pumpAndSettle();
      final geometry = _position(t);
      geometry.jumpTo(geometry.maxScrollExtent);
      await t.pumpAndSettle();
      expect(find.text(_loadMore), findsNothing);
      expect(
        find.byKey(const ValueKey('library-lazy-loading-0')),
        findsNothing,
      );
      expect(requested, 0);
      expect(
        t.widget<LibraryItemsGrid>(find.byKey(_gridKey)).items,
        hasLength(26),
      );
    },
  );

  testWidgets(
    'UI697 unknown totals remain loadable without displaying an invented fraction',
    (t) async {
      final view = ValueNotifier(_page(loaded: 25, total: null, failed: true));
      var requested = 0;
      await _mountPage(t, view, () async {
        requested++;
      });
      await _reachFooter(t, _retry);
      view.value = _page(loaded: 25, total: null);
      await t.pumpAndSettle();
      final footer = find.byKey(const ValueKey('library-lazy-loading-0'));
      expect(
        find.descendant(of: footer, matching: find.textContaining('/')),
        findsNothing,
      );
      expect(
        find.widgetWithText(TextButton, _loadMore).hitTestable(),
        findsOneWidget,
      );
      await t.tap(find.widgetWithText(TextButton, _loadMore));
      await t.pumpAndSettle();
      expect(requested, 1);
    },
  );

  testWidgets(
    'UI698 a keyboard retry is actionable without clicking a cached poster',
    (t) async {
      final view = ValueNotifier(_page(loaded: 2, total: 25, failed: true));
      var requested = 0;
      await _mountPage(t, view, () async {
        requested++;
      });
      await t.pumpAndSettle();
      final action = find.widgetWithText(TextButton, _retry).hitTestable();
      final element = t.element(action);
      bool insideButton() {
        var contained = false;
        FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
          if (e == element) contained = true;
          return !contained;
        });
        return contained;
      }

      for (var i = 0; i < 12 && !insideButton(); i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
      }
      expect(insideButton(), isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(requested, 1);
      expect(
        find.byKey(const ValueKey('https://library.test/0')).hitTestable(),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'UI700 the Library failure route offers Downloads without falsely calling it an internet outage',
    (t) async {
      final fake = _ShelfFetch();
      final router = await _mountError(t, fake);
      expect(find.text('تعذّر تحميل المحتوى').hitTestable(), findsOneWidget);
      expect(find.text('تعذر الاتصال بالإنترنت'), findsNothing);
      await t.tap(
        find.widgetWithText(OutlinedButton, 'التنزيلات').hitTestable(),
      );
      await t.pumpAndSettle();
      expect(find.text('Saved archive fixture').hitTestable(), findsOneWidget);
      expect(
        router.routeInformationProvider.value.uri.path,
        const DownloadsRoute().location,
      );
      expect(fake.requested, isEmpty);
    },
  );

  testWidgets(
    'UI701 retry requests the failed shelf and media kind exactly once while awaiting a result',
    (t) async {
      final fake = _ShelfFetch();
      await _mountError(t, fake);
      final button = find.widgetWithText(FilledButton, _retry).hitTestable();
      await t.tap(button);
      await t.tap(button, warnIfMissed: false);
      await t.pump();
      expect(fake.requested, [
        (LibraryMediaKind.manga, LibraryCategory.planToWatch),
      ]);
      expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, _retry))
            .onPressed,
        isNull,
      );
      fake.hold.complete();
      await t.pumpAndSettle();
      expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, _retry))
            .onPressed,
        isNotNull,
      );
    },
  );
}
