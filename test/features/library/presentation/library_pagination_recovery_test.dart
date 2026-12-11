import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/features/library/presentation/widgets/bookmarks_tab.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

const _retry = 'إعادة المحاولة';
const _loadMore = 'تحميل المزيد';
const _gridKey = ValueKey('pagination-guard-grid');

typedef _Page = ({
  int loaded,
  int? total,
  bool more,
  bool active,
  bool failed,
  bool loading,
});

_Page _page({
  int loaded = 21,
  int? total = 90,
  bool more = true,
  bool active = true,
  bool failed = false,
  bool loading = false,
}) => (
  loaded: loaded,
  total: total,
  more: more,
  active: active,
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
      home: Scaffold(
        body: ValueListenableBuilder<_Page>(
          valueListenable: view,
          builder: (_, state, _) => TickerMode(
            enabled: state.active,
            child: LibraryItemsGrid(
              key: _gridKey,
              items: _fixtureTitles.take(state.loaded).toList(),
              totalCount: state.total,
              hasMore: state.more,
              loadFailed: state.failed,
              loadingMore: state.loading,
              onLoadMore: next,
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

Future<GoRouter> _mountError(WidgetTester t, _ShelfFetch fake) async {
  final route = const DownloadsRoute().location;
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => const Scaffold(
          body: LibraryShelfNetworkError(
            mediaKind: LibraryMediaKind.manga,
            category: LibraryCategory.planToWatch,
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
