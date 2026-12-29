import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart' show Box;

/// Model the eager Hive box's common key/value ordering, and count the access
/// operations rather than comparing timings on the test runner's disk.
final class _CountedBox extends Fake implements Box<dynamic> {
  _CountedBox(Map<dynamic, dynamic> source) : rows = Map.of(source);

  final Map<dynamic, dynamic> rows;
  int keyWalks = 0;
  int valueWalks = 0;
  int keySteps = 0;
  int valueSteps = 0;
  int indexedKeyReads = 0;
  int indexedValueReads = 0;

  @override
  int get length => rows.length;

  @override
  Iterable<dynamic> get keys {
    keyWalks++;
    return _keys();
  }

  Iterable<dynamic> _keys() sync* {
    for (final key in rows.keys) {
      keySteps++;
      yield key;
    }
  }

  @override
  Iterable<dynamic> get values {
    valueWalks++;
    return _values();
  }

  Iterable<dynamic> _values() sync* {
    for (final value in rows.values) {
      valueSteps++;
      yield value;
    }
  }

  @override
  dynamic keyAt(int index) {
    indexedKeyReads++;
    return rows.keys.elementAt(index);
  }

  @override
  dynamic getAt(int index) {
    indexedValueReads++;
    return rows.values.elementAt(index);
  }

  @override
  Future<int> clear() async {
    final count = rows.length;
    rows.clear();
    return count;
  }
}

void main() {
  test(
    'both history snapshots use linear paired iterators and no index seeks',
    () async {
      const count = 256;
      const canonical = 'https://animewitcher.com/watch/fixture';
      final rows = <dynamic, dynamic>{
        // Interleave main rows, episode rows, and malformed entries so that
        // skipping a key must advance its corresponding value too.
        for (var i = 0; i < count; i++) ...{
          'EP_$i': {
            'title': 'Episode $i',
            'timestamp': count + 100 + i,
          },
          'media-$i': {
            'title': 'Media $i',
            'url': 'https://fixture.invalid/media/$i',
            'timestamp': i,
            'position': i,
          },
        },
        'alias': {
          'title': 'Older alias',
          'url': 'https://www.animewitcher.com/watch/fixture?episode=2',
          'timestamp': count + 1,
          'animeWitcherSyncedUid': 'previous-owner',
        },
        'bad-row': 'legacy scalar',
        canonical: {
          'title': 'Canonical winner',
          'url': canonical,
          'timestamp': count + 2,
          'animeWitcherSyncedUid': 'fixture-owner',
        },
        7: {'title': 'Legacy integer key', 'timestamp': count + 3},
      };
      final history = _CountedBox(rows);
      final resume = _CountedBox(rows);
      final storage = StorageService()
        ..debugBindHistoryBoxes(history: history, continueWatching: resume);

      final watched = storage.getWatchHistory();
      final watching = storage.getContinueWatching();
      final bulkTitles = [
        for (var i = count - 1; i >= 0; i--) 'Media $i',
      ];
      expect(watched.map((entry) => entry['title']), [
        'Legacy integer key',
        'Canonical winner',
        ...bulkTitles,
      ]);
      expect(watching.map((entry) => entry['title']), [
        'Legacy integer key',
        'Canonical winner',
        'Older alias',
        ...bulkTitles,
      ]);
      expect(watched[1]['url'], canonical);
      expect(watched[1]['animeWitcherSyncedUid'], 'fixture-owner');
      expect(watching[2]['animeWitcherSyncedUid'], 'previous-owner');

      for (final box in [history, resume]) {
        // 516 rows in each box; two complete sequential walks, no random
        // positional lookups. Previously: 260 indexed value reads for history;
        // 516 indexed key reads + 260 indexed value reads for resume.
        expect(box.keyWalks, 1);
        expect(box.valueWalks, 1);
        expect(box.keySteps, rows.length);
        expect(box.valueSteps, rows.length);
        expect(box.indexedKeyReads, 0);
        expect(box.indexedValueReads, 0);
      }

      // The cold traversal is not repeated when a provider re-reads its snapshot.
      expect(storage.getWatchHistory(), same(watched));
      expect(storage.getContinueWatching(), same(watching));
      for (final box in [history, resume]) {
        expect(box.keyWalks, 1);
        expect(box.valueWalks, 1);
      }
      (rows['media-0'] as Map<dynamic, dynamic>)['position'] = 100;
      expect(watched.last['position'], 0);
      expect(watching.last['position'], 0);
      expect(
        () => watching.last['position'] = 100,
        throwsUnsupportedError,
      );

      await storage.clearAllHistory();
      await storage.clearAllContinueWatching();
      expect(storage.getWatchHistory(), isEmpty);
      expect(storage.getContinueWatching(), isEmpty);
      expect(watched, hasLength(count + 2));
      expect(watching, hasLength(count + 3));
      for (final box in [history, resume]) {
        expect(box.keyWalks, 2);
        expect(box.valueWalks, 2);
        expect(box.keySteps, rows.length);
        expect(box.valueSteps, rows.length);
        expect(box.indexedKeyReads, 0);
        expect(box.indexedValueReads, 0);
      }
    },
  );
}
