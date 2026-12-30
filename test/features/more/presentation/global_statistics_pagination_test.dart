import 'dart:async';
import 'dart:collection';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/features/more/presentation/global_statistics_screen.dart';
import 'package:animewitcher/features/more/presentation/more_catalog_card.dart';
import 'package:animewitcher/features/more/presentation/more_sidebar_shell.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

typedef _Request = ({
  AnimeWitcherGlobalRanking ranking,
  int offset,
  int limit,
  Completer<ProviderMediaPage> response,
});

final class _RankingProvider extends AnimeWitcherNativeProvider {
  _RankingProvider()
    : super(
        Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (request, handler) =>
                  handler.reject(DioException(requestOptions: request)),
            ),
          ),
        SettingsRepository(MemoryStorageService()),
      );

  final requests = <_Request>[];

  @override
  Future<ProviderMediaPage> getGlobalRankingPage(
    AnimeWitcherGlobalRanking ranking, {
    int offset = 0,
    int limit = animeWitcherRankingPageSize,
  }) {
    final response = Completer<ProviderMediaPage>();
    requests.add((
      ranking: ranking,
      offset: offset,
      limit: limit,
      response: response,
    ));
    return response.future;
  }
}

final class _MutableUrl extends MultimediaItem {
  _MutableUrl(this.current)
    : super(title: 'dynamic row', url: current, posterUrl: '');

  String current;

  @override
  String get url => current;
}

MultimediaItem _row(String title, {String? url, int? id}) => MultimediaItem(
  title: title,
  url: url ?? 'fixture-$title',
  posterUrl: '',
  tmdbId: id,
);

void _finish(
  _Request request,
  List<MultimediaItem> rows, {
  required bool more,
  int? nextOffset,
}) {
  request.response.complete(
    ProviderMediaPage(
      items: rows,
      nextOffset: nextOffset ?? request.offset + request.limit,
      hasMore: more,
    ),
  );
}

Future<void> _frames(WidgetTester tester, [int n = 5]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Finder _grid([
  AnimeWitcherGlobalRanking ranking = AnimeWitcherGlobalRanking.all,
]) => find.byKey(PageStorageKey<String>('global-ranking-${ranking.queryType}'));

ScrollPosition _position(
  WidgetTester tester, [
  AnimeWitcherGlobalRanking ranking = AnimeWitcherGlobalRanking.all,
]) => tester.widget<GridView>(_grid(ranking)).controller!.position;

SliverChildBuilderDelegate _delegate(
  WidgetTester tester, [
  AnimeWitcherGlobalRanking ranking = AnimeWitcherGlobalRanking.all,
]) =>
    tester.widget<GridView>(_grid(ranking)).childrenDelegate
        as SliverChildBuilderDelegate;

String _title(
  WidgetTester tester,
  int index, [
  AnimeWitcherGlobalRanking ranking = AnimeWitcherGlobalRanking.all,
]) {
  final child = _delegate(tester, ranking).builder(tester.element(_grid(ranking)), index);
  return switch (child) {
    MultimediaCard card => card.title,
    MoreCatalogCard slot => slot.item.title,
    _ => throw StateError('Expected a ranking card at index $index'),
  };
}

Finder _visibleCard(String title) => find
    .byWidgetPredicate(
      (widget) => widget is MultimediaCard && widget.title == title,
    )
    .hitTestable();

Future<void> _choose(
  WidgetTester tester,
  AnimeWitcherGlobalRanking ranking,
) async {
  final tab = find.text(ranking.arabicTitle);
  if (tab.hitTestable().evaluate().isEmpty) {
    await tester.ensureVisible(tab);
    await tester.pump();
  }
  await tester.tap(tab.hitTestable());
  await _frames(tester, 7);
}

Future<void> _mount(
  WidgetTester tester,
  Size size,
  _RankingProvider provider, {
  _RankSelection? selection,
  double scale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final screen = const GlobalStatisticsScreen();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        if (selection == null)
          activeProviderProvider.overrideWithValue(provider)
        else
          activeProviderProvider.overrideWith(() => selection),
      ],
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: size.width > 700 ? MorePaneScope(child: screen) : screen,
      ),
    ),
  );
  await _frames(tester);
  expect(
    Directionality.of(tester.element(find.byType(GlobalStatisticsScreen))),
    TextDirection.rtl,
  );
}

