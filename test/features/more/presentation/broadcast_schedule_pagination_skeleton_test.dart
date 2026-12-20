import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart'
    show animeWitcherBroadcastDays;
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/more/presentation/broadcast_schedule_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:animewitcher/shared/widgets/shimmer_placeholder.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../home/presentation/discovery/phone_render.dart';

class _PageRequest {
  _PageRequest(this.day, this.offset, this.refresh);
  final String day;
  final int offset;
  final bool refresh;
  final response = Completer<ProviderMediaPage>();

  void complete(List<MultimediaItem> items, {bool hasMore = false}) =>
      response.complete(
        ProviderMediaPage(
          items: items,
          nextOffset: offset + items.length,
          hasMore: hasMore,
        ),
      );
}

class _PagedSchedule implements AnimeWitcherProvider {
  final requests = <_PageRequest>[];

  @override
  bool get supportsBroadcastSchedule => true;

  @override
  Future<ProviderMediaPage> getBroadcastSchedulePage(
    String day, {
    int offset = 0,
    int limit = 30,
    bool refresh = false,
    CancelToken? cancelToken,
  }) {
    final request = _PageRequest(day, offset, refresh);
    requests.add(request);
    return request.response.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected schedule fixture action');
}

class _FixedRevision extends AccountDataRevision {
  @override
  int build() => 0;
}

List<MultimediaItem> _titles(String prefix, int count) => [
  for (var index = 1; index <= count; index++)
    MultimediaItem(
      title: '$prefix $index',
      url: '/local/paginated/$prefix/$index',
      posterUrl: '',
      contentType: MultimediaContentType.anime,
    ),
];

Finder _grid(String day) => find.byKey(PageStorageKey('broadcast-$day'));

Finder _card(String title) => find.byWidgetPredicate(
  (widget) => widget is MultimediaCard && widget.title == title,
);

Finder _appendPosters(String day) =>
    find.descendant(of: _grid(day), matching: find.byType(AnimePosterShimmer));

Future<_PagedSchedule> _open(WidgetTester tester, {bool wide = false}) async {
  final previousPlatform = debugDefaultTargetPlatformOverride;
  final previousFallback = artworkFallbackEnabled.value;
  final previousUnreachable = malArtworkUnreachable.value;
  debugDefaultTargetPlatformOverride = wide
      ? TargetPlatform.linux
      : TargetPlatform.android;
  artworkFallbackEnabled.value = false;
  malArtworkUnreachable.value = false;
  tester.view.physicalSize = wide
      ? const Size(1024, 800)
      : const Size(390, 750);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    debugDefaultTargetPlatformOverride = previousPlatform;
    artworkFallbackEnabled.value = previousFallback;
    malArtworkUnreachable.value = previousUnreachable;
    tester.view.reset();
  });
  await useDiscoveryFonts(tester);
  final fixture = _PagedSchedule();
  await tester.pumpWidget(
    RepaintBoundary(
      key: phoneRegion,
      child: ProviderScope(
        overrides: [
          activeProviderProvider.overrideWithValue(fixture),
          accountDataRevisionProvider.overrideWith(_FixedRevision.new),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createDarkTheme(null),
          builder: (context, navigator) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: navigator!,
          ),
          home: const BroadcastScheduleScreen(),
        ),
      ),
    ),
  );
  await tester.pump();
  expect(fixture.requests.single.offset, 0);
  expect(fixture.requests.single.refresh, isTrue);
  return fixture;
}

Future<ScrollPosition> _requestNext(
  WidgetTester tester,
  _PagedSchedule fixture,
) async {
  final first = fixture.requests.single;
  first.complete(_titles('عمل قائم', 12), hasMore: true);
  await tester.pumpAndSettle();
  final grid = _grid(first.day);
  for (var i = 0; i < 4 && fixture.requests.length == 1; i++) {
    await tester.drag(grid, const Offset(0, -235));
    await tester.pump(const Duration(milliseconds: 150));
  }
  expect(fixture.requests.map((request) => request.offset), [0, 12]);
  expect(fixture.requests.last.refresh, isFalse);
  final position = tester
      .state<ScrollableState>(
        find.descendant(of: grid, matching: find.byType(Scrollable)).first,
      )
      .position;
  position.jumpTo(position.maxScrollExtent);
  await tester.pump();
  expect(_card('عمل قائم 12'), findsOneWidget);
  return position;
}

