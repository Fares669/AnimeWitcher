part of 'library_filter_save_test.dart';

// Real phone tab navigation; the only service here supplies a synthetic
// session ID, and all synchronization is controlled by local Completers.
class _SwapAccount extends _LocalAccount {
  String? uid = 'fixture-A';
  @override
  String? get accountUid => uid;
  @override
  bool get isSignedIn => uid != null;
}

class _HeldHistory extends _History {
  _HeldHistory({this.empty = false, this.throwAtStart = false});
  final bool empty;
  bool throwAtStart;
  final requests = <Completer<void>>[];
  final owners = <String?>[];
  @override
  List<HistoryItem> build() {
    // Mirror the real history repository's dependency without mounting it.
    ref.read(animeWitcherAccountServiceProvider);
    return empty
        ? const []
        : [
            HistoryItem.fromMap({
              'title': 'رحلة القمر',
              'url': 'https://fixture.test/local',
              'type': 'anime',
              'timestamp': 500,
            }),
          ];
  }

  @override
  Future<void> refreshFromServer() {
    owners.add(ref.read(animeWitcherAccountServiceProvider).accountUid);
    if (throwAtStart) {
      throwAtStart = false;
      throw StateError('fixture-sync-error');
    }
    final gate = Completer<void>();
    requests.add(gate);
    return gate.future;
  }

  void finish({bool failure = false}) {
    for (final gate in requests) {
      if (gate.isCompleted) continue;
      if (failure) {
        gate.completeError(StateError('fixture-disconnected'));
      } else {
        gate.complete();
      }
    }
  }
}