class _CountedRankingRows extends ListBase<MultimediaItem> {
  _CountedRankingRows(this.rows);
  final List<MultimediaItem> rows;
  int reads = 0;
  @override
  int get length => rows.length;
  @override
  set length(int value) => throw UnsupportedError('read-only provider rows');
  @override
  MultimediaItem operator [](int index) {
    reads++;
    return rows[index];
  }

  @override
  void operator []=(int index, MultimediaItem value) =>
      throw UnsupportedError('read-only provider rows');
}

final class _CountedRankingItem extends MultimediaItem {
  _CountedRankingItem(int index)
    : super(
        title: 'bounded ranking $index',
        url: 'bounded/$index',
        posterUrl: '',
      );

  int reads = 0;

  @override
  String get url {
    reads++;
    return super.url;
  }
}

const _phone = Size(390, 844);
const _other = AnimeWitcherGlobalRanking.continuing;
const _noResults = 'لا توجد نتائج في هذا التصنيف حاليًا';
final _rankLabel = AnimeWitcherGlobalRanking.all.arabicTitle;

Finder get _more => find
    .byWidgetPredicate(
      (widget) =>
          widget is IconButton && widget.tooltip == 'تحميل المزيد' ||
          widget is Text && widget.data == 'تحميل المزيد',
    )
    .hitTestable();
Finder get _again => find
    .byWidgetPredicate(
      (widget) =>
          widget is IconButton && widget.tooltip == 'إعادة المحاولة' ||
          widget is Text && widget.data == 'إعادة المحاولة',
    )
    .hitTestable();

List<MultimediaItem> _many([int n = 24]) => [
  for (int i = 0; i < n; i++) _row('Work $i'),
];
Iterable<int> _offsets(_RankingProvider api) =>
    api.requests.map((r) => r.offset);

class _RankSelection extends ActiveProvider {
  _RankSelection(this.initial);
  final _RankingProvider initial;
  @override
  AnimeWitcherProvider? build() => initial;
  void choose(_RankingProvider source) => state = source;
}

Future<void> _pull(WidgetTester t) async {
  final indicator = find.byType(RefreshIndicator).hitTestable().first;
  unawaited(t.state<RefreshIndicatorState>(indicator).show());
  await _frames(t, 9);
}

Future<void> _bottom(WidgetTester t, {double before = 0}) async {
  final pos = _position(t);
  pos.jumpTo(pos.maxScrollExtent - before);
  await _frames(t, 3);
}

Future<void> _appendFailure(WidgetTester t, _RankingProvider api) async {
  await _mount(t, _phone, api);
  _finish(api.requests.single, _many(), more: true);
  await _frames(t);
  await _bottom(t);
  expect(_offsets(api), [0, 24]);
  api.requests.last.response.completeError(StateError('append failed'));
  await _frames(t);
}

