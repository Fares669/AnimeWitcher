import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/features/more/presentation/broadcast_schedule_screen.dart';
import 'package:animewitcher/features/more/presentation/coming_soon_screen.dart';
import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart' show CupertinoScrollBehavior;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dio/dio.dart';

import '../../../support/memory_storage_service.dart';

typedef _Call = ({String? day, int offset, bool refresh});

final class _Catalogue extends AnimeWitcherNativeProvider {
  _Catalogue(this.answer, {this.packageName = 'fixture.local'})
    : super(Dio(), SettingsRepository(MemoryStorageService()));
  final FutureOr<ProviderMediaPage> Function(_Call) answer;
  @override
  final String packageName;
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
  bool ios = false,
  bool settle = true,
  Size size = const Size(390, 844),
  double scale = 1,
  double bottom = 0,
  _Selection? selection,
}) async {
  tester.view.physicalSize = size;
  tester.view.padding = FakeViewPadding(bottom: bottom);
  tester.view.viewPadding = FakeViewPadding(bottom: bottom);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        if (selection == null)
          activeProviderProvider.overrideWithValue(catalogue)
        else
          activeProviderProvider.overrideWith(() => selection),
      ],
      child: MaterialApp(
        theme: ios ? ThemeData(platform: TargetPlatform.iOS) : null,
        scrollBehavior: ios ? const CupertinoScrollBehavior() : null,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: broadcast
            ? const BroadcastScheduleScreen()
            : const ComingSoonScreen(),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await _bounded(tester);
  }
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

class _Selection extends ActiveProvider {
  _Selection(this.initial);
  final _Catalogue initial;
  @override
  AnimeWitcherProvider? build() => initial;
  void choose(_Catalogue catalogue) => state = catalogue;
}

DioException _cancelled() => DioException(
  requestOptions: RequestOptions(path: '/fixture'),
  type: DioExceptionType.cancel,
);

Future<void> _pull(WidgetTester t, {bool settle = true}) async {
  final refresh = t.state<RefreshIndicatorState>(
    find.byType(RefreshIndicator).first,
  );
  unawaited(refresh.show());
  await t.pump();
  await t.pump(const Duration(milliseconds: 350));
  await t.pump();
  if (settle) await t.pumpAndSettle();
}

