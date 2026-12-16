import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/more/presentation/recent_watched_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/catalog_page.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:crypto/crypto.dart';
// Match the app's Material compatibility API.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/memory_storage_service.dart';

part 'recent_watched_ownership_cases.dart';

const _screenshot = ValueKey('recent-watched-render-work');
const _emptyLabel = 'لا توجد مشاهدات حتى الآن';
const _font = 'C21RecentReadex';

// Blank legacy manga posters are a known miss, not a remote lookup.
class _NoArtwork extends Fake implements ArtworkFallbackService {
  @override
  ({String? cover, String? banner}) cachedManga(int? malId, String title) =>
      (cover: null, banner: null);
}

class _OfflineHistory extends WatchHistory {
  _OfflineHistory(this.initial, {this.removeAction});

  final List<HistoryItem> initial;
  final Future<void> Function()? removeAction;
  final List<Completer<void>> requests = [];
  final List<MultimediaItem> removed = [];

  @override
  List<HistoryItem> build() => initial;

  @override
  Future<void> refreshFromServer() {
    final request = Completer<void>();
    requests.add(request);
    return request.future;
  }

  void publish(List<HistoryItem> rows) {
    state = List<HistoryItem>.unmodifiable(rows);
  }

  @override
  Future<bool> removeSelectedFromHistory(
    MultimediaItem item, {
    required bool Function() isCurrent,
  }) async {
    expect(isCurrent(), isTrue);
    removed.add(item);
    await removeAction?.call();
    publish(state.where((row) => row.item.url != item.url).toList());
    return true;
  }
}

final _recentDelete = find.byKey(const ValueKey('library-delete-selection'));

Future<void> _approveRecentRemoval(WidgetTester tester) async {
  await tester.tap(_recentDelete.hitTestable());
  await tester.pumpAndSettle();
  expect(find.text('حذف هذا العنوان؟'), findsOneWidget);
  expect(find.text('من «آخر المشاهدات» فقط.'), findsOneWidget);
  await tester.tap(
    find.descendant(
      of: find.byType(AlertDialog),
      matching: find.widgetWithText(FilledButton, 'حذف'),
    ),
  );
  await tester.pumpAndSettle();
}

class _Notifications extends NotificationService {
  final List<String> messages = [];
  final List<String> errors = [];

  @override
  void showError(
    String message, {
    String? title,
    IconData? icon,
    Duration duration = NotificationService.defaultDuration,
  }) {
    errors.add(message);
  }

  @override
  void showSuccess(
    String message, {
    String? title,
    IconData? icon,
    Duration duration = NotificationService.defaultDuration,
  }) {
    messages.add(message);
  }
}

List<HistoryItem> _rows([int count = 96]) => List.generate(
  count,
  (i) => HistoryItem(
    item: MultimediaItem(
      title: 'حكاية ${i + 1}',
      url: 'https://fixture.test/title/$i',
      posterUrl: '',
      contentType: MultimediaContentType.anime,
      year: 2000 + i % 20,
    ),
    timestamp: count - i,
    position: 2000,
    duration: 9000,
  ),
  growable: false,
);

