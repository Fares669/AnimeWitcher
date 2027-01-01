import 'dart:math';

import 'package:animewitcher/core/services/download_v2/download_session_summary_v2.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final start = DateTime.fromMillisecondsSinceEpoch(100000);
  DateTime time(int millis) => start.add(Duration(milliseconds: millis));

  test('steady throughput sample work', () {
    final meter = DownloadSessionThroughputV2();
    meter.observe('chapter', 0, at: start);
    var bytes = 0;
    // Exercise the cumulative chapter observer at the selectable 32-page
    // concurrency limit, in 100ms bursts. Synthetic arrivals, deterministic
    // wall clock: each second ends with exactly the same measured byte rate.
    for (var tick = 1; tick <= 600; tick++) {
      final at = time(tick * 100);
      for (var page = 0; page < 32; page++) {
        bytes += 4096;
        meter.observe('chapter', bytes, at: at);
      }
      if (tick % 10 == 0) {
        expect(meter.sample(at: at), 1310720.0, reason: 'second ${tick ~/ 10}');
      }
    }
  });

  test('cutoff, backward clock, invalid input and reset retain exact rates', () {
    final meter = DownloadSessionThroughputV2();
    expect(meter.sample(at: start), 0);
    meter.observe('', 999, at: time(-1000));
    meter.observe('negative', -1, at: time(-1000));
    meter.observe('a', 100, at: start);
    meter.observe('b', 500, at: start);
    meter.observe('a', 160, at: time(500));
    meter.observe('b', 600, at: time(1000));
    meter.observe('a', 160, at: time(1200));
    meter.observe('a', 120, at: time(1300));
    expect(meter.sample(at: time(1500)), 160 * 1000.0 / 1500);

    meter.observe('a', 200, at: time(4000));
    meter.observe('b', 630, at: time(2000));
    // A future observation remains part of the window, just as before. The
    // cutoff is inclusive even when an older delta follows it in the queue.
    expect(meter.sample(at: time(3500)), 170 * 1000.0 / 3000);
    expect(meter.sample(at: time(5000)), 40 * 1000.0 / 3000);
    meter.observe('a', 210, at: time(4500));
    expect(meter.sample(at: time(7000)), 10 * 1000.0 / 3000);
    // Moving the clock back cannot resurrect a sample already evicted.
    expect(meter.sample(at: time(6900)), 10 * 1000.0 / 3000);
    expect(meter.sample(at: time(7500)), 0);

    meter.clear();
    meter.observe('b', 630, at: time(10000));
    expect(meter.sample(at: time(10500)), 0);
    meter.observe('b', 680, at: time(10500));
    expect(meter.sample(at: time(10000)), 50);
    expect(meter.sample(at: time(13500)), 0);
  });

  test('mixed deterministic observations match the original list window', () {
    final candidate = DownloadSessionThroughputV2();
    final original = _ListWindow();
    final random = Random(28);
    var millis = 0;
    final counters = List<int>.filled(4, 0);
    for (var index = 0; index < 5000; index++) {
      millis += random.nextInt(200);
      final at = time(millis + (random.nextInt(7) == 0 ? -5000 : 0));
      final lane = random.nextInt(counters.length);
      counters[lane] += random.nextInt(15000);
      final id = random.nextInt(13) == 0 ? '' : 'chapter-$lane';
      final bytes = counters[lane] - random.nextInt(20000);
      candidate.observe(id, bytes, at: at);
      original.observe(id, bytes, at);
      if (random.nextInt(3) == 0) {
        expect(candidate.sample(at: at), original.sample(at), reason: 'index $index');
      }
      if (random.nextInt(83) == 0) {
        candidate.clear();
        original.clear();
        expect(candidate.sample(at: at), original.sample(at));
      }
    }
    final last = time(millis + 6000);
    expect(candidate.sample(at: last), original.sample(last));
    expect(candidate.sample(at: last), 0);
  });
}

// Independent oracle: the original removeWhere/fold window, with explicit
// timestamps. The paired CI probe instruments the actual production sampler
// in each checkout, not this oracle.
final class _ListWindow {
  final _highest = <String, int>{};
  final _received = <({int timeMillis, int bytes})>[];
  int? _started;

  void observe(String id, int bytes, DateTime at) {
    if (id.isEmpty || bytes < 0) return;
    final now = at.millisecondsSinceEpoch;
    _started ??= now;
    final previous = _highest[id];
    if (previous == null) {
      _highest[id] = bytes;
      return;
    }
    if (bytes <= previous) return;
    _highest[id] = bytes;
    _received.add((timeMillis: now, bytes: bytes - previous));
  }

  double sample(DateTime at) {
    final now = at.millisecondsSinceEpoch;
    _received.removeWhere((sample) => sample.timeMillis <= now - 3000);
    final bytes = _received.fold<int>(0, (sum, sample) => sum + sample.bytes);
    final started = _started;
    if (started == null || bytes == 0) return 0;
    return bytes * 1000.0 / (now - started).clamp(1000, 3000);
  }

  void clear() {
    _highest.clear();
    _received.clear();
    _started = null;
  }
}
