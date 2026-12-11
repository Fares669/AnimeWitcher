import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/features/more/presentation/broadcast_schedule_screen.dart';
import 'package:animewitcher/features/more/presentation/coming_soon_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dio/dio.dart';

import '../../../support/memory_storage_service.dart';

typedef _Call = ({String? day, int offset, bool refresh});

final class _Catalogue extends AnimeWitcherNativeProvider {
  _Catalogue(this.answer)
    : super(Dio(), SettingsRepository(MemoryStorageService()));
  final FutureOr<ProviderMediaPage> Function(_Call) answer;
  final calls = <_Call>[];

  @override
  Future<ProviderMediaPage> getUpcomingPage({
    int offset = 0,
    CancelToken? cancelToken,
  }) async {
    return _submit((day: null, offset: offset, refresh: offset == 0));
  }

  @override
  Future<ProviderMediaPage> getBroadcastSchedulePage(
    String day, {
    int offset = 0,
    int limit = 30,
    bool refresh = false,
    CancelToken? cancelToken,
  }) async {
    return _submit((day: day, offset: offset, refresh: refresh));
  }

  FutureOr<ProviderMediaPage> _submit(_Call call) {
    calls.add(call);
    return answer(call);
  }

  List<int> get offsets => calls.map((call) => call.offset).toList();
}

MultimediaItem _item(String title, {String? url}) => MultimediaItem(
  title: title,
  url: url ?? 'https://fixture.invalid/$title',
  posterUrl: '',
);

ProviderMediaPage _page({
  List<MultimediaItem> items = const [],
  int next = 0,
  bool more = false,
}) => ProviderMediaPage(items: items, nextOffset: next, hasMore: more);

List<MultimediaItem> get _rows => [
  for (int i = 0; i < 30; i++) _item('Scheduled $i'),
];

Finder get _retry => find
    .byWidgetPredicate(
      (widget) =>
          widget is IconButton && widget.tooltip == 'إعادة المحاولة' ||
          widget is Text && widget.data == 'إعادة المحاولة',
    )
    .hitTestable();
Finder get _next => find.byTooltip('تحميل المزيد').hitTestable();