Future<void> _open(
  WidgetTester tester,
  _OfflineHistory offline, {
  required Size size,
  required _Notifications notifications,
  required List<MultimediaItem> visited,
  ValueNotifier<bool>? active,
  bool light = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (context, _) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => active == null
                      ? const RecentWatchedScreen()
                      : ValueListenableBuilder<bool>(
                          valueListenable: active,
                          builder: (_, visible, child) =>
                              TickerMode(enabled: visible, child: child!),
                          child: const RecentWatchedScreen(),
                        ),
                ),
              ),
              child: const Text('افتح قائمة المشاهدات'),
            ),
          ),
        ),
      ),
      GoRoute(
        path: '/manga-details',
        builder: (_, state) {
          final item = (state.extra! as MangaDetailsRouteExtra).item;
          return Scaffold(body: Text('مانجا: ${item.title}'));
        },
      ),
      GoRoute(
        path: '/details',
        builder: (context, state) {
          final item = (state.extra! as DetailsRouteExtra).item;
          if (visited.isEmpty || !identical(visited.last, item)) {
            visited.add(item);
          }
          return Scaffold(
            body: Center(
              child: TextButton(
                onPressed: context.pop,
                child: Text('عودة من ${item.title}'),
              ),
            ),
          );
        },
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        watchHistoryProvider.overrideWith(() => offline),
        artworkFallbackServiceProvider.overrideWith((_) => _NoArtwork()),
        notificationServiceProvider.overrideWithValue(notifications),
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        activeProviderProvider.overrideWithValue(null),
      ],
      child: RepaintBoundary(
        key: _screenshot,
        child: MaterialApp.router(
          theme: light
              ? AppTheme.createLightTheme(null)
              : ThemeData(fontFamily: _font),
          locale: const Locale('ar'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          routerConfig: router,
        ),
      ),
    ),
  );
  await tester.tap(find.text('افتح قائمة المشاهدات'));
  await tester.pump();
  // Use bounded pumps: the empty initial pull has a running shimmer.
  await tester.pump(const Duration(milliseconds: 350));
  expect(find.byType(RecentWatchedScreen), findsOneWidget);
  if (active?.value != false) expect(offline.requests, hasLength(1));
  expect(
    Directionality.of(tester.element(find.byType(RecentWatchedBody))),
    TextDirection.rtl,
  );
}

Future<String?> _rgba(WidgetTester tester) => tester.runAsync(() async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_screenshot),
  );
  final image = await boundary.toImage();
  try {
    final bytes = (await image.toByteData())!;
    return sha256
        .convert(
          bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
        )
        .toString();
  } finally {
    image.dispose();
  }
});

Map<Key, MultimediaCard> _mountedCards(WidgetTester tester) => {
  for (final card in tester.widgetList<MultimediaCard>(
    find.byType(MultimediaCard),
  ))
    card.key!: card,
};

int _outerPaintBoundaries(WidgetTester tester, Key key) {
  final card = find.byKey(key);
  RenderObject? parent = tester.renderObject<RenderObject>(card).parent;
  var count = 0;
  while (parent != null && parent is! RenderSliverGrid) {
    if (parent is RenderRepaintBoundary) count++;
    parent = parent.parent;
  }
  expect(parent, isA<RenderSliverGrid>());
  expect(
    find.descendant(of: card, matching: find.byType(RepaintBoundary)),
    findsWidgets,
  );
  return count;
}