Future<void> _bounded(WidgetTester tester) async {
  for (int i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _doubleRetry(WidgetTester t, {required bool broadcast}) async {
  final hold = Completer<ProviderMediaPage>();
  late _Catalogue catalogue;
  catalogue = _Catalogue((call) {
    if (catalogue.calls.length == 1) throw StateError('offline');
    return hold.future;
  });
  await _open(t, catalogue, broadcast: broadcast);
  await t.tap(_retry);
  await t.tap(_retry);
  hold.complete(_page(items: [_item('Recovered')]));
  await t.pumpAndSettle();
  expect(catalogue.offsets, [0, 0]);
  expect(find.text('Recovered').hitTestable(), findsWidgets);
}

Future<void> _pullWithoutPaging(
  WidgetTester t, {
  required bool broadcast,
}) async {
  final catalogue = _Catalogue(
    (call) => call.offset == 0
        ? _page(items: [_item('Page 1')], next: 12, more: true)
        : _page(items: [_item('Page 2')]),
  );
  await _open(t, catalogue, broadcast: broadcast, ios: !broadcast);
  await t.drag(find.byType(GridView).hitTestable().first, const Offset(0, 395));
  await t.pumpAndSettle();
  expect(catalogue.offsets, [0, 0]);
}

void main() {
  testWidgets(
    'Calendar fix: Upcoming keeps visible posters while manual refresh is pending',
    (t) async {
      final hold = Completer<ProviderMediaPage>();
      late _Catalogue catalogue;
      catalogue = _Catalogue(
        (_) => catalogue.calls.length == 1
            ? _page(items: [_item('Before')], next: 12, more: true)
            : hold.future,
      );
      await _open(t, catalogue);
      await _pull(t, settle: false);
      expect(catalogue.offsets, [0, 0]);
      expect(find.text('Before').hitTestable(), findsWidgets);
      expect(_next, findsNothing);
      expect(find.byType(AnimeCatalogShimmer), findsNothing);
      hold.complete(_page(items: [_item('New')]));
      await t.pumpAndSettle();
      expect(find.text('New'), findsWidgets);
      expect(find.text('Before'), findsNothing);
    },
  );
  testWidgets(
    'Calendar fix: Offline Upcoming refresh keeps the last page and retries from zero',
    (t) async {
      late _Catalogue catalogue;
      catalogue = _Catalogue((_) {
        if (catalogue.calls.length == 1) {
          return _page(items: [_item('Known')], next: 10, more: true);
        }
        if (catalogue.calls.length == 2) throw StateError('offline');
        return _page(items: [_item('Updated')]);
      });
      await _open(t, catalogue);
      await _pull(t);
      expect(find.text('Known').hitTestable(), findsWidgets);
      expect(find.textContaining('النتائج السابقة'), findsOneWidget);
      expect(_next, findsNothing);
      await t.tap(_retry);
      await t.pumpAndSettle();
      expect(catalogue.offsets, [0, 0, 0]);
      expect(find.text('Known'), findsNothing);
      expect(find.text('Updated').hitTestable(), findsWidgets);
      expect(find.textContaining('النتائج السابقة'), findsNothing);
    },
  );
  testWidgets(
    'Calendar fix: A successful empty Upcoming refresh clears the last result',
    (t) async {
      late _Catalogue catalogue;
      catalogue = _Catalogue(
        (_) => catalogue.calls.length == 1
            ? _page(items: [_item('Old')])
            : _page(),
      );
      await _open(t, catalogue);
      await _pull(t);
      expect(catalogue.offsets, [0, 0]);
      expect(find.text('Old'), findsNothing);
      expect(find.text('لا توجد أعمال قادمة حاليًا'), findsOneWidget);
    },
  );
  testWidgets('Calendar fix: Two Upcoming retry taps share a pending page', (
    t,
  ) async {
    await _doubleRetry(t, broadcast: false);
  });
  testWidgets(
    'Calendar fix: Upcoming retry scrolls into reach in short landscape with large type',
    (t) async {
      late _Catalogue catalogue;
      catalogue = _Catalogue((call) {
        if (catalogue.calls.length == 1) throw StateError('offline');
        return _page();
      });
      await _open(t, catalogue, size: const Size(640, 245), scale: 2);
      expect(t.takeException(), isNull);
      final retry = find.text('إعادة المحاولة');
      await t.ensureVisible(retry);
      await t.pumpAndSettle();
      await t.tap(retry.hitTestable());
      await t.pumpAndSettle();
      expect(catalogue.offsets, [0, 0]);
    },
  );
  testWidgets(
    'Calendar fix: Pulling down a short Upcoming list does not request continuation',
    (t) async {
      await _pullWithoutPaging(t, broadcast: false);
    },
  );
  testWidgets(
    'Calendar fix: Upcoming accepts a replacement source object even with the same package',
    (t) async {
      final original = _Catalogue((_) => _page(items: [_item('Original')]));
      final next = _Catalogue((_) => _page(items: [_item('Current')]));
      final pick = _Selection(original);
      await _open(t, original, selection: pick);
      pick.choose(next);
      await t.pumpAndSettle();
      expect(next.offsets, [0]);
      expect(find.text('Original'), findsNothing);
      expect(find.text('Current').hitTestable(), findsWidgets);
    },
  );
  testWidgets(
    'Calendar fix: Replaced Upcoming source clears even stale cards while the new one waits',
    (t) async {
      final hold = Completer<ProviderMediaPage>();
      late _Catalogue old;
      old = _Catalogue((_) {
        if (old.calls.length == 1) return _page(items: [_item('Old')]);
        throw StateError('offline');
      }, packageName: 'fixture.old');
      final next = _Catalogue((_) => hold.future, packageName: 'fixture.next');
      final pick = _Selection(old);
      await _open(t, old, selection: pick);
      await _pull(t);
      pick.choose(next);
      await _bounded(t);
      expect(next.offsets, [0]);
      expect(find.text('Old'), findsNothing);
      expect(find.textContaining('النتائج السابقة'), findsNothing);
      hold.complete(_page(items: [_item('Replacement')]));
      await t.pumpAndSettle();
      expect(find.text('Replacement').hitTestable(), findsWidgets);
    },
  );
  testWidgets(
    'Calendar fix: A held Upcoming first page announces what is loading',
    (t) async {
      final hold = Completer<ProviderMediaPage>();
      final catalogue = _Catalogue((_) => hold.future);
      await _open(t, catalogue, settle: false);
      expect(
        find.bySemanticsLabel('جارٍ تحميل الأعمال القادمة'),
        findsOneWidget,
      );
      hold.complete(_page());
      await t.pumpAndSettle();
      expect(find.bySemanticsLabel('جارٍ تحميل الأعمال القادمة'), findsNothing);
    },
  );
  testWidgets('Calendar fix: Two Schedule retry taps share a pending day', (
    t,
  ) async {
    await _doubleRetry(t, broadcast: true);
  });
  testWidgets(
    'Calendar fix: Current day cancellation exposes Retry instead of perpetual shimmer',
    (t) async {
      late _Catalogue catalogue;
      catalogue = _Catalogue((call) {
        if (catalogue.calls.length == 1) throw _cancelled();
        return _page(items: [_item('Recovered day')]);
      });
      await _open(t, catalogue, broadcast: true, settle: false);
      expect(_retry, findsOneWidget);
      await t.tap(_retry);
      await t.pumpAndSettle();
      expect(catalogue.offsets, [0, 0]);
      expect(catalogue.calls.map((c) => c.day).toSet(), hasLength(1));
      expect(find.text('Recovered day').hitTestable(), findsWidgets);
    },
  );
  testWidgets(
    'Calendar fix: Cancelled append preserves rows and retries the same cursor',
    (t) async {
      late _Catalogue catalogue;
      catalogue = _Catalogue((call) {
        if (call.offset == 0) {
          return _page(items: [_item('First')], next: 14, more: true);
        }
        if (catalogue.calls.length == 2) throw _cancelled();
        return _page(items: [_item('Second')]);
      });
      await _open(t, catalogue, broadcast: true);
      await t.tap(_next);
      await _bounded(t);
      expect(find.text('First').hitTestable(), findsWidgets);
      expect(_retry, findsOneWidget);
      await t.tap(_retry);
      await t.pumpAndSettle();
      expect(catalogue.offsets, [0, 14, 14]);
      expect(find.text('Second').hitTestable(), findsWidgets);
    },
  );
  testWidgets(
    'Calendar fix: Cancelled day refresh marks stale cards instead of pretending to append',
    (t) async {
      late _Catalogue catalogue;
      catalogue = _Catalogue((call) {
        if (catalogue.calls.length == 1) {
          return _page(items: [_item('Cached')], next: 12, more: true);
        }
        if (catalogue.calls.length == 2) throw _cancelled();
        return _page();
      });
      await _open(t, catalogue, broadcast: true);
      await _pull(t, settle: false);
      await _bounded(t);
      expect(find.text('Cached').hitTestable(), findsWidgets);
      expect(find.textContaining('النتائج السابقة'), findsOneWidget);
      await t.tap(_retry);
      await t.pumpAndSettle();
      expect(catalogue.offsets, [0, 0, 0]);
      expect(find.text('Cached'), findsNothing);
    },
  );
  testWidgets(
    'Calendar fix: Pulling a short broadcast grid requests only a fresh page',
    (t) async {
      await _pullWithoutPaging(t, broadcast: true);
    },
  );
  testWidgets(
    'Calendar fix: A sparse day continuation fits above the fold in landscape',
    (t) async {
      final catalogue = _Catalogue(
        (call) => call.offset == 0 ? _page(next: 23, more: true) : _page(),
      );
      await _open(t, catalogue, broadcast: true, size: const Size(640, 225));
      final more = find.text('تحميل المزيد').hitTestable();
      expect(more, findsOneWidget);
      await t.tap(more);
      await t.pumpAndSettle();
      expect(catalogue.offsets, [0, 23]);
      expect(
        find.text('لا يوجد بث مجدول لهذا اليوم').hitTestable(),
        findsOneWidget,
      );
    },
  );
  testWidgets(
    'Calendar fix: Schedule recovery stays above the bottom system gesture region',
    (t) async {
      late _Catalogue catalogue;
      catalogue = _Catalogue((_) {
        if (catalogue.calls.length == 1) return _page(items: [_item('Known')]);
        throw StateError('offline');
      });
      await _open(t, catalogue, broadcast: true, bottom: 34);
      await _pull(t);
      expect(t.getBottomRight(_retry).dy, lessThanOrEqualTo(844 - 34));
    },
  );
  testWidgets(
    'Calendar fix: A Schedule first page announces the requested day',
    (t) async {
      final hold = Completer<ProviderMediaPage>();
      final catalogue = _Catalogue((_) => hold.future);
      await _open(t, catalogue, broadcast: true, settle: false);
      final label = 'جارٍ تحميل جدول البث ليوم ${catalogue.calls.single.day}';
      expect(find.bySemanticsLabel(label), findsOneWidget);
      hold.complete(_page());
      await t.pumpAndSettle();
      expect(find.bySemanticsLabel(label), findsNothing);
    },
  );
  testWidgets(
    'Calendar fix: A same-package schedule source cannot populate a retired day',
    (t) async {
      final hold = Completer<ProviderMediaPage>();
      final original = _Catalogue((_) => hold.future);
      final next = _Catalogue((_) => _page(items: [_item('Current')]));
      final pick = _Selection(original);
      await _open(t, original, broadcast: true, selection: pick, settle: false);
      pick.choose(next);
      await t.pump();
      hold.complete(_page(items: [_item('Retired')]));
      await t.pumpAndSettle();
      expect(next.offsets, [0]);
      expect(next.calls.single.day, original.calls.single.day);
      expect(find.text('Retired'), findsNothing);
      expect(find.text('Current').hitTestable(), findsWidgets);
    },
  );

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
