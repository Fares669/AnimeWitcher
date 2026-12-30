import 'dart:async';

import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/shared/widgets/native_details_warmup.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

MultimediaItem _item(
  int index, {
  String? provider = animeWitcherNativeProviderId,
  String? url,
  MultimediaContentType type = MultimediaContentType.anime,
}) => MultimediaItem(
  title: 'Anime $index',
  url: url ?? 'https://animewitcher.com/watch/anime-$index',
  posterUrl: '',
  provider: provider,
  contentType: type,
);

Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  test('only explicit native anime identities can be speculatively requested', () {
    expect(nativeDetailsWarmupId(_item(1)), 'anime-1');
    expect(
      nativeDetailsWarmupId(_item(1, provider: 'AnimeWitcher')),
      'anime-1',
    );
    expect(nativeDetailsWarmupId(_item(1, provider: 'Other')), isNull);
    expect(nativeDetailsWarmupId(_item(1, provider: null)), isNull);
    expect(
      nativeDetailsWarmupId(_item(1, type: MultimediaContentType.manga)),
      isNull,
    );
    expect(
      nativeDetailsWarmupId(_item(1, url: 'https://else.test/watch/anime-1')),
      isNull,
    );
    expect(
      nativeDetailsWarmupId(
        _item(1, url: 'https://animewitcher.com/watch/a%2Fb'),
      ),
      isNull,
    );
  });

  test('same-frame windows coalesce distinct IDs and prioritize painted anchors', () async {
    final calls = <List<String?>>[];
    final warmup = NativeDetailsWarmupCoordinator(
      prefetch: (items) async =>
          calls.add(items.map(nativeDetailsWarmupId).toList()),
      isReady: (item) => nativeDetailsWarmupId(item) == 'anime-8',
    );
    addTearDown(warmup.dispose);
    final items = List.generate(60, _item);
    bool visible() => true;
    warmup.offer(
      items[1],
      isCurrent: visible,
      group: 'first',
      nearby: () => items.take(30),
    );
    warmup.offer(items[1], isCurrent: visible); // shared card marker
    warmup.offer(
      items[8],
      isCurrent: visible,
      group: 'first',
      nearby: () => fail('The same window must not be enumerated twice'),
    );
    warmup.offer(
      items[31],
      isCurrent: visible,
      group: 'next',
      nearby: () => items.skip(30).take(30),
    );
    warmup.offer(_item(999, provider: 'Other'), isCurrent: visible);
    await _settle();

    final batch = calls.single;
    expect(batch.length, lessThanOrEqualTo(30));
    expect(batch.toSet(), hasLength(batch.length));
    expect(batch.take(2), ['anime-1', 'anime-31']);
    expect(batch, isNot(contains('anime-8')));
    expect(batch, isNot(contains('anime-999')));
  });

  test('fast scrolling drops obsolete candidates and never queues unlimited batches', () async {
    final calls = <List<String?>>[];
    final running = Completer<void>();
    final warmup = NativeDetailsWarmupCoordinator(
      prefetch: (items) async {
        calls.add(items.map(nativeDetailsWarmupId).toList());
        if (calls.length == 1) await running.future;
      },
    );
    addTearDown(warmup.dispose);
    warmup.offer(_item(1), isCurrent: () => true);
    await _settle();
    expect(calls, [
      ['anime-1'],
    ]);
    var oldWindowVisible = true;
    warmup.offer(
      _item(2),
      isCurrent: () => oldWindowVisible,
      nearby: () => List.generate(30, (i) => _item(i + 2)),
    );
    oldWindowVisible = false;
    warmup.offer(_item(99), isCurrent: () => true);
    await _settle();
    expect(calls, hasLength(1));
    // Account/query invalidation while another speculative batch is running.
    warmup.discardPending();
    warmup.offer(_item(100), isCurrent: () => true);
    warmup.offer(_item(101), isCurrent: () => false);
    running.complete();
    await _settle();
    expect(calls, [
      ['anime-1'],
      ['anime-100'],
    ]);
  });

  test('failed or missing speculative reads are rate-limited without surfacing', () async {
    var count = 0;
    var now = DateTime.utc(2026);
    final warmup = NativeDetailsWarmupCoordinator(
      now: () => now,
      prefetch: (_) async {
        count++;
        throw StateError('fixture unavailable');
      },
    );
    addTearDown(warmup.dispose);
    warmup.offer(_item(1), isCurrent: () => true);
    await _settle();
    warmup.offer(_item(1), isCurrent: () => true);
    await _settle();
    expect(count, 1);

    now = now.add(const Duration(seconds: 31));
    warmup.offer(_item(1), isCurrent: () => true);
    await _settle();
    expect(count, 2);
  });

  testWidgets('only painted rail tiles warm, newly exposed scroll tiles follow', (
    tester,
  ) async {
    final warmed = <String?>{};
    final coordinator = NativeDetailsWarmupCoordinator(
      prefetch: (items) async => warmed.addAll(items.map(nativeDetailsWarmupId)),
    );
    final container = ProviderContainer(
      overrides: [
        nativeDetailsWarmupCoordinatorProvider.overrideWithValue(coordinator),
      ],
    );
    addTearDown(() {
      container.dispose();
      coordinator.dispose();
    });
    container.read(nativeDetailsWarmupCoordinatorProvider);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    var built = 0;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                height: 240,
                width: 300,
                child: ListView.builder(
                  controller: scroll,
                  cacheExtent: 1200,
                  itemCount: 30,
                  itemExtent: 100,
                  itemBuilder: (context, index) {
                    built++;
                    return NativeDetailsWarmup(
                      item: _item(index),
                      child: Text('card-$index'),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(built, greaterThan(3)); // cache extent creates offscreen tiles
    expect(warmed, containsAll(['anime-0', 'anime-1', 'anime-2']));
    expect(warmed, isNot(contains('anime-5')));
    scroll.jumpTo(500);
    await tester.pump();
    await tester.pump();
    expect(warmed, containsAll(['anime-5', 'anime-6', 'anime-7']));
    expect(warmed, isNot(contains('anime-12')));
  });

  testWidgets('offstage or ticker-disabled cards and a plain app are harmless', (
    tester,
  ) async {
    var count = 0;
    final coordinator = NativeDetailsWarmupCoordinator(
      prefetch: (_) async {
        count++;
      },
    );
    final container = ProviderContainer(
      overrides: [
        nativeDetailsWarmupCoordinatorProvider.overrideWithValue(coordinator),
      ],
    );
    addTearDown(() {
      container.dispose();
      coordinator.dispose();
    });
    container.read(nativeDetailsWarmupCoordinatorProvider);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Column(
            children: [
              Offstage(
                child: NativeDetailsWarmup(
                  item: _item(1),
                  child: const SizedBox.square(dimension: 100),
                ),
              ),
              TickerMode(
                enabled: false,
                child: NativeDetailsWarmup(
                  item: _item(2),
                  child: const SizedBox.square(dimension: 100),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(count, 0);
    await tester.pumpWidget(
      MaterialApp(
        home: NativeDetailsWarmup(
          item: _item(3),
          child: const Text('No provider scope'),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(count, 0);
  });
}