void main() {
  testWidgets(
    'Ranking guard: A filtered first window can advance without pretending the list ended',
    (t) async {
      final api = _RankingProvider();
      await _mount(t, _phone, api);
      _finish(api.requests.single, [], more: true, nextOffset: 13);
      await _frames(t);
      expect(find.text(_noResults), findsNothing);
      expect(_more, findsOneWidget);
      await t.tap(_more);
      await _frames(t, 2);
      expect(_offsets(api), [0, 13]);
      _finish(api.requests.last, [_row('Recovered')], more: false);
      await _frames(t);
      expect(_visibleCard('Recovered'), findsOneWidget);
    },
  );
  testWidgets(
    'Ranking guard: A stalled page zero needs explicit retry not a fake end',
    (t) async {
      final api = _RankingProvider();
      await _mount(t, _phone, api);
      _finish(api.requests.single, [], more: true, nextOffset: 0);
      await _frames(t);
      expect(find.text(_noResults), findsNothing);
      await t.tap(_again);
      await _frames(t);
      expect(_offsets(api), [0, 0]);
      _finish(api.requests.last, [], more: false, nextOffset: 0);
      await _frames(t);
      expect(find.text(_noResults), findsOneWidget);
    },
  );
  testWidgets(
    'Ranking guard: A duplicate-only auto page pauses until the viewer asks to continue',
    (t) async {
      final api = _RankingProvider();
      await _mount(t, _phone, api);
      _finish(api.requests.single, [_row('Original', url: 'a')], more: true);
      await _frames(t);
      _finish(api.requests.last, [_row('Duplicate', url: ' a ')], more: true);
      await _frames(t, 8);
      expect(_offsets(api), [0, 24]);
      expect(_visibleCard('Original'), findsOneWidget);
      expect(find.text('Duplicate'), findsNothing);
      await t.tap(_more);
      await _frames(t);
      expect(_offsets(api), [0, 24, 48]);
      _finish(api.requests.last, [_row('Another')], more: false);
      await _frames(t);
      expect(_visibleCard('Another'), findsOneWidget);
    },
  );
  testWidgets(
    'Ranking guard: A sparse empty continuation cannot drive an automatic request loop',
    (t) async {
      final api = _RankingProvider();
      await _mount(t, _phone, api);
      _finish(api.requests.single, [_row('First')], more: true, nextOffset: 13);
      await _frames(t);
      _finish(api.requests.last, [], more: true, nextOffset: 42);
      await _frames(t, 12);
      expect(_offsets(api), [0, 13]);
      await t.tap(_more);
      await t.tap(_more);
      await _frames(t);
      expect(_offsets(api), [0, 13, 42]);
      _finish(api.requests.last, [], more: false);
      await _frames(t);
      expect(_more, findsNothing);
      expect(_visibleCard('First'), findsOneWidget);
    },
  );
  testWidgets(
    'Ranking guard: A backwards append cannot inject rows or retire the correct cursor',
    (t) async {
      final api = _RankingProvider();
      await _mount(t, _phone, api);
      _finish(api.requests.single, _many(22), more: true);
      await _frames(t);
      await _bottom(t);
      _finish(api.requests.last, [_row('Stale')], more: true, nextOffset: 6);
      await _frames(t);
      expect(_visibleCard('Stale'), findsNothing);
      expect(_again, findsOneWidget);
      await t.tap(_again);
      await _frames(t);
      expect(_offsets(api), [0, 24, 24]);
      _finish(api.requests.last, [_row('Added')], more: false);
      await _frames(t);
      expect(_title(t, 22), 'Added');
    },
  );
  testWidgets(
    'Ranking guard: Scrolling around a failed page cannot silently retry it',
    (t) async {
      final api = _RankingProvider();
      await _appendFailure(t, api);
      await _bottom(t, before: 12);
      await _bottom(t, before: 3);
      expect(_offsets(api), [0, 24]);
      await t.tap(_again);
      await _frames(t);
      expect(_offsets(api), [0, 24, 24]);
      _finish(api.requests.last, [], more: false);
      await _frames(t);
    },
  );
  testWidgets(
    'Ranking guard: A burst of first page retries makes only one recovery read',
    (t) async {
      final api = _RankingProvider();
      await _mount(t, _phone, api);
      api.requests.single.response.completeError(StateError('offline'));
      await _frames(t);
      await t.tap(_again);
      await t.tap(_again);
      await _frames(t);
      expect(_offsets(api), [0, 0]);
      _finish(api.requests.last, [_row('Recovered')], more: false);
      await _frames(t);
      expect(_visibleCard('Recovered'), findsOneWidget);
    },
  );
  testWidgets(
    'Ranking guard: The last ranking stays visible and labelled stale after a failed pull',
    (t) async {
      final api = _RankingProvider();
      await _mount(t, _phone, api);
      _finish(api.requests.single, [_row('Before')], more: false);
      await _frames(t);
      await _pull(t);
      api.requests.last.response.completeError(StateError('offline'));
      await _frames(t);
      expect(_visibleCard('Before'), findsOneWidget);
      expect(find.textContaining('النتائج السابقة'), findsOneWidget);
      await t.tap(_again);
      await _frames(t);
      expect(_offsets(api), [0, 0, 0]);
      _finish(api.requests.last, [_row('After')], more: false);
      await _frames(t);
      expect(_visibleCard('After'), findsOneWidget);
      expect(_visibleCard('Before'), findsNothing);
      expect(find.textContaining('النتائج السابقة'), findsNothing);
    },
  );
  testWidgets(
    'Ranking guard: A failed refresh cannot append from its retired ranking',
    (t) async {
      final api = _RankingProvider();
      await _mount(t, _phone, api);
      _finish(api.requests.single, _many(), more: true);
      await _frames(t);
      await _pull(t);
      api.requests.last.response.completeError(StateError('offline'));
      await _frames(t);
      await _bottom(t);
      expect(_offsets(api), [0, 0]);
      expect(_again, findsOneWidget);
    },
  );
  testWidgets(
    'Ranking guard: An offstage short page defers filling until its tab returns',
    (t) async {
      final api = _RankingProvider();
      await _mount(t, _phone, api);
      final first = api.requests.single;
      await _choose(t, _other);
      _finish(api.requests.last, [_row('Selected')], more: false);
      _finish(first, [_row('Hidden')], more: true);
      await _frames(t, 12);
      expect(_visibleCard('Selected'), findsOneWidget);
      expect(_offsets(api), [0, 0]);
      await _choose(t, AnimeWitcherGlobalRanking.all);
      await _frames(t);
      expect(_offsets(api), [0, 0, 24]);
      _finish(api.requests.last, [_row('Added')], more: false);
      await _frames(t);
      expect(_visibleCard('Added'), findsOneWidget);
    },
  );
  testWidgets(
    'Ranking guard: A retryable failure after an empty first page keeps the advanced offset',
    (t) async {
      final api = _RankingProvider();
      await _mount(t, _phone, api);
      _finish(api.requests.single, [], more: true, nextOffset: 15);
      await _frames(t);
      await t.tap(_more);
      await _frames(t);
      api.requests.last.response.completeError(
        StateError('failed sparse page'),
      );
      await _frames(t);
      expect(_again, findsOneWidget);
      await t.tap(_again);
      await _frames(t);
      expect(_offsets(api), [0, 15, 15]);
      _finish(api.requests.last, [_row('Visible')], more: false);
      await _frames(t);
      expect(_visibleCard('Visible'), findsOneWidget);
    },
  );
  testWidgets(
    'Ranking guard: Setup errors scroll into reach at 200 percent in a 240dp pane',
    (t) async {
      final api = _RankingProvider();
      await _mount(t, const Size(640, 240), api, scale: 2);
      api.requests.single.response.completeError(StateError('offline'));
      await _frames(t);
      expect(t.takeException(), isNull);
      await t.ensureVisible(find.text('إعادة المحاولة'));
      await _frames(t);
      await t.tap(_again);
      await _frames(t);
      expect(_offsets(api), [0, 0]);
      _finish(api.requests.last, [], more: false);
      await _frames(t);
    },
  );
  testWidgets(
    'Ranking guard: A public chart from an old native source does not survive replacement',
    (t) async {
      final old = _RankingProvider();
      final live = _RankingProvider();
      final selection = _RankSelection(old);
      await _mount(t, _phone, old, selection: selection);
      _finish(old.requests.single, [_row('Old')], more: false);
      await _frames(t);
      selection.choose(live);
      await _frames(t);
      expect(_visibleCard('Old'), findsNothing);
      expect(live.requests, hasLength(1));
      _finish(live.requests.single, [_row('Fresh')], more: false);
      await _frames(t);
      expect(_visibleCard('Fresh'), findsOneWidget);
    },
  );
  testWidgets(
    'Ranking guard: Unrelated source completion never reads response rows after replacement',
    (t) async {
      final old = _RankingProvider();
      final live = _RankingProvider();
      final selection = _RankSelection(old);
      await _mount(t, _phone, old, selection: selection);
      selection.choose(live);
      await _frames(t);
      final stale = _CountedRankingRows([_row('Superseded')]);
      _finish(old.requests.single, stale, more: false);
      await _frames(t);
      expect(stale.reads, 0);
      expect(live.requests, hasLength(1));
      _finish(live.requests.single, [], more: false);
      await _frames(t);
    },
  );
  testWidgets(
    'Ranking guard: The first page announces the selected Arabic ranking',
    (t) async {
      final api = _RankingProvider();
      await _mount(t, _phone, api);
      final loading = find.bySemanticsLabel('جارٍ تحميل $_rankLabel');
      expect(loading, findsOneWidget);
      _finish(api.requests.single, [_row('Ready')], more: false);
      await _frames(t);
      expect(loading, findsNothing);
    },
  );
  testWidgets(
    'Ranking guard: A pending append announces one progress update for its chart',
    (t) async {
      final api = _RankingProvider();
      await _mount(t, _phone, api);
      _finish(api.requests.single, [_row('First')], more: true);
      await _frames(t);
      final loading = find.bySemanticsLabel('جارٍ تحميل المزيد من $_rankLabel');
      expect(loading, findsOneWidget);
      _finish(api.requests.last, [], more: false);
      await _frames(t);
      expect(loading, findsNothing);
    },
  );
  testWidgets(
    'Ranking guard: Card paint isolation is not doubled by the grid',
    (t) async {
      final api = _RankingProvider();
      await _mount(t, _phone, api);
      _finish(api.requests.single, [_row('First')], more: false);
      await _frames(t);
      final card = _visibleCard('First');
      expect(
        find.descendant(of: card, matching: find.byType(RepaintBoundary)),
        findsWidgets,
      );
      expect(_delegate(t).addRepaintBoundaries, isFalse);
    },
  );
  testWidgets(
    'Ranking guard: A ranking revision starts at the top even after a deep scroll',
    (t) async {
      final api = _RankingProvider();
      await _mount(t, _phone, api);
      _finish(api.requests.single, _many(43), more: false);
      await _frames(t);
      await _bottom(t);
      expect(_position(t).pixels, greaterThan(100));
      final scope = ProviderScope.containerOf(
        t.element(find.byType(GlobalStatisticsScreen)),
        listen: false,
      );
      scope.read(accountDataRevisionProvider.notifier).bump();
      await _frames(t);
      expect(api.requests, hasLength(2));
      _finish(api.requests.last, [_row('Newest'), ..._many(43)], more: false);
      await _frames(t);
      expect(_position(t).pixels, 0);
      expect(_visibleCard('Newest'), findsOneWidget);
    },
  );
  testWidgets(
    'Ranking guard: Missing URLs use independent card identities without collapsing the order',
    (t) async {
      final api = _RankingProvider();
      await _mount(t, _phone, api);
      _finish(api.requests.single, [
        _row('One', url: '', id: 23),
        _row('Two', url: '', id: 17),
      ], more: false);
      await _frames(t);
      expect(_delegate(t).estimatedChildCount, 2);
      final card1 = t.widget<MultimediaCard>(_visibleCard('One'));
      final card2 = t.widget<MultimediaCard>(_visibleCard('Two'));
      expect(card1.heroTag, isNot(card2.heroTag));
      expect(card1.key, isNot(card2.key));
    },
  );
  testWidgets(
    'Ranking guard: An exact duplicate link in the provider order has independent row identity',
    (t) async {
      final api = _RankingProvider();
      await _mount(t, _phone, api);
      _finish(api.requests.single, [
        _row('One', url: 'same'),
        _row('Two', url: 'same'),
      ], more: false);
      await _frames(t);
      expect(_title(t, 0), 'One');
      expect(_title(t, 1), 'Two');
      final card1 = t.widget<MultimediaCard>(_visibleCard('One'));
      final card2 = t.widget<MultimediaCard>(_visibleCard('Two'));
      expect(card1.heroTag, isNot(card2.heroTag));
      expect(card1.key, isNot(card2.key));
    },
  );
  testWidgets(
    'Ranking guard: An explicit final empty result has neither retry nor continuation',
    (t) async {
      final api = _RankingProvider();
      await _mount(t, _phone, api);
      _finish(api.requests.single, [], more: false, nextOffset: 0);
      await _frames(t);
      expect(find.text(_noResults).hitTestable(), findsOneWidget);
      expect(_again, findsNothing);
      expect(_more, findsNothing);
      expect(_offsets(api), [0]);
    },
  );

  testWidgets('an empty final ranking page does not rescan visible identities', (
    tester,
  ) async {
    final provider = _RankingProvider();
    await _mount(tester, const Size(390, 844), provider);
    final rows = [
      for (var index = 0; index < 24; index++) _CountedRankingItem(index),
    ];
    _finish(provider.requests.single, rows, more: true);
    await _frames(tester);
    final scroll = _position(tester);
    scroll.jumpTo(scroll.maxScrollExtent);
    await _frames(tester, 2);
    expect(provider.requests.map((request) => request.offset), [0, 24]);
    for (final row in rows) {
      row.reads = 0;
    }
    _finish(provider.requests.last, const [], more: false);
    await tester.idle();
    final reads = rows.fold<int>(0, (total, row) => total + row.reads);
    await _frames(tester);
    expect(_delegate(tester).estimatedChildCount, rows.length);
    expect(_title(tester, 0), rows.first.title);
    expect(_title(tester, 23), rows.last.title);
    expect(provider.requests, hasLength(2));
    debugPrint(
      'NAV0773 terminal_ranking_key_reads=$reads rows=${rows.length} requests=${provider.requests.length}',
    );
    const stock = bool.fromEnvironment('NAV_BATCH21_STOCK');
    expect(reads, stock ? 24 : 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('pulling ranking page zero retires the earlier append', (
    tester,
  ) async {
    final provider = _RankingProvider();
    await _mount(tester, const Size(390, 844), provider);
    final first = provider.requests.single;
    _finish(first, [
      for (var index = 0; index < 24; index++) _row('before reload $index'),
    ], more: true);
    await _frames(tester);
    final scroll = _position(tester);
    scroll.jumpTo(scroll.maxScrollExtent);
    await _frames(tester, 2);
    final pending = provider.requests.last;
    expect(pending.offset, 24);

    scroll.jumpTo(0);
    await _frames(tester, 2);
    await tester.dragFrom(const Offset(195, 245), const Offset(0, 365));
    await _frames(tester);
    final reload = provider.requests.last;
    expect((reload.ranking, reload.offset), (AnimeWitcherGlobalRanking.all, 0));
    expect(reload, isNot(same(first)));
    _finish(reload, [_row('authoritative new ranking')], more: false);
    await _frames(tester);
    expect(_title(tester, 0), 'authoritative new ranking');

    final stale = _CountedRankingRows([
      for (var index = 0; index < 24; index++) _row('old append $index'),
    ]);
    _finish(pending, stale, more: false);
    await _frames(tester);
    final rows = _delegate(tester).estimatedChildCount;
    debugPrint(
      'NAV0754 retired_ranking_reads=${stale.reads} final_rows=$rows requests=${provider.requests.length}',
    );
    expect(stale.reads, 0);
    expect(rows, 1);
    expect(_title(tester, 0), 'authoritative new ranking');
    expect(provider.requests.map((request) => request.offset), [0, 24, 0]);
    expect(tester.takeException(), isNull);
  });

  for (final size in [const Size(390, 844), const Size(1260, 900)]) {
    testWidgets(
      'Arabic ranking appends 24 pages without reordering at ${size.width}',
      (tester) async {
        final provider = _RankingProvider();
        await _mount(tester, size, provider);
        expect(provider.requests, hasLength(1));
        final first = provider.requests.single;
        expect(
          (first.ranking, first.offset, first.limit),
          (AnimeWitcherGlobalRanking.all, 0, 24),
        );
        _finish(first, [
          _row('original trimmed winner', url: 'shared'),
          _row('first-page duplicate stays', url: ' shared '),
          _row('fallback identity', url: ' ', id: 42),
          for (var i = 3; i < 24; i++) _row('page 0 row $i'),
        ], more: true);
        await _frames(tester);
        expect(_title(tester, 0), 'original trimmed winner');
        expect(_title(tester, 1), 'first-page duplicate stays');
        expect(_title(tester, 2), 'fallback identity');

        const appended = 24;
        for (var page = 1; page <= appended; page++) {
          final position = _position(tester);
          position.jumpTo(position.maxScrollExtent);
          await _frames(tester, 2);
          final calendarRequests = provider.requests
              .where(
                (request) => request.ranking == AnimeWitcherGlobalRanking.all,
              )
              .toList();
          expect(calendarRequests, hasLength(page + 1));
          final request = calendarRequests.last;
          expect(
            (request.ranking, request.offset, request.limit),
            (AnimeWitcherGlobalRanking.all, page * 24, 24),
          );
          _finish(request, [
            _row('must not replace original', url: ' shared '),
            _row('fallback identity', url: '', id: 42),
            for (var i = 0; i < 22; i++) _row('page $page row $i'),
          ], more: page < appended);
          await _frames(tester, 3);
          expect(_delegate(tester).estimatedChildCount, 24 + 22 * page);
          expect(_title(tester, 24 + 22 * (page - 1)), 'page $page row 0');
          expect(_title(tester, 23 + 22 * page), 'page $page row 21');
          if (page == 12) {
            await _choose(tester, AnimeWitcherGlobalRanking.continuing);
            final other = provider.requests.last;
            expect(other.ranking, AnimeWitcherGlobalRanking.continuing);
            expect(other.offset, 0);
            _finish(other, [_row('secondary tab only')], more: false);
            await _frames(tester);
            expect(_visibleCard('secondary tab only'), findsOneWidget);
            await _choose(tester, AnimeWitcherGlobalRanking.all);
            expect(_position(tester), same(position));
            expect(_delegate(tester).estimatedChildCount, 24 + 22 * page);
          }
        }
        final position = _position(tester);
        position.jumpTo(position.maxScrollExtent);
        await _frames(tester);
        expect(_visibleCard('page 24 row 21'), findsOneWidget);
        expect(provider.requests, hasLength(appended + 2));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'deep ranking resets keys on page-zero and honors a mutable provider row',
    (tester) async {
      final provider = _RankingProvider();
      await _mount(tester, const Size(390, 844), provider);
      final original = provider.requests.single;
      _finish(original, [
        for (var i = 0; i < 24; i++) _row('first generation $i'),
      ], more: true);
      await _frames(tester);
      for (var page = 1; page <= 4; page++) {
        final position = _position(tester);
        position.jumpTo(position.maxScrollExtent);
        await _frames(tester, 2);
        _finish(provider.requests.last, [
          for (var n = 0; n < 24; n++) _row('discarded $page-$n'),
        ], more: true);
        await _frames(tester, 3);
      }

      final saved = _position(tester);
      saved.jumpTo(0);
      await _frames(tester);
      await tester.dragFrom(const Offset(195, 245), const Offset(0, 365));
      await _frames(tester);
      final refresh = provider.requests.last;
      expect(refresh.offset, 0);
      final mutable = _MutableUrl('dynamic before');
      _finish(refresh, [
        mutable,
        for (var i = 1; i < 24; i++) _row('refreshed $i'),
      ], more: true);
      await _frames(tester);
      expect(_delegate(tester).estimatedChildCount, 24);
      for (var page = 1; page <= 4; page++) {
        saved.jumpTo(saved.maxScrollExtent);
        await _frames(tester, 2);
        final request = provider.requests.last;
        expect(request.offset, page * 24);
        _finish(request, [
          for (var n = 0; n < 24; n++) _row('current $page-$n'),
        ], more: true);
        await _frames(tester, 3);
      }

      mutable.current = 'dynamic after';
      saved.jumpTo(saved.maxScrollExtent);
      await _frames(tester, 2);
      final last = provider.requests.last;
      expect(last.offset, 120);
      _finish(
        last,
        [
          _row(
            'reuse removed page-zero key',
            url: 'fixture-first generation 0',
          ),
          _row('reuse pre-mutation key', url: 'dynamic before'),
          _row('duplicate mutated key', url: ' dynamic after '),
        ],
        more: true,
        nextOffset: last.offset,
      );
      await _frames(tester, 3);
      expect(_delegate(tester).estimatedChildCount, 122);
      expect(_title(tester, 120), 'reuse removed page-zero key');
      expect(_title(tester, 121), 'reuse pre-mutation key');
      saved.jumpTo(saved.maxScrollExtent);
      await _frames(tester);
      expect(provider.requests.last, same(last));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'short ranking keeps retry, page-zero refresh, tabs and generation isolation',
    (tester) async {
      final provider = _RankingProvider();
      await _mount(tester, const Size(390, 844), provider);
      final original = provider.requests.single;
      _finish(original, [
        for (var i = 0; i < 22; i++) _row('old initial $i'),
      ], more: true);
      await _frames(tester);
      final saved = _position(tester);
      saved.jumpTo(saved.maxScrollExtent);
      await _frames(tester, 2);
      final failed = provider.requests.last;
      expect(failed.offset, 24);
      failed.response.completeError(StateError('local fixture append'));
      await _frames(tester);
      final retry = find
          .widgetWithText(TextButton, 'إعادة المحاولة')
          .hitTestable();
      expect(retry, findsOneWidget);
      await tester.tap(retry);
      await _frames(tester, 2);
      expect(provider.requests.last.offset, 24);
      _finish(provider.requests.last, [_row('old last')], more: false);
      await _frames(tester);
      expect(_delegate(tester).estimatedChildCount, 23);

      await _choose(tester, AnimeWitcherGlobalRanking.continuing);
      final continuing = provider.requests.last;
      expect(
        (continuing.ranking, continuing.offset),
        (AnimeWitcherGlobalRanking.continuing, 0),
      );
      _finish(continuing, [_row('continuing only')], more: false);
      await _frames(tester);
      expect(_visibleCard('continuing only'), findsOneWidget);
      await _choose(tester, AnimeWitcherGlobalRanking.all);
      expect(provider.requests, hasLength(4));
      expect(_position(tester), same(saved));
      saved.jumpTo(0);
      await _frames(tester);
      await tester.dragFrom(const Offset(195, 245), const Offset(0, 365));
      await _frames(tester);
      final refresh = provider.requests.last;
      expect(
        (refresh.ranking, refresh.offset),
        (AnimeWitcherGlobalRanking.all, 0),
      );
      _finish(refresh, [
        for (var i = 0; i < 22; i++) _row('refreshed $i'),
      ], more: true);
      await _frames(tester);
      expect(_title(tester, 0), 'refreshed 0');
      saved.jumpTo(saved.maxScrollExtent);
      await _frames(tester);
      final pendingAppend = provider.requests.last;
      expect(pendingAppend.offset, 24);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(GlobalStatisticsScreen)),
      );
      container.read(accountDataRevisionProvider.notifier).bump();
      await _frames(tester);
      final revised = provider.requests.lastWhere(
        (request) =>
            request.ranking == AnimeWitcherGlobalRanking.all &&
            request.offset == 0,
      );
      expect(
        (revised.ranking, revised.offset),
        (AnimeWitcherGlobalRanking.all, 0),
      );
      _finish(pendingAppend, [_row('stale result')], more: false);
      _finish(revised, [
        _row('old last', url: 'fixture-refreshed generation'),
      ], more: false);
      await _frames(tester);
      expect(_delegate(tester).estimatedChildCount, 1);
      expect(_title(tester, 0), 'old last');
      expect(find.text('stale result'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  for (final size in [const Size(390, 844), const Size(1260, 900)]) {
    testWidgets(
      'keeps a pending ranking but only animates visible tabs at ${size.width}',
      (tester) async {
        final provider = _RankingProvider();
        await _mount(tester, size, provider);
        final all = provider.requests.single;
        _finish(all, [
          for (var i = 0; i < 24; i++) _row('initial rank $i'),
        ], more: true);
        await _frames(tester);

        final saved = _position(tester);
        saved.jumpTo(saved.maxScrollExtent);
        await _frames(tester, 2);
        final pending = provider.requests.last;
        expect(
          (pending.ranking, pending.offset, pending.limit),
          (AnimeWitcherGlobalRanking.all, 24, 24),
        );
        saved.jumpTo(saved.maxScrollExtent);
        await _frames(tester, 2);

        final skeleton = find.byType(AnimePosterShimmer, skipOffstage: false);
        bool tickersEnabled() => skeleton.evaluate().any(TickerMode.of);
        Future<int> sampleTicks() async {
          var callbacks = 0;
          for (var i = 0; i < 5; i++) {
            await tester.pump(const Duration(milliseconds: 16));
            callbacks += tester.binding.transientCallbackCount;
          }
          return callbacks;
        }

        expect(skeleton, findsWidgets);
        expect(tickersEnabled(), isTrue);
        final visible = await sampleTicks();
        expect(visible, greaterThan(0));
        final selectedPixels = saved.pixels;

        await _choose(tester, AnimeWitcherGlobalRanking.continuing);
        final other = provider.requests.last;
        expect(
          (other.ranking, other.offset),
          (AnimeWitcherGlobalRanking.continuing, 0),
        );
        _finish(other, [_row('other ranking loaded')], more: false);
        await _frames(tester, 4);
        expect(_visibleCard('other ranking loaded'), findsOneWidget);
        expect(skeleton, findsWidgets);
        final hiddenMode = tickersEnabled();
        final hidden = await sampleTicks();
        expect(provider.requests, hasLength(3));

        await _choose(tester, AnimeWitcherGlobalRanking.all);
        expect(_position(tester), same(saved));
        expect(saved.pixels, selectedPixels);
        expect(tickersEnabled(), isTrue);
        final resumed = await sampleTicks();
        expect(resumed, greaterThan(0));
        expect(hiddenMode, isFalse);
        expect(hidden, lessThan(visible ~/ 2));

        _finish(pending, [_row('returned ranking result')], more: false);
        await _frames(tester);
        expect(_delegate(tester).estimatedChildCount, 25);
        expect(_title(tester, 24), 'returned ranking result');
        expect(provider.requests, [all, pending, other]);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
