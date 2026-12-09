import 'package:animewitcher/features/library/presentation/library_page_identity_index.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('consecutive pages normalize each incoming row only', () {
    final index = LibraryPageIdentityIndex<String>();
    final rows = ['A', 'b'];
    var keysRead = 0;
    String key(String row) {
      keysRead++;
      return row.toLowerCase();
    }

    index.append(rows, ['a', 'c', 'C'], key, hasMore: true);
    expect(keysRead, 5);
    index.append(rows, ['b', 'd'], key, hasMore: false);
    expect(keysRead, 7);
    expect(rows, ['A', 'b', 'c', 'd']);

    index.append(rows, ['d'], key, hasMore: true);
    expect(keysRead, 12, reason: 'last page released the index');
  });

  test('membership reuses append keys without retaining extra shelves', () {
    final index = LibraryPageIdentityIndex<String>();
    final rows = ['A', 'b', 'c'];
    var keysRead = 0;
    String key(String row) {
      keysRead++;
      return row.toLowerCase();
    }

    expect(index.contains(rows, 'b', key), isTrue);
    expect(keysRead, 2, reason: 'cold lookups do not build a set');
    index.append(rows, ['d'], key, hasMore: true);
    expect(keysRead, 6);
    expect(index.contains(rows, 'd', key), isTrue);
    expect(index.contains(rows, 'missing', key), isFalse);
    expect(keysRead, 6, reason: 'already normalized by append');
    final otherShelf = ['D'];
    expect(index.contains(otherShelf, 'd', key), isTrue);
    expect(keysRead, 7);
    index.invalidate(rows);
    rows[0] = 'new';
    expect(index.contains(rows, 'a', key), isFalse);
    expect(index.contains(rows, 'new', key), isTrue);
    expect(keysRead, 12);
  });

  test('replacement and cross-shelf loads never reuse stale keys', () {
    final index = LibraryPageIdentityIndex<String>();
    String key(String row) => row.toLowerCase();
    final rows = ['old'];
    index.append(rows, ['OLD'], key, hasMore: true);
    index.invalidate(rows);
    rows[0] = 'new';
    index.append(rows, ['old', 'NEW'], key, hasMore: true);
    final second = ['other'];
    index.append(second, ['new'], key, hasMore: true);
    index.append(rows, ['other'], key, hasMore: false);
    expect(rows, ['new', 'old', 'other']);
    expect(second, ['other', 'new']);
  });
}