Future<void> _open(
  WidgetTester tester,
  _Catalogue catalogue, {
  bool broadcast = false,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [activeProviderProvider.overrideWithValue(catalogue)],
      child: MaterialApp(
        home: broadcast
            ? const BroadcastScheduleScreen()
            : const ComingSoonScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _atBottom(WidgetTester tester, {double move = 1}) async {
  final scroll = tester
      .state<ScrollableState>(
        find
            .descendant(
              of: find.byType(GridView).hitTestable().first,
              matching: find.byType(Scrollable),
            )
            .first,
      )
      .position;
  scroll.jumpTo(scroll.maxScrollExtent - move);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    '[310] Upcoming empty advance can be requested without pulling from page zero',
    (tester) async {
      final catalogue = _Catalogue(
        (call) => call.offset == 0
            ? _page(next: 12, more: true)
            : _page(items: [_item('Later upcoming')], next: 16),
      );
      await _open(tester, catalogue);
      expect(catalogue.offsets, [0]);
      final load = find.text('تحميل المزيد').hitTestable();
      expect(load, findsOneWidget);
      expect(find.text('لا توجد أعمال قادمة حاليًا'), findsNothing);
      await tester.tap(load);
      await tester.pumpAndSettle();
      expect(catalogue.offsets, [0, 12]);
      expect(find.text('Later upcoming').hitTestable(), findsWidgets);
    },
  );

  testWidgets(
    '[311] Upcoming stuck cursor gives a first-page retry instead of a terminal empty claim',
    (tester) async {
      late _Catalogue catalogue;
      catalogue = _Catalogue(
        (_) => catalogue.calls.length == 1
            ? _page(more: true)
            : _page(items: [_item('Upcoming recovered')], next: 1),
      );
      await _open(tester, catalogue);
      expect(_retry, findsOneWidget);
      await tester.tap(_retry);
      await tester.pumpAndSettle();
      expect(catalogue.offsets, [0, 0]);
      expect(find.text('Upcoming recovered').hitTestable(), findsWidgets);
    },
  );

  testWidgets(
    '[312] Confirmed final empty Upcoming stays empty without new paging requests',
    (tester) async {
      final catalogue = _Catalogue((_) => _page());
      await _open(tester, catalogue);
      expect(find.text('لا توجد أعمال قادمة حاليًا'), findsWidgets);
      expect(_retry, findsNothing);
      expect(_next, findsNothing);
      expect(catalogue.offsets, [0]);
    },
  );

  testWidgets(
    '[313] Broadcast append failure visibly retries the same day and cursor',
    (tester) async {
      late _Catalogue catalogue;
      catalogue = _Catalogue((call) {
        if (call.offset == 0) return _page(items: _rows, next: 30, more: true);
        if (catalogue.calls.length == 2) throw StateError('offline');
        return _page(items: [_item('Appended broadcast')], next: 31);
      });
      await _open(tester, catalogue, broadcast: true);
      await _atBottom(tester);
      expect(catalogue.offsets, [0, 30]);
      expect(_retry, findsOneWidget);
      await tester.tap(_retry);
      await tester.pumpAndSettle();
      await _atBottom(tester);
      expect(catalogue.offsets, [0, 30, 30]);
      expect(catalogue.calls.map((call) => call.day).toSet().length, 1);
      expect(find.text('Appended broadcast').hitTestable(), findsWidgets);
    },
  );

  testWidgets(
    '[314] Another scroll after a failed broadcast page is not an implicit retry',
    (tester) async {
      final catalogue = _Catalogue((call) {
        if (call.offset == 0) return _page(items: _rows, next: 30, more: true);
        throw StateError('offline');
      });
      await _open(tester, catalogue, broadcast: true);
      await _atBottom(tester, move: 20);
      expect(catalogue.offsets, [0, 30]);
      await _atBottom(tester, move: 5);
      expect(catalogue.offsets, [0, 30]);
    },
  );

  testWidgets(
    '[315] A failed refresh for an already shown broadcast day retains cards and reports a stale view',
    (tester) async {
      late _Catalogue catalogue;
      catalogue = _Catalogue((call) {
        if (catalogue.calls.length == 1) {
          return _page(items: [_item('Before broadcast refresh')], next: 1);
        }
        if (catalogue.calls.length == 2) throw StateError('offline');
        return _page(items: [_item('After broadcast refresh')], next: 1);
      });
      await _open(tester, catalogue, broadcast: true);
      final refresh = tester.state<RefreshIndicatorState>(
        find.byType(RefreshIndicator).first,
      );
      unawaited(refresh.show());
      await tester.pumpAndSettle();
      expect(find.text('Before broadcast refresh').hitTestable(), findsWidgets);
      expect(_retry, findsOneWidget);
      await tester.tap(_retry);
      await tester.pumpAndSettle();
      expect(catalogue.offsets, [0, 0, 0]);
      expect(catalogue.calls.every((call) => call.refresh), isTrue);
      expect(find.text('After broadcast refresh').hitTestable(), findsWidgets);
    },
  );

  testWidgets(
    '[316] Broadcast no matches yet can continue its advancing cursor',
    (tester) async {
      final catalogue = _Catalogue(
        (call) => call.offset == 0
            ? _page(next: 12, more: true)
            : _page(items: [_item('Later broadcast')], next: 15),
      );
      await _open(tester, catalogue, broadcast: true);
      expect(catalogue.offsets, [0]);
      final load = find.text('تحميل المزيد').hitTestable();
      expect(load, findsOneWidget);
      expect(find.text('لا يوجد بث مجدول لهذا اليوم'), findsNothing);
      await tester.tap(load);
      await tester.pumpAndSettle();
      expect(catalogue.offsets, [0, 12]);
      expect(find.text('Later broadcast').hitTestable(), findsWidgets);
    },
  );

  testWidgets(
    '[317] Broadcast duplicate or stuck continuation is detected without silently re-requesting',
    (tester) async {
      final catalogue = _Catalogue((call) {
        if (call.offset == 0) return _page(items: _rows, next: 30, more: true);
        return _page(items: [_item('Scheduled 28')], next: 30, more: true);
      });
      await _open(tester, catalogue, broadcast: true);
      await _atBottom(tester, move: 20);
      await _atBottom(tester, move: 5);
      expect(catalogue.offsets, [0, 30]);
      expect(_retry, findsOneWidget);
    },
  );

  testWidgets(
    '[318] Tapping another broadcast day asks only for it and preserves the previous day on return',
    (tester) async {
      final catalogue = _Catalogue(
        (call) => _page(items: [_item('Broadcast ${call.day}')], next: 1),
      );
      await _open(tester, catalogue, broadcast: true);
      final initial = catalogue.calls.single.day!;
      final index = animeWitcherBroadcastDays.indexOf(initial);
      final alternative = animeWitcherBroadcastDays[index == 0 ? 1 : index - 1];
      Future<void> tapDay(String day) async {
        final tab = find.text(day);
        await tester.ensureVisible(tab);
        await tester.pumpAndSettle();
        await tester.tap(tab.hitTestable());
      }

      await tapDay(alternative);
      await tester.pumpAndSettle();
      expect(catalogue.calls.map((call) => call.day), [initial, alternative]);
      expect(find.text('Broadcast $alternative').hitTestable(), findsWidgets);
      await tapDay(initial);
      await tester.pumpAndSettle();
      expect(catalogue.calls.map((call) => call.day), [initial, alternative]);
      expect(find.text('Broadcast $initial').hitTestable(), findsWidgets);
    },
  );
  testWidgets(
    '[319] Empty advancing Upcoming retry resumes failed positive offset instead of resetting',
    (tester) async {
      late _Catalogue catalogue;
      catalogue = _Catalogue((call) {
        if (call.offset == 0) return _page(next: 12, more: true);
        if (catalogue.calls.length == 2) throw StateError('offline');
        return _page(items: [_item('Recovered sparse upcoming')], next: 15);
      });
      await _open(tester, catalogue);
      await tester.tap(find.text('تحميل المزيد').hitTestable());
      await tester.pumpAndSettle();
      expect(_retry, findsOneWidget);
      await tester.tap(_retry);
      await tester.pumpAndSettle();
      expect(catalogue.offsets, [0, 12, 12]);
      expect(
        find.text('Recovered sparse upcoming').hitTestable(),
        findsWidgets,
      );
    },
  );

  testWidgets(
    '[320] Empty advancing Broadcast retry uses the failed positive offset and selected day',
    (tester) async {
      late _Catalogue catalogue;
      catalogue = _Catalogue((call) {
        if (call.offset == 0) return _page(next: 12, more: true);
        if (catalogue.calls.length == 2) throw StateError('offline');
        return _page(items: [_item('Recovered sparse broadcast')], next: 15);
      });
      await _open(tester, catalogue, broadcast: true);
      await tester.tap(find.text('تحميل المزيد').hitTestable());
      await tester.pumpAndSettle();
      expect(_retry, findsOneWidget);
      await tester.tap(_retry);
      await tester.pumpAndSettle();
      expect(catalogue.offsets, [0, 12, 12]);
      expect(catalogue.calls.map((call) => call.day).toSet().length, 1);
      expect(
        find.text('Recovered sparse broadcast').hitTestable(),
        findsWidgets,
      );
    },
  );

  testWidgets(
    '[321] Broadcast listing keeps distinct cards if the provider omits URLs',
    (tester) async {
      final catalogue = _Catalogue(
        (_) => _page(
          items: [
            _item('First missing link', url: ''),
            _item('Second missing link', url: ''),
          ],
          next: 2,
        ),
      );
      await _open(tester, catalogue, broadcast: true);
      expect(find.text('First missing link').hitTestable(), findsWidgets);
      expect(find.text('Second missing link').hitTestable(), findsWidgets);
      expect(catalogue.offsets, [0]);
    },
  );
  testWidgets(
    '[343] A short Upcoming grid offers continuation even when it cannot scroll',
    (tester) async {
      final catalogue = _Catalogue(
        (call) => call.offset == 0
            ? _page(items: [_item('Existing upcoming')], next: 12, more: true)
            : _page(items: [_item('Next upcoming')], next: 15),
      );
      await _open(tester, catalogue);
      expect(catalogue.offsets, [0]);
      final grid = find.byType(GridView).hitTestable().first;
      final scroll = tester
          .state<ScrollableState>(
            find.descendant(of: grid, matching: find.byType(Scrollable)).first,
          )
          .position;
      expect(scroll.maxScrollExtent, 0);
      expect(_next, findsOneWidget);
      await tester.tap(_next);
      await tester.pumpAndSettle();
      expect(catalogue.offsets, [0, 12]);
      expect(find.text('Existing upcoming').hitTestable(), findsWidgets);
      expect(find.text('Next upcoming').hitTestable(), findsWidgets);
    },
  );

  testWidgets(
    '[344] A short Broadcast grid can request its own day’s continuation without a drag',
    (tester) async {
      final catalogue = _Catalogue(
        (call) => call.offset == 0
            ? _page(items: [_item('Existing broadcast')], next: 12, more: true)
            : _page(items: [_item('Next broadcast')], next: 15),
      );
      await _open(tester, catalogue, broadcast: true);
      expect(catalogue.offsets, [0]);
      expect(_next, findsOneWidget);
      await tester.tap(_next);
      await tester.pumpAndSettle();
      expect(catalogue.offsets, [0, 12]);
      expect(catalogue.calls.map((call) => call.day).toSet().length, 1);
      expect(find.text('Existing broadcast').hitTestable(), findsWidgets);
      expect(find.text('Next broadcast').hitTestable(), findsWidgets);
    },
  );
}
