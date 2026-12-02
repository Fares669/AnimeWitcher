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
}
