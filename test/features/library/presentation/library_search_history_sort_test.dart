import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/library/presentation/library_lists.dart';
import 'package:flutter_test/flutter_test.dart';

HistoryItem _history(int index, int timestamp) => HistoryItem(
  item: MultimediaItem(
    title: 'Title ${index % 17}',
    url: 'https://example.test/$index',
    posterUrl: '',
    year: 2000 + index % 20,
  ),
  timestamp: timestamp,
  position: 0,
  duration: 0,
);

void main() {
  test(
    'Library search history keeps legacy ordering with and without ties',
    () {
      for (final rows in [
        <HistoryItem>[],
        [for (var i = 601; i > 0; i--) _history(i, i)],
        [for (var i = 601; i > 0; i--) _history(i, i % 23)],
        [for (var i = 601; i > 0; i--) _history(i, i ~/ 23)],
      ]) {
        final original = List<HistoryItem>.of(rows);
        for (final sort in LibrarySort.values) {
          final expected = sortLibraryHistory(
            List<HistoryItem>.of(rows)
              ..sort((a, b) => b.timestamp.compareTo(a.timestamp)),
            sort,
          );
          expect(sortLibrarySearchHistory(rows, sort), expected);
          expect(rows, original);
        }
      }
    },
  );
}
