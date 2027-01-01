part of 'recent_watched_render_work_test.dart';

// The only destinations are the existing Recent route and the local text
// stubs in _open. Never mount real detail screens or external providers.
void _recentOwnershipCases() {
  group('Recent shelf ownership', () {
    setUpAll(loadArabicSurfaceFonts);
    final first = find.byType(MultimediaCard).first;
    final body = find.byType(CatalogBody);
    late _Notifications notices;
    late List<MultimediaItem> visited;
    late ValueNotifier<bool> active;

    setUp(() {
      active = ValueNotifier(true);
      notices = _Notifications();
      visited = [];
      addTearDown(active.dispose);
      addTearDown(notices.dispose);
    });

    Future<_OfflineHistory> open(
      WidgetTester t, {
      List<HistoryItem>? rows,
      bool light = false,
      bool settle = true,
      Future<void> Function()? remove,
    }) async {
      addTearDown(t.view.reset);
      final fake = _OfflineHistory(rows ?? _rows(3), removeAction: remove);
      await _open(
        t,
        fake,
        size: const Size(390, 844),
        notifications: notices,
        visited: visited,
        active: active,
        light: light,
      );
      if (settle) {
        fake.requests.single.complete();
        await t.pumpAndSettle();
      }
      return fake;
    }

    Future<NavigatorState> cover(WidgetTester t) async {
      final nav = Navigator.of(t.element(body));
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

    Future<void> completeLast(
      WidgetTester t,
      _OfflineHistory fake, {
      bool fail = false,
    }) async {
      await t.pump();
      if (fake.requests.isNotEmpty && !fake.requests.last.isCompleted) {
        if (fail) {
          fake.requests.last.completeError(StateError('fixture offline'));
        } else {
          fake.requests.last.complete();
        }
      }
      await t.pumpAndSettle();
    }

    testWidgets(
      'Mounting a hidden Recent pane defers the first refresh to actual entry',
      (t) async {
        active.value = false;
        final fake = await open(t, settle: false);
        await t.pump();
        expect(fake.requests, isEmpty);
        active.value = true;
        await t.pump();
        await completeLast(t, fake);
        expect(fake.requests, hasLength(1));
        active.value = false;
        await t.pump();
        active.value = true;
        await t.pumpAndSettle();
        expect(fake.requests, hasLength(1));
      },
    );
    testWidgets(
      'A hidden branch cannot re-open the last visible history poster',
      (t) async {
        await open(t);
        final tap = t.widget<MultimediaCard>(first).onTap;
        active.value = false;
        await t.pumpAndSettle();
        tap();
        await t.pumpAndSettle();
        expect(visited, isEmpty);
        active.value = true;
        await t.pumpAndSettle();
        await t.tap(first);
        await t.pumpAndSettle();
        expect(visited.single.title, 'حكاية 1');
      },
    );
    testWidgets(
      'An old long press cannot select a title behind another route',
      (t) async {
        final fake = await open(t);
        final press = t.widget<MultimediaCard>(first).onSelectionLongPress!;
        final nav = await cover(t);
        expect(press(), isFalse);
        await t.pumpAndSettle();
        expect(fake.removed, isEmpty);
        expect(notices.messages, isEmpty);
        nav.pop();
        await t.pumpAndSettle();
        expect(_recentDelete, findsNothing);
        await t.longPress(first);
        await t.pumpAndSettle();
        expect(fake.removed, isEmpty);
        await _approveRecentRemoval(t);
        expect(fake.removed.single.title, 'حكاية 1');
      },
    );
    testWidgets(
      'An already running deletion may finish but cannot toast over the next screen',
      (t) async {
        final gate = Completer<void>();
        final fake = await open(t, remove: () => gate.future);
        await t.longPress(first);
        await t.pumpAndSettle();
        await _approveRecentRemoval(t);
        final nav = await cover(t);
        gate.complete();
        await t.pumpAndSettle();
        expect(fake.removed.single.title, 'حكاية 1');
        expect(notices.messages, isEmpty);
        nav.pop();
        await t.pumpAndSettle();
        expect(find.byType(MultimediaCard), findsNWidgets(2));
        expect(notices.messages, isEmpty);
      },
    );
    testWidgets(
      'A removal failing after the shell switches leaves cached history without stale errors',
      (t) async {
        final gate = Completer<void>();
        await open(t, remove: () => gate.future);
        await t.longPress(first);
        await t.pumpAndSettle();
        await _approveRecentRemoval(t);
        active.value = false;
        await t.pump();
        gate.completeError(StateError('fixture-only'));
        await t.pumpAndSettle();
        expect(notices.errors, isEmpty);
        expect(t.takeException(), isNull);
        active.value = true;
        await t.pumpAndSettle();
        expect(find.byType(MultimediaCard), findsNWidgets(3));
        await _approveRecentRemoval(t);
        expect(notices.errors.single, contains('تعذّر حذف بعض العناوين'));
      },
    );
    testWidgets(
      'The old gesture cannot delete a replacement history row sharing the original URL before repaint',
      (t) async {
        final rows = _rows(2);
        final fake = await open(t, rows: rows);
        final press = t.widget<MultimediaCard>(first).onSelectionLongPress!;
        final replacement = HistoryItem(
          item: MultimediaItem(
            title: 'نسخة جديدة',
            url: rows.first.item.url,
            posterUrl: '',
          ),
          timestamp: 50,
          duration: 10,
          position: 4,
        );
        fake.publish([replacement]);
        expect(press(), isFalse);
        await t.pumpAndSettle();
        expect(fake.removed, isEmpty);
        expect(t.widget<MultimediaCard>(first).title, 'نسخة جديدة');
        expect(_recentDelete, findsNothing);
        await t.longPress(first);
        await t.pumpAndSettle();
        await _approveRecentRemoval(t);
        expect(fake.removed.single, same(replacement.item));
      },
    );
    testWidgets(
      'A stale poster cannot open a title erased by a newer history snapshot',
      (t) async {
        final rows = _rows(2);
        final fake = await open(t, rows: rows);
        final tap = t.widget<MultimediaCard>(first).onTap;
        fake.publish([rows.last]);
        await t.pumpAndSettle();
        tap();
        await t.pumpAndSettle();
        expect(visited, isEmpty);
        await t.tap(first);
        await t.pumpAndSettle();
        expect(visited.single, same(rows.last.item));
      },
    );
    testWidgets(
      'Queued pull cannot start an obsolete refresh behind a pushed page',
      (t) async {
        final fake = await open(t);
        final pull = t.widget<CatalogBody>(body).onRefresh!;
        final nav = await cover(t);
        unawaited(pull());
        await completeLast(t, fake);
        expect(fake.requests, hasLength(1));
        nav.pop();
        await t.pumpAndSettle();
        unawaited(t.widget<CatalogBody>(body).onRefresh!());
        await completeLast(t, fake);
        expect(fake.requests, hasLength(2));
      },
    );
    testWidgets(
      'A failed manual refresh does not interrupt the destination that now covers Recent',
      (t) async {
        final fake = await open(t);
        unawaited(t.widget<CatalogBody>(body).onRefresh!());
        await t.pump();
        expect(fake.requests, hasLength(2));
        final nav = await cover(t);
        await completeLast(t, fake, fail: true);
        expect(notices.errors, isEmpty);
        nav.pop();
        await t.pumpAndSettle();
        expect(find.byType(MultimediaCard), findsNWidgets(3));
      },
    );
    testWidgets(
      'A hidden empty-state Retry is inert and the current button still recovers',
      (t) async {
        final fake = await open(t, rows: [], settle: false);
        await completeLast(t, fake, fail: true);
        final button = find.widgetWithText(FilledButton, 'إعادة المحاولة');
        final press = t.widget<FilledButton>(button).onPressed!;
        active.value = false;
        await t.pumpAndSettle();
        press();
        await completeLast(t, fake);
        expect(fake.requests, hasLength(1));
        active.value = true;
        await t.pumpAndSettle();
        await t.tap(button);
        await completeLast(t, fake);
        expect(fake.requests, hasLength(2));
        expect(find.text(_emptyLabel), findsOneWidget);
      },
    );
    testWidgets(
      'A mixed-history manga row opens Manga rather than the anime page',
      (t) async {
        final row = HistoryItem.fromMap({
          'title': 'كتاب قديم',
          'type': 'manga',
          'url': 'https://fixture.test/manga/1',
          'timestamp': 900,
        });
        expect(row.item.contentType, MultimediaContentType.manga);
        await open(t, rows: [row, ..._rows(2)]);
        await t.tap(first);
        await t.pumpAndSettle();
        expect(find.text('مانجا: كتاب قديم'), findsOneWidget);
        expect(visited, isEmpty);
      },
    );
    testWidgets(
      'A single tap sequence still cannot stack two normal anime destination pages',
      (t) async {
        await open(t);
        final tap = t.widget<MultimediaCard>(first).onTap;
        tap();
        tap();
        await t.pumpAndSettle();
        expect(visited.single.title, 'حكاية 1');
        await t.tap(find.text('عودة من حكاية 1'));
        await t.pumpAndSettle();
        expect(body, findsOneWidget);
      },
    );
    testWidgets(
      'A light sync-failure icon is visible against the actual page background',
      (t) async {
        final fake = await open(t, rows: [], light: true, settle: false);
        await completeLast(t, fake, fail: true);
        await captureArabicSurface(t, _screenshot, 'recent-light-error');
        final glyph = find.byIcon(Icons.sync_problem_rounded);
        final bg = Theme.of(t.element(glyph)).scaffoldBackgroundColor;
        final fg = t.widget<Icon>(glyph).color!;
        final ink = Color.alphaBlend(fg, bg).computeLuminance();
        expect(
          (bg.computeLuminance() + .05) / (ink + .05),
          greaterThanOrEqualTo(3),
        );
      },
    );
    testWidgets(
      'An empty successful retry replaces the error announcement with a live empty state',
      (t) async {
        final fake = await open(t, rows: [], settle: false);
        await completeLast(t, fake, fail: true);
        await t.tap(find.widgetWithText(FilledButton, 'إعادة المحاولة'));
        await completeLast(t, fake);
        expect(
          t.getSemantics(find.text(_emptyLabel)).flagsCollection.isLiveRegion,
          isTrue,
        );
        expect(find.text('تعذّر تحميل آخر المشاهدات'), findsNothing);
      },
    );
  });
}