void _recentFlightCases() {
  group('Library history flight', () {
    late _SwapAccount account;
    setUp(() => account = _SwapAccount());

    Future<_HeldHistory> open(
      WidgetTester t, {
      bool empty = false,
      bool synchronousError = false,
      ValueNotifier<bool>? branch,
    }) async {
      final history = _HeldHistory(
        empty: empty,
        throwAtStart: synchronousError,
      );
      await _route(
        t,
        open: false,
        history: history,
        account: account,
        branch: branch,
      );
      expect(history.owners, ['fixture-A']);
      return history;
    }

    Future<void> tab(WidgetTester t, [String key = 'recent']) async {
      final target = find.byKey(ValueKey('library-list-tab-$key'));
      await t.ensureVisible(target);
      await t.pump(const Duration(milliseconds: 250));
      await t.tap(target.hitTestable());
      await t.pump();
      for (var i = 0; i < 5; i++) {
        await t.pump(const Duration(milliseconds: 110));
      }
      expect(t.takeException(), isNull);
    }

    Future<void> settle(
      WidgetTester t,
      _HeldHistory history, {
      bool failure = false,
    }) async {
      history.finish(failure: failure);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    }

    ProviderContainer scope(WidgetTester t) => ProviderScope.containerOf(
      t.element(find.byType(LibraryScreen)),
      listen: false,
    );
    Future<void> pull(WidgetTester t) async {
      final body = t.widget<CatalogBody>(find.byType(CatalogBody));
      unawaited(body.onRefresh!());
      await t.pump();
    }

    testWidgets(
      'Opening Recent before the Library count resolves shares one history read, with cached cards still ready',
      (t) async {
        final h = await open(t);
        await tab(t);
        expect(
          find.byKey(const ValueKey('recent-https://fixture.test/local')),
          findsOneWidget,
        );
        expect(find.text('رحلة القمر'), findsWidgets);
        await settle(t, h);
        expect(h.requests, hasLength(1));
      },
    );
    testWidgets(
      'An empty shelf observes the warm error and Retry starts a fresh operation',
      (t) async {
        final h = await open(t, empty: true);
        await tab(t);
        await settle(t, h, failure: true);
        final retry = find.widgetWithText(FilledButton, 'إعادة المحاولة');
        expect(retry, findsOneWidget);
        await t.tap(retry);
        await t.pump();
        await settle(t, h);
        expect(find.text('لا توجد مشاهدات حتى الآن'), findsOneWidget);
        expect(h.requests, hasLength(2));
      },
    );
    testWidgets(
      'A completed warm-up must not become a permanent cache for later user entries',
      (t) async {
        final h = await open(t);
        await settle(t, h);
        await tab(t);
        await settle(t, h);
        await tab(t, 'watching');
        await tab(t);
        await settle(t, h);
        expect(h.requests, hasLength(3));
      },
    );
    testWidgets(
      'Closing and reopening the tab while its regular entry is pending stays single-flight',
      (t) async {
        final h = await open(t);
        await settle(t, h);
        await tab(t);
        await tab(t, 'watching');
        await tab(t);
        await settle(t, h);
        expect(h.requests, hasLength(2));
      },
    );
    testWidgets(
      'An account change before a first visit may not claim the previous warm-up',
      (t) async {
        final h = await open(t);
        account.uid = 'fixture-B';
        await tab(t);
        await settle(t, h);
        expect(h.owners, ['fixture-A', 'fixture-B']);
      },
    );
    testWidgets(
      'Replacing a revision under the same UID invalidates a warm-up without refreshing in the background',
      (t) async {
        final h = await open(t);
        scope(t).read(accountDataRevisionProvider.notifier).bump();
        await t.pumpAndSettle();
        expect(h.requests, hasLength(1));
        await tab(t);
        await settle(t, h);
        expect(h.requests, hasLength(2));
      },
    );
    testWidgets(
      'Old account completion cannot evict the new user’s in-flight read',
      (t) async {
        final h = await open(t);
        account.uid = 'fixture-B';
        await tab(t);
        expect(h.requests, hasLength(2));
        await tab(t, 'watching');
        h.requests.first.complete();
        await t.pumpAndSettle();
        await tab(t);
        await settle(t, h);
        expect(h.owners, ['fixture-A', 'fixture-B']);
      },
    );
    testWidgets(
      'A manual refresh after account replacement cannot join a previous user’s active tab operation',
      (t) async {
        final h = await open(t);
        await settle(t, h);
        await tab(t);
        account.uid = 'fixture-B';
        await pull(t);
        await settle(t, h);
        expect(h.owners, ['fixture-A', 'fixture-A', 'fixture-B']);
      },
    );
    testWidgets(
      'A late previous-account failure cannot replace the new empty account with a retry error',
      (t) async {
        final h = await open(t, empty: true);
        await settle(t, h);
        await tab(t);
        account.uid = 'fixture-B';
        scope(t).read(accountDataRevisionProvider.notifier).bump();
        await t.pump();
        await settle(t, h, failure: true);
        expect(find.text('تعذّر تحميل آخر المشاهدات'), findsNothing);
        expect(find.text('لا توجد مشاهدات حتى الآن'), findsOneWidget);
        expect(h.requests, hasLength(2));
      },
    );
    testWidgets(
      'A replaced account no longer inherits an already visible retry button',
      (t) async {
        final h = await open(t, empty: true);
        await settle(t, h);
        await tab(t);
        await settle(t, h, failure: true);
        final retry = find.widgetWithText(FilledButton, 'إعادة المحاولة');
        expect(retry, findsOneWidget);
        account.uid = 'fixture-B';
        scope(t).read(accountDataRevisionProvider.notifier).bump();
        await t.pumpAndSettle();
        expect(retry, findsNothing);
        expect(find.text('لا توجد مشاهدات حتى الآن'), findsOneWidget);
        expect(h.requests, hasLength(2));
      },
    );
    group('Pending account swap', () {
      testWidgets(
        'An empty new session is never blocked on a stalled operation owned by the previous account',
        (t) async {
          final h = await open(t, empty: true);
          await settle(t, h);
          await tab(t);
          expect(
            t.widget<CatalogBody>(find.byType(CatalogBody)).isLoading,
            isTrue,
          );
          account.uid = 'fixture-B';
          scope(t).read(accountDataRevisionProvider.notifier).bump();
          await t.pump();
          await t.pump(const Duration(milliseconds: 400));
          expect(h.requests.last.isCompleted, isFalse);
          expect(
            t.widget<CatalogBody>(find.byType(CatalogBody)).isLoading,
            isFalse,
          );
          expect(find.text('لا توجد مشاهدات حتى الآن'), findsOneWidget);
          expect(h.requests, hasLength(2));
          await settle(t, h);
        },
      );
      testWidgets(
        'A queued retry for the old account cannot issue an unexpected read on its replacement',
        (t) async {
          final h = await open(t, empty: true);
          await settle(t, h);
          await tab(t);
          await settle(t, h, failure: true);
          final retry = t
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'إعادة المحاولة'),
              )
              .onPressed!;
          account.uid = 'fixture-B';
          scope(t).read(accountDataRevisionProvider.notifier).bump();
          retry();
          await t.pump();
          await settle(t, h);
          expect(h.owners, ['fixture-A', 'fixture-A']);
        },
      );
    });
    testWidgets(
      'Synchronous rejection does not poison the next visible entry',
      (t) async {
        final h = await open(t, synchronousError: true);
        await tab(t);
        await settle(t, h);
        expect(h.owners, hasLength(2));
        expect(
          find.byKey(const ValueKey('recent-https://fixture.test/local')),
          findsOneWidget,
        );
        expect(find.text('رحلة القمر'), findsWidgets);
      },
    );
    testWidgets(
      'Disposing the Library during warm-up does not transfer its pending read into a new route',
      (t) async {
        final visible = ValueNotifier(true);
        addTearDown(visible.dispose);
        final h = await open(t, branch: visible);
        visible.value = false;
        await t.pumpAndSettle();
        visible.value = true;
        await t.pumpAndSettle();
        await settle(t, h);
        expect(h.requests, hasLength(2));
      },
    );
  });
}
