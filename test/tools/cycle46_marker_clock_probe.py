#!/usr/bin/env python3
"""Paired actual native Home warmup marker clock/deadline work witness.

Temporarily instrument only _RenderWarmupMarker, never the warmup
coordinator or the application's production clock API. Run real Flutter
widget/render/ScrollPosition callbacks with deterministic wall-clock
samples and an actual coordinator backed by a recording prefetch boundary.
Restore exact source and remove the generated test even on failure.
Counts actual clock/deadline calls, not whole-device CPU or allocations.
"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "lib/shared/widgets/native_details_warmup.dart"
TEST = ROOT / "test/shared/widgets/cycle46_marker_clock_witness_test.dart"

GLOBALS = """
// Temporary cycle46 test-only clock and operation witness.
DateTime c46MarkerClock = DateTime.utc(2026, 12, 1);
int _c46MarkerProbes = 0;
int _c46MarkerClockReads = 0;
int _c46MarkerDeadlineAdds = 0;
int _c46MarkerScheduled = 0;
int _c46MarkerVisibility = 0;
int _c46MarkerOffers = 0;
void c46MarkerResetWork() {
  _c46MarkerProbes = 0;
  _c46MarkerClockReads = 0;
  _c46MarkerDeadlineAdds = 0;
  _c46MarkerScheduled = 0;
  _c46MarkerVisibility = 0;
  _c46MarkerOffers = 0;
}
List<int> c46MarkerWork() => [
  _c46MarkerProbes, _c46MarkerClockReads, _c46MarkerDeadlineAdds,
  _c46MarkerScheduled, _c46MarkerVisibility, _c46MarkerOffers,
];
DateTime _c46MarkerNow() {
  _c46MarkerClockReads++;
  return c46MarkerClock;
}
DateTime _c46MarkerDeadline(DateTime now) {
  _c46MarkerDeadlineAdds++;
  return now.add(const Duration(seconds: 4));
}
"""

STOCK_HELPER = """
DateTime? _c46MarkerOptionalDeadline(DateTime? lastOffer) =>
    lastOffer == null ? null : _c46MarkerDeadline(lastOffer);
