import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/search/data/recent_searches.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/search/presentation/search_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:animewitcher/shared/widgets/recoverable_network_state.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
// Match the facade used by SearchScreen.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/memory_storage_service.dart';
import '../../../home/presentation/discovery/phone_render.dart';

const _old = 'البرج';
const _new = 'الرحلة';
const _retry = 'إعادة المحاولة';
const _next = 'تحميل نتائج أكثر';
const _moreRetry = 'إعادة محاولة تحميل المزيد';
const _refresh = 'إعادة محاولة تحديث البحث';
const _timeout = Duration(seconds: 31);

MultimediaItem _work(String name) => MultimediaItem(
  title: name,
  url: '/local/$name',
  posterUrl: '',
  provider: 'local',
);

final class _Call {
  _Call(this.query, this.filters, this.cursor);
  final String query;
  final ProviderSearchFilters filters;
  final int cursor;
  final gate = Completer<ProviderMediaPage>();
  void answer(String? title, {int? next}) => gate.complete(
    ProviderMediaPage(
      items: [if (title != null) _work(title)],
      nextOffset: next ?? 0,
      hasMore: next != null,
    ),
  );
  void fail() => gate.completeError(StateError('local mock error'));
}

final class _Source extends WitanimeProvider {
  _Source()
    : super(
        (uri, {cancelToken}) async =>
            throw StateError('External traffic is disabled'),
      );
  final calls = <_Call>[];
  int prepares = 0;
  bool refusePrepare = false;
  @override
  Future<ProviderMediaPage> searchPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) {
    final call = _Call(query, filters, offset);
    calls.add(call);
    return call.gate.future;
  }

  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async => const [];
  @override
  void prepareForNetworkRetry() {
    prepares++;
    if (refusePrepare) throw StateError('unavailable local preparation');
  }
}

final class _Manager extends ExtensionManager {
  _Manager(this.source);
  final _Source source;
  @override
  List<AnimeWitcherProvider> build() => [source];
}

Future<void> _tick(WidgetTester t, [Duration elapsed = Duration.zero]) async {
  await t.pump(elapsed);
  await t.pump();
}

Finder _item(String title) =>
    find.byWidgetPredicate((w) => w is MultimediaCard && w.title == title);
// The 2x recent-history panel is deliberately taller than the space above
// this keyboard. Scroll the visible page first, just as a touch user would.
Future<void> _reveal(WidgetTester t) async {
  await t.timedDragFrom(
    const Offset(169, 224),
    const Offset(0, -163),
    const Duration(milliseconds: 540),
  );
  await _tick(t, const Duration(milliseconds: 260));
}

Future<void> _reachPoster(WidgetTester t) async {
  final card = _item(_new).hitTestable();
  // A whole-page flick can overshoot the single recovered row between
  // the translucent app bar and the keyboard. Use short controlled drags.
  for (var i = 0; i < 4 && card.evaluate().isEmpty; i++) {
    await t.dragFrom(const Offset(149, 211), const Offset(0, -112));
    await t.pumpAndSettle();
  }
  expect(card, findsOneWidget);
}

Future<void> _press(WidgetTester t, String title) async {
  final text = find.text(title);
  await t.ensureVisible(text);
  await _tick(t);
  await t.tap(text.hitTestable());
  await _tick(t);
}

final class _Route {
  final source = _Source();
  late final ProviderContainer container;
  List<_Call> get calls => source.calls;
  SearchAggregateState get state => container.read(searchPagedResultsProvider);
  PagedSearchNotifier get controller =>
      container.read(searchPagedResultsProvider.notifier);
  Future<void> start(
    WidgetTester t, {
    bool previous = false,
    double scale = 1,
    Size size = const Size(390, 844),
    double keyboard = 0,
  }) async {
    final old = artworkFallbackEnabled.value;
    artworkFallbackEnabled.value = false;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    t.view.viewInsets = FakeViewPadding(bottom: keyboard);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      artworkFallbackEnabled.value = old;
      t.view.reset();
    });
    await useDiscoveryFonts(t);
    container = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(source),
        extensionManagerProvider.overrideWith(() => _Manager(source)),
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
      ],
    );
    addTearDown(container.dispose);
    if (previous) {
      container.read(recentSearchesProvider.notifier).record('مدينة القمر');
    }
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createLightTheme(null),
          debugShowCheckedModeBanner: false,
          builder: (context, body) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
              disableAnimations: true,
            ),
            child: body!,
          ),
          home: const SearchScreen(),
        ),
      ),
    );
    await _tick(t, const Duration(milliseconds: 300));
    expect(calls, hasLength(1));
  }

  Future<void> submit(WidgetTester t, String text) async {
    await t.enterText(find.byType(TextField), text);
    await t.testTextInput.receiveAction(TextInputAction.search);
    await _tick(t);
  }

  Future<void> more(WidgetTester t, {String? title = _old}) async {
    calls.first.answer(title, next: 19);
    await _tick(t);
    await _press(t, _next);
    expect(calls.map((c) => c.cursor), [0, 19]);
  }

  Future<void> refresh(WidgetTester t) async {
    calls.first.answer(_old);
    await _tick(t);
    container
        .read(searchProviderFiltersProvider.notifier)
        .set(const ProviderSearchFilters(sort: 'name_desc'));
    await _tick(t);
    expect(calls.last.filters.sort, 'name_desc');
  }
}