void main() {
  for (final wide in [false, true]) {
    testWidgets(
      'Broadcast pagination: three in-grid posters while scrolling (wide=$wide)',
      (tester) async {
        final fixture = await _open(tester, wide: wide);
        final position = await _requestNext(tester, fixture);
        final day = fixture.requests.first.day;
        final posters = _appendPosters(day);
        final spinner = find.byType(CircularProgressIndicator);
        debugPrint(
          'BROADCAST_APPEND skeletons='
          '${posters.evaluate().length} spinners=${spinner.evaluate().length}',
        );
        await captureDiscovery(
          tester,
          wide
              ? 'broadcast-next-page-posters-wide'
              : 'broadcast-next-page-posters',
        );
        expect(posters, findsNWidgets(3));
        expect(spinner, findsNothing);
        expect(find.byType(ShimmerSweep), findsNothing);
        const loading = 'جارٍ تحميل المزيد من جدول البث';
        expect(find.bySemanticsLabel(loading), findsOneWidget);
        expect(
          find.descendant(of: posters, matching: find.byType(Focus)),
          findsNothing,
        );
        final end = position.maxScrollExtent;
        await tester.drag(_grid(day), const Offset(0, -160));
        await tester.pump();
        expect(fixture.requests, hasLength(2));
        fixture.requests.last.complete(_titles('عمل جديد', 3));
        await tester.pumpAndSettle();
        expect(posters, findsNothing);
        expect(find.bySemanticsLabel(loading), findsNothing);
        expect(position.maxScrollExtent, closeTo(end, 0.1));
        expect(_card('عمل جديد 1'), findsOneWidget);
        expect(_card('عمل جديد 3'), findsOneWidget);
        expect(_card('عمل قائم 12'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final fail in [false, true]) {
    testWidgets(
      'Broadcast pagination: empty or failed append removes placeholders (failure=$fail)',
      (tester) async {
        final fixture = await _open(tester);
        await _requestNext(tester, fixture);
        final day = fixture.requests.first.day;
        if (fail) {
          fixture.requests.last.response.completeError(
            StateError('synthetic append error'),
          );
        } else {
          fixture.requests.last.complete(const []);
        }
        await tester.pumpAndSettle();
        expect(_appendPosters(day), findsNothing);
        expect(
          find.text('تعذر تحميل المزيد من الجدول'),
          fail ? findsOneWidget : findsNothing,
        );
        expect(_card('عمل قائم 12'), findsOneWidget);
        await tester.drag(_grid(day), const Offset(0, -160));
        await tester.pumpAndSettle();
        expect(fixture.requests, hasLength(2));
      },
    );
  }

  testWidgets(
    'Broadcast pagination: initial, refresh and other weekday are not append',
    (tester) async {
      final fixture = await _open(tester);
      final initial = fixture.requests.single;
      expect(find.byType(AnimeCatalogShimmer), findsOneWidget);
      expect(_appendPosters(initial.day), findsNothing);
      initial.complete(_titles('عمل قائم', 12), hasMore: true);
      await tester.pumpAndSettle();
      // Enter through the actual refresh indicator (the same state used by
      // the mouse drag adapter) with a response explicitly held by the test.
      final refreshIndicator = tester.state<RefreshIndicatorState>(
        find.ancestor(
          of: _grid(initial.day),
          matching: find.byType(RefreshIndicator),
        ),
      );
      unawaited(refreshIndicator.show());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(fixture.requests, hasLength(2));
      final refresh = fixture.requests.last;
      expect(
        (refresh.day, refresh.offset, refresh.refresh),
        (initial.day, 0, true),
      );
      expect(_appendPosters(initial.day), findsNothing);
      expect(_card('عمل قائم 1'), findsOneWidget);
      refresh.complete(_titles('عمل قائم', 12), hasMore: true);
      await tester.pumpAndSettle();

      final otherTab = find.text(
        animeWitcherBroadcastDays[(animeWitcherBroadcastDays.indexOf(
                  initial.day,
                ) +
                1) %
            animeWitcherBroadcastDays.length],
      );
      await tester.ensureVisible(otherTab);
      await tester.pumpAndSettle();
      await tester.tap(otherTab);
      await tester.pumpAndSettle();
      final other = fixture.requests.last;
      expect(other.day, isNot(initial.day));
      expect((other.offset, other.refresh), (0, true));
      expect(_appendPosters(other.day), findsNothing);
      expect(find.byType(AnimeCatalogShimmer), findsOneWidget);
      other.complete(_titles('يوم آخر', 1));
      await tester.pumpAndSettle();
      expect(_card('يوم آخر 1'), findsOneWidget);
      expect(fixture.requests, hasLength(3));
    },
  );
}