"""

TEST_SOURCE = r'''
import 'dart:convert';

import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/shared/widgets/native_details_warmup.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

MultimediaItem _item(int id) => MultimediaItem(
  title: 'Anime $id',
  url: 'https://animewitcher.com/watch/anime-$id',
  posterUrl: '',
  provider: animeWitcherNativeProviderId,
  contentType: MultimediaContentType.anime,
);

List<String> _ids(Iterable<MultimediaItem> items) =>
    items.map((item) => nativeDetailsWarmupId(item)!).toList();

void main() {
  testWidgets('actual native Home markers keep wall clock offer and scroll parity', (
    tester,
  ) async {
    final initial = DateTime.utc(2026, 12, 1);
    c46MarkerClock = initial;
    c46MarkerResetWork();

    final batches = <List<String>>[];
    final coordinator = NativeDetailsWarmupCoordinator(
      now: () => c46MarkerClock,
      isReady: (_) => false,
      prefetch: (items) async => batches.add(_ids(items)),
    );
    final container = ProviderContainer(
      overrides: [
        nativeDetailsWarmupCoordinatorProvider.overrideWithValue(coordinator),
      ],
    );
    container.read(nativeDetailsWarmupCoordinatorProvider);

    final scroll = ScrollController();
    final railScroll = ScrollController();
    final hero = ValueNotifier<MultimediaItem>(_item(0));
    final rail = List.generate(6, (i) => _item(i + 1));
    final offscreen = _item(81);
    final disabled = _item(80);

    // This is a real nested home-like layout: one visible Hero marker,
    // a six-card horizontal rail, a hidden ticker marker and a distant
    // vertical scroll-cache marker. The real ScrollPosition dispatches
    // only on changed pixels; all seven visible markers stay visible
    // during the small-offset 60Hz-like scroll workload.
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 740,
                height: 420,
                child: SingleChildScrollView(
                  controller: scroll,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ValueListenableBuilder<MultimediaItem>(
                        valueListenable: hero,
                        builder: (context, item, child) => NativeDetailsWarmup(
                          key: const ValueKey('hero-marker'),
                          item: item,
                          child: const SizedBox(
                            height: 160,
                            child: ColoredBox(color: Colors.blue),
                          ),
                        ),
                      ),
                      SizedBox(
                        height: 100,
                        child: ListView(
                          controller: railScroll,
                          scrollDirection: Axis.horizontal,
                          padding: EdgeInsets.zero,
                          children: [
                            for (final item in rail)
                              SizedBox(
                                width: 100,
                                child: NativeDetailsWarmup(
                                  item: item,
                                  child: const ColoredBox(color: Colors.red),
                                ),
                              ),
                          ],
                        ),
                      ),
                      TickerMode(
                        enabled: false,
                        child: NativeDetailsWarmup(
                          item: disabled,
                          child: const SizedBox(height: 40),
                        ),
                      ),
                      const SizedBox(height: 760),
                      NativeDetailsWarmup(
                        item: offscreen,
                        child: const SizedBox(height: 100),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    addTearDown(() {
      hero.dispose();
      railScroll.dispose();
      scroll.dispose();
      coordinator.dispose();
      container.dispose();
    });
    await tester.pump();
    expect(tester.takeException(), isNull);

    final expected = {for (var i = 0; i < 7; i++) 'anime-$i'};
    List<String> warmedSince(int index) =>
        batches.skip(index).expand((items) => items).toList();

    expect(warmedSince(0), hasLength(7));
    expect(warmedSince(0).toSet(), expected);
    expect(c46MarkerWork()[5], greaterThanOrEqualTo(7));
    final trace = <Object?>[];

    void record(String name) {
      final work = c46MarkerWork();
      // Do not compare clock/add counts here: they are the optimization.
      // The actual probe entries, queued callbacks, visibility checks and
      // successful marker offers must be exactly unchanged.
      trace.add([name, work[0], work[3], work[4], work[5],
        batches.map((items) => List<String>.of(items)).toList()]);
      // ignore: avoid_print
      print('C46_MARKER_WORK $name ${work.join(' ')}');
    }

    // 120 genuine position changes and frames, each elapsed 16ms, with
    // seven previously offered cards within their original 4s cooldown.
    c46MarkerResetWork();
    final firstBatches = batches.length;
    for (var i = 0; i < 120; i++) {
      c46MarkerClock = initial.add(Duration(milliseconds: (i + 1) * 16));
      scroll.jumpTo(i.isEven ? 2.0 : 8.0);
      await tester.pump(const Duration(milliseconds: 16));
    }
    final scrolling = c46MarkerWork();
    expect(scrolling[0], greaterThanOrEqualTo(120 * 7));
    expect(scrolling[5], 0);
    expect(batches.length, firstBatches);
    record('scroll');

    // Two genuine position changes before the next frame coalesce on an
    // already queued marker generation. This does not change its captured
    // wall-clock sample or allow an extra visibility probe/offer.
    c46MarkerResetWork();
    scroll.jumpTo(3);
    scroll.jumpTo(6);
    scroll.jumpTo(4);
    await tester.pump();
    expect(c46MarkerWork()[5], 0);
    expect(batches.length, firstBatches);
    record('burst');

    // A backward wall-clock correction cannot silently shorten a
    // previously accepted deadline.
    c46MarkerResetWork();
    c46MarkerClock = initial.subtract(const Duration(minutes: 1));
    scroll.jumpTo(7);
    await tester.pump();
    expect(c46MarkerWork()[5], 0);
    expect(batches.length, firstBatches);
    record('backward');

    c46MarkerResetWork();
    c46MarkerClock = initial.add(
      const Duration(seconds: 3, microseconds: 999999),
    );
    scroll.jumpTo(2);
    await tester.pump();
    expect(c46MarkerWork()[5], 0);
    expect(batches.length, firstBatches);
    record('before-first');

    // Exactly 4s is admitted; use the captured time from the actual
    // scroll notification, even though the post-frame callback runs
    // after the clock moved forward by another second.
    coordinator.discardPending();
    c46MarkerResetWork();
    c46MarkerClock = initial.add(const Duration(seconds: 4));
    scroll.jumpTo(6);
    // All visible markers' callbacks are queued synchronously by scroll.
    // The actual offer happens after layout/paint in this next frame.
    c46MarkerClock = initial.add(const Duration(seconds: 5));
    await tester.pump();
    await tester.pump();
    expect(warmedSince(firstBatches), hasLength(7));
    expect(warmedSince(firstBatches).toSet(), expected);
    expect(c46MarkerWork()[5], 7);
    record('first-boundary');
    final secondBatches = batches.length;

    // The next deadline is 8s (queued 4s + four), not 9s using the
    // wall clock at the prior post-frame callback.
    c46MarkerResetWork();
    c46MarkerClock = initial.add(
      const Duration(seconds: 7, microseconds: 999999),
    );
    scroll.jumpTo(3);
    await tester.pump();
    expect(c46MarkerWork()[5], 0);
    expect(batches.length, secondBatches);
    record('before-second');

    coordinator.discardPending();
    c46MarkerResetWork();
    c46MarkerClock = initial.add(const Duration(seconds: 8));
    scroll.jumpTo(7);
    // Replace the Hero identity on the same render object before its
    // previously queued callback runs. Its old generation must not offer
    // and the reset deadline permits the new identity immediately.
    hero.value = _item(99);
    await tester.pump();
    await tester.pump();
    final replaced = {for (var i = 1; i < 7; i++) 'anime-$i', 'anime-99'};
    expect(warmedSince(secondBatches), hasLength(7));
    expect(warmedSince(secondBatches).toSet(), replaced);
    expect(c46MarkerWork()[5], 7);
    record('replaced-at-second-boundary');
    final lastBatches = batches.length;

    // Queued callbacks from a detached route/tree cannot revive old
    // markers or record offers. Ticker-disabled and distant offscreen
    // markers have never contributed any prefetch.
    coordinator.discardPending();
    c46MarkerResetWork();
    c46MarkerClock = initial.add(const Duration(seconds: 12));
    scroll.jumpTo(2);
    expect(c46MarkerWork()[3], greaterThanOrEqualTo(7));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(c46MarkerWork()[5], 0);
    expect(batches.length, lastBatches);
    expect(tester.takeException(), isNull);
    record('detached');
    // ignore: avoid_print
    print('C46_MARKER_TRACE_JSON ${jsonEncode(trace)}');
  });
}
'''


def exact(text: str, old: str, new: str) -> str:
    assert text.count(old) == 1, (old, text.count(old))
    return text.replace(old, new, 1)


def instrument(source: str, stock: bool) -> str:
    anchor = "class _RenderWarmupMarker extends RenderProxyBox {\n"
    assert source.count(anchor) == 1
    pos = source.index(anchor)
    prefix, marker = source[:pos], source[pos:]
    marker = exact(marker, "  void _queueProbe() {\n",
                   "  void _queueProbe() {\n    _c46MarkerProbes++;\n")
    marker = exact(marker, "    final now = DateTime.now();\n",
                   "    final now = _c46MarkerNow();\n")
    marker = exact(marker, "  bool _isCurrent(int generation) {\n",
                   "  bool _isCurrent(int generation) {\n    _c46MarkerVisibility++;\n")
    marker = exact(marker, "    WidgetsBinding.instance.addPostFrameCallback((_) {\n",
                   "    _c46MarkerScheduled++;\n    WidgetsBinding.instance.addPostFrameCallback((_) {\n")
    marker = exact(marker,
                   "        config.container.read(nativeDetailsWarmupCoordinatorProvider).offer(\n",
                   "        _c46MarkerOffers++;\n        config.container.read(nativeDetailsWarmupCoordinatorProvider).offer(\n")
    if stock:
        assert marker.count("_lastOffer?.add(const Duration(seconds: 4)).isAfter(now)") == 1
        assert "_nextOfferAt" not in marker
        marker = exact(marker, "_lastOffer?.add(const Duration(seconds: 4)).isAfter(now)",
                       "_c46MarkerOptionalDeadline(_lastOffer)?.isAfter(now)")
    else:
        assert "_lastOffer" not in marker
        assert marker.count("_nextOfferAt?.isAfter(now)") == 1
        marker = exact(marker, "_nextOfferAt = now.add(const Duration(seconds: 4));",
                       "_nextOfferAt = _c46MarkerDeadline(now);")
    return prefix + GLOBALS + (STOCK_HELPER if stock else "") + marker


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    variant = "stock" if args.stock else "candidate"
    original = SOURCE.read_text()
    assert not TEST.exists(), TEST
    subprocess_result = None
    try:
        SOURCE.write_text(instrument(original, args.stock))
        TEST.write_text(TEST_SOURCE)
        subprocess_result = subprocess.run(
            ["flutter", "test", "--no-pub", "--reporter", "expanded", str(TEST.relative_to(ROOT))],
            cwd=ROOT, capture_output=True, text=True, timeout=240,
        )
    finally:
        SOURCE.write_text(original)
        if TEST.exists():
            TEST.unlink()
    assert subprocess_result is not None
    print(subprocess_result.stdout, end="")
    print(subprocess_result.stderr, end="")
    subprocess_result.check_returncode()
    lines = subprocess_result.stdout.splitlines()
    trace = [line for line in lines if line.startswith("C46_MARKER_TRACE_JSON ")]
    assert len(trace) == 1
    rows = json.loads(trace[0].split(" ", 1)[1])
    stable = json.dumps(rows, ensure_ascii=False, separators=(",", ":")).encode()
    print(f"C46_MARKER_WIRE {len(rows)} {hashlib.sha256(stable).hexdigest()}")
    measurements = {}
    for line in lines:
        if line.startswith("C46_MARKER_WORK "):
            _, phase, *counts = line.split()
            assert phase not in measurements and len(counts) == 6
            values = list(map(int, counts))
            assert all(v >= 0 for v in values)
            measurements[phase] = values
            print(f"C46_MARKER_COUNTS {variant} {phase} " + " ".join(counts))
    assert set(measurements) == {
        "scroll", "burst", "backward", "before-first", "first-boundary",
        "before-second", "replaced-at-second-boundary", "detached",
    }
    probes, now, adds, scheduled, visible, offers = measurements["scroll"]
    assert probes >= 120 * 7 and offers == 0
    if args.stock:
        assert adds >= 120 * 7, measurements["scroll"]
    else:
        assert adds == 0, measurements["scroll"]


if __name__ == "__main__":
    main()