void main() {
  testWidgets(
    'Search response: A frozen initial catalogue yields recoverable feedback without an offline diagnosis',
    (t) async {
      final r = _Route();
      await r.start(t);
      await _tick(t, _timeout);
      expect(r.state.isLoading, isFalse);
      expect(find.byType(RecoverableNetworkState), findsOneWidget);
      expect(find.text('تعذر الاتصال بالإنترنت'), findsNothing);
      expect(find.text(_retry).hitTestable(), findsOneWidget);
      expect(r.calls, hasLength(1));
    },
  );
  testWidgets(
    'Search response: Retry after expiry preserves a committed term and ignores the stale page',
    (t) async {
      final r = _Route();
      await r.start(t);
      r.calls.first.answer(_old);
      await _tick(t);
      await r.submit(t, _new);
      final expired = r.calls.last;
      await _tick(t, _timeout);
      await _press(t, _retry);
      expect(r.calls.map((c) => c.query), ['', _new, _new]);
      r.calls.last.answer(_new);
      await _tick(t);
      expired.answer(_old);
      await _tick(t);
      expect(_item(_new), findsOneWidget);
      expect(_item(_old), findsNothing);
      expect(r.source.prepares, 1);
    },
  );
  testWidgets(
    'Search response: A late success cannot silently replace the expired error before the user retries',
    (t) async {
      final r = _Route();
      await r.start(t);
      await _tick(t, _timeout);
      r.calls.first.answer(_old);
      await _tick(t);
      expect(find.text(_retry), findsOneWidget);
      expect(_item(_old), findsNothing);
    },
  );
  testWidgets(
    'Search response: A normal packet just inside the deadline remains authoritative',
    (t) async {
      final r = _Route();
      await r.start(t);
      await _tick(t, const Duration(seconds: 29));
      r.calls.first.answer(_old);
      await _tick(t);
      await _tick(t, _timeout);
      expect(_item(_old), findsOneWidget);
      expect(find.byType(RecoverableNetworkState), findsNothing);
      expect(r.calls, hasLength(1));
    },
  );
  testWidgets(
    'Search response: A slow append preserves visible cards and exposes the failed cursor',
    (t) async {
      final r = _Route();
      await r.start(t);
      await r.more(t);
      await _tick(t, _timeout);
      expect(r.state.isLoadingMore, isFalse);
      expect(r.state.loadMoreFailed, isTrue);
      expect(r.state.nextOffset, 19);
      expect(_item(_old), findsOneWidget);
      expect(find.text(_moreRetry).hitTestable(), findsOneWidget);
    },
  );
  testWidgets(
    'Search response: Retrying a timed-out continuation cannot duplicate late posters',
    (t) async {
      final r = _Route();
      await r.start(t);
      await r.more(t);
      final expired = r.calls.last;
      await _tick(t, _timeout);
      await _press(t, _moreRetry);
      expect(r.calls.map((c) => c.cursor), [0, 19, 19]);
      r.calls.last.answer(_new);
      await _tick(t);
      expired.answer('قديم');
      await _tick(t);
      expect(r.state.results.single.results.map((item) => item.title), [
        _old,
        _new,
      ]);
      expect(r.source.prepares, 0);
    },
  );
  testWidgets(
    'Search response: A timed-out empty-seed continuation offers a working recovery instead of an endless spinner',
    (t) async {
      final r = _Route();
      await r.start(t);
      await r.more(t, title: null);
      await _tick(t, _timeout);
      await _press(t, _moreRetry);
      r.calls.last.answer(_new);
      await _tick(t);
      expect(_item(_new), findsOneWidget);
      expect(find.text(_next), findsNothing);
    },
  );
  testWidgets(
    'Search response: A stalled sort marks visible cards as earlier results and disables paging',
    (t) async {
      final r = _Route();
      await r.start(t);
      await r.refresh(t);
      await _tick(t, _timeout);
      expect(r.state.visibleReloadFailed, isTrue);
      expect(r.state.hasMore, isFalse);
      expect(_item(_old), findsOneWidget);
      expect(find.text(_refresh).hitTestable(), findsOneWidget);
    },
  );
  testWidgets(
    'Search response: Retry of a stalled sort keeps its selected order and rejects a late failure',
    (t) async {
      final r = _Route();
      await r.start(t);
      await r.refresh(t);
      final expired = r.calls.last;
      await _tick(t, _timeout);
      await _press(t, _refresh);
      expect(r.calls.map((c) => c.filters.sort), [
        'favorites',
        'name_desc',
        'name_desc',
      ]);
      expired.fail();
      r.calls.last.answer(_new);
      await _tick(t);
      expect(_item(_new), findsOneWidget);
      expect(find.text(_refresh), findsNothing);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Search response: A replacement query gets a full deadline of its own',
    (t) async {
      final r = _Route();
      await r.start(t);
      await _tick(t, const Duration(seconds: 27));
      await r.submit(t, _new);
      await _tick(t, const Duration(seconds: 5));
      expect(r.state.isLoading, isTrue);
      expect(find.byType(RecoverableNetworkState), findsNothing);
      r.calls.last.answer(_new);
      await _tick(t);
      r.calls.first.fail();
      await _tick(t);
      expect(_item(_new), findsOneWidget);
    },
  );
  testWidgets(
    'Search response: Replacing a pending append releases its waiter even when the source ignores cancellation',
    (t) async {
      final r = _Route();
      await r.start(t);
      r.calls.first.answer(_old, next: 20);
      await _tick(t);
      bool settled = false;
      unawaited(r.controller.loadMore().then((_) => settled = true));
      await _tick(t);
      await r.submit(t, _new);
      expect(settled, isTrue);
      r.calls.last.answer(_new);
      await _tick(t);
      expect(_item(_new), findsOneWidget);
      expect(_item(_old), findsNothing);
    },
  );
  testWidgets(
    'Search response: Disposing the committed search releases an awaiting manual retry',
    (t) async {
      final r = _Route();
      await r.start(t);
      r.calls.first.fail();
      await _tick(t);
      bool settled = false;
      unawaited(r.controller.retry().then((_) => settled = true));
      await _tick(t);
      await t.pumpWidget(const SizedBox());
      r.container.invalidate(searchPagedResultsProvider);
      await _tick(t);
      expect(settled, isTrue);
      r.calls.last.answer(_old);
      await _tick(t);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Search response: An optional retry preparation failure does not strand the recovery button',
    (t) async {
      final r = _Route();
      await r.start(t);
      r.calls.first.fail();
      await _tick(t);
      r.source.refusePrepare = true;
      await _press(t, _retry);
      expect(t.takeException(), isNull);
      expect(r.calls, hasLength(2));
      r.calls.last.answer(_new);
      await _tick(t);
      expect(_item(_new), findsOneWidget);
    },
  );
  testWidgets(
    'Search response: A keyboard-sized viewport can show recent searches during a stalled catalogue request',
    (t) async {
      final r = _Route();
      await r.start(
        t,
        previous: true,
        size: const Size(320, 650),
        scale: 2,
        keyboard: 390,
      );
      expect(t.takeException(), isNull);
      expect(find.text('مدينة القمر'), findsOneWidget);
      expect(find.text('مسح الكل').hitTestable(), findsOneWidget);
      r.calls.first.answer(_new);
      await _tick(t);
      await _reachPoster(t);
    },
  );
  testWidgets(
    'Search response: History plus a compact connection failure still allows reaching and pressing Retry',
    (t) async {
      final r = _Route();
      await r.start(
        t,
        previous: true,
        size: const Size(320, 650),
        scale: 2,
        keyboard: 385,
      );
      r.calls.first.fail();
      await _tick(t);
      expect(t.takeException(), isNull);
      await _reveal(t);
      await _press(t, _retry);
      r.calls.last.answer(_new);
      await _tick(t);
      await _reachPoster(t);
    },
  );
  testWidgets(
    'Search response: The empty-page action remains reachable below enlarged local history',
    (t) async {
      final r = _Route();
      await r.start(
        t,
        previous: true,
        size: const Size(320, 650),
        scale: 2,
        keyboard: 380,
      );
      r.calls.first.answer(null, next: 12);
      await _tick(t);
      expect(t.takeException(), isNull);
      await _reveal(t);
      await _press(t, _next);
      expect(r.calls.last.cursor, 12);
      r.calls.last.answer(_new);
      await _tick(t);
      await _reachPoster(t);
    },
  );
}
