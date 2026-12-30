import 'dart:math';

import 'package:animewitcher/features/manga/reader/widgets/manga_reader_load_scheduler.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_settled_pages.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('packed reader history retains sparse and dense offsets in order', () {
    final random = Random(158);
    final input = [
      -1,
      0,
      7,
      8,
      63,
      64,
      512,
      for (var i = 0; i < 1800; i++) random.nextInt(2400),
      6005,
      12049,
      20801,
      0,
      100,
    ];
    final expected = <int>{};
    final actual = MangaReaderSettledPages();
    for (final index in input) {
      actual.add(index);
      if (index >= 0) expected.add(index);
      expect(actual.contains(index), expected.contains(index));
    }
    final replayed = <int>[];
    actual.visitAscending(replayed.add);
    expect(replayed, expected.toList()..sort());
    expect(actual.contains(12048), isFalse);
    expect(actual.contains(30000), isFalse);
  });

  test('late history replays earlier bytes after a backwards move', () {
    final history = MangaReaderSettledPages();
    final replayed = <int>[];
    void check(List<int> expected) {
      replayed.clear();
      history.visitAscending(replayed.add);
      expect(replayed, expected);
      for (final page in [0, 7, 8, 178, 191, 192, 400, 799, 800]) {
        expect(history.contains(page), expected.contains(page));
      }
    }

    check([]);
    history
      ..add(-1)
      ..add(191)
      ..add(178)
      ..add(192)
      ..add(800)
      ..add(191);
    check([178, 191, 192, 800]);
    history.add(8);
    check([8, 178, 191, 192, 800]);
    history
      ..add(7)
      ..add(0);
    check([0, 7, 8, 178, 191, 192, 800]);
  });

  test(
    'replay keeps the old admission order and notifications across resets',
    () {
      final positions = <int>{
        50,
        48,
        47,
        49,
        46,
        45,
        44,
        43,
        42,
        52,
        51,
        53,
        78,
        64,
        65,
        66,
        67,
        68,
        for (var i = 1; i < 42; i++) i,
      };
      final history = MangaReaderSettledPages();
      for (final page in positions) {
        history.add(page);
      }
      for (final count in [65, 120, 400]) {
        for (final width in [1, 6, 20]) {
          final expected = MangaReaderLoadBatchController(
            pageCount: count,
            initialPage: 49,
            batchSize: width,
          );
          final actual = MangaReaderLoadBatchController(
            pageCount: count,
            initialPage: 49,
            batchSize: width,
          );
          final expectedStates = <List<int>>[];
          final actualStates = <List<int>>[];
          expected.addListener(
            () => expectedStates.add(expected.unlockedPages.toList()),
          );
          actual.addListener(
            () => actualStates.add(actual.unlockedPages.toList()),
          );
          (positions.toList()..sort()).forEach(expected.markSettled);
          history.visitAscending(actual.markSettled);
          expect(actualStates, expectedStates);
          expect(
            actual.unlockedPages.toList(),
            expected.unlockedPages.toList(),
          );
          expected.dispose();
          actual.dispose();
        }
      }
    },
  );

  test('packed reader bootstrap matches ascending replay and future notifications', () {
    const stock = bool.fromEnvironment('CYCLE29_PACKED_REPLAY_BASELINE');
    void check({required int count, required int initial, required int width,
        required Iterable<int> positions, bool measure = false}) {
      final history = MangaReaderSettledPages();
      for (final page in positions) history.add(page);
      final expected = MangaReaderLoadBatchController(pageCount: count, initialPage: initial, batchSize: width);
      final initialCount = expected.admittedPageCount;
      history.visitAscending(expected.markSettled);
      final trace = <(int, int)>[];
      late final MangaReaderLoadBatchController actual;
      MangaReaderSettledPages.debugOnReplay = (callbacks, copiedBytes) => trace.add((callbacks, copiedBytes));
      try {
        if (stock) {
          actual = MangaReaderLoadBatchController(pageCount: count, initialPage: initial, batchSize: width);
          history.visitAscending(actual.markSettled);
        } else {
          actual = Function.apply(MangaReaderLoadBatchController.new, const [], {
            #pageCount: count,
            #initialPage: initial,
            #batchSize: width,
            #settledHistory: history,
          }) as MangaReaderLoadBatchController;
        }
      } finally {
        MangaReaderSettledPages.debugOnReplay = null;
      }
      try {
        expect(actual.admittedPageCount, expected.admittedPageCount);
        expect(actual.unlockedPages.toList(), expected.unlockedPages.toList());
        if (!stock) expect((actual as dynamic).initialAdmittedPageCount, initialCount);
        for (var i = -1; i <= count; i++) {
          expect(actual.canLoad(i), expected.canLoad(i), reason: 'page $i of $count');
        }
        if (measure) {
          expect(trace, stock ? [(4096, 0)] : [(0, 512)]);
          // ignore: avoid_print
          print('CYCLE29_SCHEDULER_REPLAY history=4096 replay=$trace admitted=${actual.admittedPageCount}');
        }
        var expectedUpdates = 0;
        var actualUpdates = 0;
        expected.addListener(() => expectedUpdates++);
        actual.addListener(() => actualUpdates++);
        for (var i = 0; i < count; i++) {
          if (!history.contains(i)) {
            history.add(i);
            break;
          }
        }
        final later = [
          -1, count, count + 9,
          for (var i = count - 1; i >= 0; i--) i,
          if (count > 0) 0,
        ];
        for (final page in later) {
          final before = expectedUpdates;
          expected.markSettled(page);
          actual.markSettled(page);
          expect(actualUpdates, expectedUpdates);
          expect(actual.admittedPageCount, expected.admittedPageCount);
          if (expectedUpdates != before) {
            expect(actual.unlockedPages.toList(), expected.unlockedPages.toList());
          }
        }
        expect(actual.unlockedPages.toList(), expected.unlockedPages.toList());
        expect(actual.admittedPageCount, count);
      } finally {
        expected.dispose();
        actual.dispose();
      }
    }
    final dense = [for (var i = 0; i < 4096; i++) i];
    check(count: 4200, initial: 2048, width: 6, positions: dense, measure: true);
    check(count: 53, initial: 999, width: 20, positions: dense);
    check(count: 5000, initial: 0, width: 20, positions: dense);
    final rng = Random(29);
    final sparse = [-1, 0, 7, 8, 64, 391, 1200, 49, 49,
      for (var i = 0; i < 180; i++) rng.nextInt(650)];
    for (final count in [0, 1, 7, 65, 321, 600]) {
      for (final initial in [-3, count ~/ 2, count + 9]) {
        for (final width in [0, 6, 20, 25]) {
          check(count: count, initial: initial, width: width, positions: sparse);
        }
      }
    }
  });
}