void main() {
  _recentOwnershipCases();
  setUpAll(() async {
    final loader = FontLoader(_font)
      ..addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-Regular.ttf'),
      );
    await loader.load();
  });

  for (final size in [const Size(390, 844), const Size(1280, 800)]) {
    testWidgets(
      'populated RTL Recent Watched avoids work on no-op refreshes at ${size.width}',
      (tester) async {
        addTearDown(tester.view.reset);
        final rows = _rows();
        final offline = _OfflineHistory(rows);
        final notifications = _Notifications();
        addTearDown(notifications.dispose);
        final visited = <MultimediaItem>[];
        await _open(
          tester,
          offline,
          size: size,
          notifications: notifications,
          visited: visited,
        );

        await tester.pumpAndSettle();
        final cardFinder = find.byType(MultimediaCard);
        final gridFinder = find.byType(CatalogBody);
        final firstKey = ValueKey('recent-${rows.first.item.url}');
        final initialCards = _mountedCards(tester);
        expect(initialCards, contains(firstKey));
        expect(initialCards.length, greaterThan(3));
        final visible = cardFinder.hitTestable();
        final outerBoundaries = initialCards.keys.fold<int>(
          0,
          (total, key) => total + _outerPaintBoundaries(tester, key),
        );
        final hashes = <String?>[await _rgba(tester)];
        var gridUpdates = 0;
        var rowUpdates = 0;

        Future<void> finishRefresh({required bool fail}) async {
          final beforeGrid = tester.widget<CatalogBody>(gridFinder);
          final before = _mountedCards(tester);
          if (fail) {
            offline.requests.last.completeError(
              StateError('offline rehearsal'),
            );
          } else {
            offline.requests.last.complete();
          }
          await tester.pumpAndSettle();
          final afterGrid = tester.widget<CatalogBody>(gridFinder);
          if (!identical(beforeGrid, afterGrid)) gridUpdates++;
          final after = _mountedCards(tester);
          expect(after.keys, orderedEquals(before.keys));
          for (final key in before.keys) {
            if (!identical(before[key], after[key])) rowUpdates++;
          }
        }

        await finishRefresh(fail: false);
        hashes.add(await _rgba(tester));
        for (var i = 0; i < 5; i++) {
          final refresh = tester.state<RefreshIndicatorState>(
            find.byType(RefreshIndicator),
          );
          unawaited(refresh.show());
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));
          expect(offline.requests, hasLength(i + 2));
          await finishRefresh(fail: i == 2);
        }
        hashes.add(await _rgba(tester));

        // Compare matched interaction stages across A/B. Route focus and
        // refresh-indicator frames need not be identical to each other.
        expect(hashes, everyElement(isNotNull));
        expect(visible, findsWidgets);

        // Exercise a true changed playback snapshot, including reordering and
        // replacing a title; this is intentionally not a cached no-op.
        final newest = HistoryItem(
          item: MultimediaItem(
            title: 'عنوان محدّث',
            url: rows[3].item.url,
            posterUrl: '',
            contentType: MultimediaContentType.anime,
          ),
          position: 6000,
          duration: 9000,
          timestamp: 120,
        );
        offline.publish([
          for (final row in rows)
            if (!identical(row, rows[3])) row,
          newest,
        ]);
        await tester.pumpAndSettle();
        final newestKey = ValueKey('recent-${newest.item.url}');
        expect(_mountedCards(tester).keys.first, newestKey);
        expect(find.text('عنوان محدّث'), findsWidgets);
        hashes.add(await _rgba(tester));

        await tester.tap(find.byKey(newestKey));
        await tester.pumpAndSettle();
        expect(visited.single, same(newest.item));
        await tester.tap(find.text('عودة من عنوان محدّث'));
        await tester.pumpAndSettle();
        expect(_mountedCards(tester).keys.first, newestKey);

        await tester.longPress(find.byKey(newestKey));
        await tester.pumpAndSettle();
        expect(offline.removed, isEmpty);
        await _approveRecentRemoval(tester);
        expect(offline.removed.single, same(newest.item));
        expect(notifications.messages.single, contains('عنوان محدّث'));
        expect(find.byKey(newestKey), findsNothing);
        expect(_mountedCards(tester).keys.first, firstKey);
        hashes.add(await _rgba(tester));

        // Scroll with the real sliver and keep the published order after returning.
        final grid = find.byType(GridView);
        await tester.drag(grid, const Offset(0, -420));
        await tester.pumpAndSettle();
        expect(
          tester
              .state<ScrollableState>(find.byType(Scrollable).first)
              .position
              .pixels,
          greaterThan(0),
        );
        final back = find.byType(AppBackButton).hitTestable().last;
        await tester.tap(back);
        await tester.pumpAndSettle();
        expect(find.byType(RecentWatchedScreen), findsNothing);
        expect(find.text('افتح قائمة المشاهدات'), findsOneWidget);

        debugPrint(
          'C21_RECENT ${size.width} mounted=${initialCards.length} outer=$outerBoundaries grids=$gridUpdates rows=$rowUpdates rgba=${hashes.join(',')}',
        );
        const isStock = bool.fromEnvironment('C21_RECENT_STOCK');
        expect(gridUpdates, isStock ? 6 : 0);
        expect(rowUpdates, isStock ? greaterThan(0) : 0);
        expect(outerBoundaries, isStock ? initialCards.length : 0);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'UI544 empty Recent Watched distinguishes a failed refresh from an empty history',
    (tester) async {
      addTearDown(tester.view.reset);
      final offline = _OfflineHistory(const []);
      final notifications = _Notifications();
      addTearDown(notifications.dispose);
      await _open(
        tester,
        offline,
        size: const Size(390, 844),
        notifications: notifications,
        visited: [],
      );
      expect(find.byType(AnimeCatalogShimmer), findsOneWidget);
      expect(find.text(_emptyLabel), findsNothing);
      offline.requests.single.completeError(StateError('offline'));
      await tester.pumpAndSettle();
      expect(find.byType(AnimeCatalogShimmer), findsNothing);
      expect(find.text(_emptyLabel), findsNothing);
      expect(find.text('تعذّر تحميل آخر المشاهدات'), findsOneWidget);

      final retry = find.text('إعادة المحاولة').hitTestable();
      expect(retry, findsOneWidget);
      await tester.tap(retry);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(offline.requests, hasLength(2));
      offline.publish(_rows(4));
      offline.requests.last.complete();
      await tester.pumpAndSettle();
      expect(find.text(_emptyLabel), findsNothing);
      expect(find.byType(MultimediaCard), findsNWidgets(4));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'UI545 successful empty history is kept distinct from a network failure',
    (tester) async {
      addTearDown(tester.view.reset);
      final offline = _OfflineHistory([]);
      final notifications = _Notifications();
      addTearDown(notifications.dispose);
      await _open(
        tester,
        offline,
        size: const Size(390, 844),
        notifications: notifications,
        visited: [],
      );
      offline.requests.single.complete();
      await tester.pumpAndSettle();
      expect(find.text(_emptyLabel), findsOneWidget);
      expect(find.text('إعادة المحاولة'), findsNothing);
      expect(notifications.errors, isEmpty);
    },
  );

  testWidgets(
    'UI546 manual pull during first refresh joins the request instead of issuing another',
    (tester) async {
      addTearDown(tester.view.reset);
      final offline = _OfflineHistory(_rows(3));
      final notifications = _Notifications();
      addTearDown(notifications.dispose);
      await _open(
        tester,
        offline,
        size: const Size(390, 844),
        notifications: notifications,
        visited: [],
      );
      final refresh = tester.state<RefreshIndicatorState>(
        find.byType(RefreshIndicator),
      );
      unawaited(refresh.show());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(offline.requests, hasLength(1));
      expect(find.byType(MultimediaCard), findsNWidgets(3));
      offline.requests.single.complete();
      await tester.pumpAndSettle();
      unawaited(refresh.show());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(offline.requests, hasLength(2));
      offline.requests.last.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'UI582 manual pull joined to a failing entry refresh still acknowledges the failed request once',
    (tester) async {
      addTearDown(tester.view.reset);
      final offline = _OfflineHistory(_rows(3));
      final notifications = _Notifications();
      addTearDown(notifications.dispose);
      await _open(
        tester,
        offline,
        size: const Size(390, 844),
        notifications: notifications,
        visited: [],
      );
      final refresh = tester.state<RefreshIndicatorState>(
        find.byType(RefreshIndicator),
      );
      unawaited(refresh.show());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(offline.requests, hasLength(1));
      offline.requests.single.completeError(StateError('rehearsal'));
      await tester.pumpAndSettle();
      expect(
        notifications.errors.single,
        contains('السجل المحفوظ لا يزال متاحًا'),
      );
      expect(find.byType(MultimediaCard), findsNWidgets(3));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'UI547 failed deliberate refresh preserves cached history but explains what failed',
    (tester) async {
      addTearDown(tester.view.reset);
      final offline = _OfflineHistory(_rows(3));
      final notifications = _Notifications();
      addTearDown(notifications.dispose);
      await _open(
        tester,
        offline,
        size: const Size(390, 844),
        notifications: notifications,
        visited: [],
      );
      offline.requests.single.complete();
      await tester.pumpAndSettle();
      final refresh = tester.state<RefreshIndicatorState>(
        find.byType(RefreshIndicator),
      );
      unawaited(refresh.show());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      offline.requests.last.completeError(
        StateError('private-history-endpoint'),
      );
      await tester.pumpAndSettle();
      expect(find.byType(MultimediaCard), findsNWidgets(3));
      expect(
        notifications.errors.single,
        contains('السجل المحفوظ لا يزال متاحًا'),
      );
      expect(
        notifications.errors.single,
        isNot(contains('private-history-endpoint')),
      );
    },
  );

  testWidgets(
    'UI548 a rejected batch removal leaves its title selected for retry',
    (tester) async {
      addTearDown(tester.view.reset);
      var attempts = 0;
      final offline = _OfflineHistory(
        _rows(3),
        removeAction: () async {
          if (++attempts == 1) throw StateError('private-history-id');
        },
      );
      final notifications = _Notifications();
      addTearDown(notifications.dispose);
      await _open(
        tester,
        offline,
        size: const Size(390, 844),
        notifications: notifications,
        visited: [],
      );
      offline.requests.single.complete();
      await tester.pumpAndSettle();
      final card = find.byType(MultimediaCard).first;
      await tester.longPress(card);
      await tester.pumpAndSettle();
      await _approveRecentRemoval(tester);
      expect(notifications.messages, isEmpty);
      expect(
        notifications.errors.single,
        contains('تعذّر حذف بعض العناوين من آخر المشاهدات'),
      );
      expect(
        notifications.errors.single,
        isNot(contains('private-history-id')),
      );
      expect(find.byType(MultimediaCard), findsNWidgets(3));
      expect(find.text('1 محدد'), findsOneWidget);
      await _approveRecentRemoval(tester);
      expect(notifications.messages.single, contains('حكاية 1'));
      expect(attempts, 2);
      expect(find.byType(MultimediaCard), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'UI549 an in-flight batch cannot be submitted again or changed by a long press',
    (tester) async {
      addTearDown(tester.view.reset);
      final hold = Completer<void>();
      final offline = _OfflineHistory(
        _rows(3),
        removeAction: () => hold.future,
      );
      final notifications = _Notifications();
      addTearDown(notifications.dispose);
      await _open(
        tester,
        offline,
        size: const Size(390, 844),
        notifications: notifications,
        visited: [],
      );
      offline.requests.single.complete();
      await tester.pumpAndSettle();
      final card = find.byType(MultimediaCard).first;
      await tester.longPress(card);
      await tester.pumpAndSettle();
      await _approveRecentRemoval(tester);
      expect(tester.widget<FilledButton>(_recentDelete).onPressed, isNull);
      await tester.longPress(card);
      await tester.pump();
      expect(offline.removed, hasLength(1));
      hold.complete();
      await tester.pumpAndSettle();
      expect(notifications.messages, hasLength(1));
      expect(find.byType(MultimediaCard), findsNWidgets(2));
    },
  );

  testWidgets(
    'UI570 failed watch history has a reachable retry in a short high-text-scale pane',
    (tester) async {
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final offline = _OfflineHistory([]);
      final notifications = _Notifications();
      addTearDown(notifications.dispose);
      await _open(
        tester,
        offline,
        size: const Size(610, 190),
        notifications: notifications,
        visited: [],
      );
      offline.requests.single.completeError(StateError('disconnected'));
      await tester.pumpAndSettle();
      final retry = find.text('إعادة المحاولة');
      expect(retry, findsOneWidget);
      await tester.ensureVisible(retry);
      await tester.pumpAndSettle();
      expect(retry.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'UI550 a removal finishing after navigation does not toast on the prior route',
    (tester) async {
      addTearDown(tester.view.reset);
      final hold = Completer<void>();
      final offline = _OfflineHistory(
        _rows(3),
        removeAction: () => hold.future,
      );
      final notifications = _Notifications();
      addTearDown(notifications.dispose);
      await _open(
        tester,
        offline,
        size: const Size(390, 844),
        notifications: notifications,
        visited: [],
      );
      offline.requests.single.complete();
      await tester.pumpAndSettle();
      await tester.longPress(find.byType(MultimediaCard).first);
      await tester.pumpAndSettle();
      await _approveRecentRemoval(tester);
      await tester.tap(find.byType(AppBackButton).hitTestable().last);
      await tester.pumpAndSettle();
      expect(find.byType(RecentWatchedScreen), findsNothing);
      hold.complete();
      await tester.pumpAndSettle();
      expect(notifications.messages, isEmpty);
      expect(notifications.errors, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
