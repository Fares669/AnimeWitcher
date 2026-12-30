import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

const _stock = bool.fromEnvironment('HISTORY_ALIAS_SCAN_STOCK');
const _target = 'https://animewitcher.com/watch/fixture';
const _alias = 'https://www.animewitcher.com/watch/fixture/extra?episode=7';
const _episode = 'https://fixture.invalid/episode/7';
const _priorEpisode = 'https://fixture.invalid/episode/6';

// All reads/writes delegate to an actual reopened eager Hive box. Count the
// real positional accesses and sequential iterator steps, not app timing.
final class _ProbeBox extends Fake implements Box<dynamic> {
  _ProbeBox(this.box);
  final Box<dynamic> box;
  int indexedKeys = 0;
  int indexedValues = 0;
  int keySteps = 0;
  int valueSteps = 0;
  final writes = <List<Object?>>[];
  bool rejectDelete = false;
  dynamic rejectPut;
  Future<void> Function(dynamic key, dynamic value)? afterPut;

  @override
  int get length => box.length;
  @override
  Iterable<dynamic> get keys sync* {
    for (final key in box.keys) {
      keySteps++;
      yield key;
    }
  }

  @override
  Iterable<dynamic> get values sync* {
    for (final value in box.values) {
      valueSteps++;
      yield value;
    }
  }

  @override
  dynamic keyAt(int index) {
    indexedKeys++;
    return box.keyAt(index);
  }

  @override
  dynamic getAt(int index) {
    indexedValues++;
    return box.getAt(index);
  }

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      box.get(key, defaultValue: defaultValue);
  @override
  Future<void> put(dynamic key, dynamic value) async {
    writes.add(['put', key]);
    if (key == rejectPut) throw StateError('fixture put rejected');
    await box.put(key, value);
    final callback = afterPut;
    if (callback != null) await callback(key, value);
  }

  @override
  Future<void> deleteAll(Iterable<dynamic> keys) async {
    final snapshot = keys.toList(growable: false);
    writes.add(['deleteAll', ...snapshot]);
    if (rejectDelete) throw StateError('fixture delete rejected');
    await box.deleteAll(snapshot);
  }

  @override
  Stream<BoxEvent> watch({dynamic key}) => box.watch(key: key);

  void resetReads() {
    indexedKeys = indexedValues = keySteps = valueSteps = 0;
  }

  void expectScanWork({
    required int keys,
    required int values,
    required int steps,
    required String label,
  }) {
    expect(indexedKeys, _stock ? keys : 0);
    expect(indexedValues, _stock ? values : 0);
    expect(keySteps, _stock ? 0 : steps);
    expect(valueSteps, _stock ? 0 : steps);
    debugPrint(
      'HISTORY_ALIAS_SCAN $label stock=$_stock indexedKeys=$indexedKeys '
      'indexedValues=$indexedValues keySteps=$keySteps valueSteps=$valueSteps',
    );
  }
}

Map<String, dynamic> _row(
  String url,
  String title,
  int timestamp,
  String owner, {
  String? episodeUrl,
}) => {
  'url': url,
  'title': title,
  'timestamp': timestamp,
  'position': 10,
  'duration': 100,
  'contentType': 'anime',
  'lastEpisodeUrl': episodeUrl,
  'animeWitcherSyncedUid': owner,
  'animeWitcherSyncedAt': timestamp,
};

Map<dynamic, dynamic> _bulkRows(int count) => {
  for (var i = 0; i < count; i++) ...{
    'https://fixture.invalid/title/$i': _row(
      'https://fixture.invalid/title/$i', 'Title $i', i, 'other-owner',
    ),
    'EP_bulk-$i': _row(
      'https://fixture.invalid/title/$i', 'Episode $i', i, 'other-owner',
    ),
  },
};

MultimediaItem _item() => MultimediaItem(
  title: 'Current title',
  url: _alias,
  posterUrl: 'https://fixture.invalid/poster.jpg',
  contentType: MultimediaContentType.anime,
);

Future<({Box<dynamic> history, Box<dynamic> resume})> _fixture(
  Map<dynamic, dynamic> rows,
) async {
  final dir = await Directory.systemTemp.createTemp('aw-history-alias-scan-');
  addTearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });
  Hive.init(dir.path);
  final seed = await Hive.openBox<dynamic>(StorageService.kHistoryBox);
  await seed.putAll(rows);
  await seed.close();
  return (
    history: await Hive.openBox<dynamic>(StorageService.kHistoryBox),
    resume: await Hive.openBox<dynamic>(StorageService.kContinueWatchingBox),
  );
}

bool _episodeKey(dynamic key) => key is String && key.startsWith('EP_');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('history opens and imported saves keep ordered aliases without indexed scans', () async {
    final olderEpisode = _row(_target, 'Previous episode', 9999, 'episode-owner');
    final fixture = await _fixture({
      ..._bulkRows(1000),
      'a-legacy': _row(_alias, 'First equal-timestamp alias', 900, 'winner'),
      'b-legacy': _row(_target, 'Second equal-timestamp alias', 900, 'loser'),
      7: _row(_alias, 'Older integer key', 899, 'older'),
      'bad-row': 'legacy scalar',
      'no-url': {'title': 'Missing URL'},
      'EP_$_episode': _row(_target, 'Target episode', 9998, 'episode-owner'),
      'EP_$_priorEpisode': olderEpisode,
    });
    final history = fixture.history;
    final probe = _ProbeBox(history);
    final storage = StorageService()
      ..debugBindHistoryBoxes(history: probe, continueWatching: fixture.resume);
    final item = _item();
    final initialAliases = history.keys
        .where((key) => [7, 'a-legacy', 'b-legacy'].contains(key))
        .toList();
    expect(initialAliases.indexOf('a-legacy'), lessThan(initialAliases.indexOf('b-legacy')));
    var oldKeys = 0;
    var oldValues = 0;
    var sequentialSteps = 0;
    void beforeSave({required bool missingCanonical}) {
      final keys = history.keys.toList(growable: false);
      oldKeys += keys.length;
      sequentialSteps += keys.length;
      oldValues += keys.where((key) => !_episodeKey(key) && key != _target).length;
      if (missingCanonical) {
        // Legacy latest-row scan, then deletion scan: no await between them.
        oldKeys += keys.length;
        sequentialSteps += keys.length;
        oldValues += keys.where((key) => !_episodeKey(key)).length;
      }
    }

    for (var i = 0; i < 10; i++) {
      if (i == 1) {
        // A direct writer can insert an alias even after canonicalization.
        await history.put(
          'late-alias',
          _row(_alias, 'Newer but noncanonical', 5000, 'wrong-owner'),
        );
      }
      beforeSave(missingCanonical: i == 0);
      await storage.saveProgress(
        item, 20 + i, 100,
        lastEpisodeUrl: _episode, season: 1, episode: 7,
        timestamp: 1000 + i,
        syncedAccountUid: i == 9 ? 'new-owner' : null,
        syncedAt: i == 9 ? 2000 : null,
      );
      final main = history.get(_target) as Map;
      expect(main['url'], _target);
      expect(main['title'], item.title);
      expect(main['position'], 20 + i);
      expect(main['duration'], 100);
      expect(main['timestamp'], 1000 + i);
      expect(main['animeWitcherSyncedUid'], i == 9 ? 'new-owner' : 'winner');
      expect(main['animeWitcherSyncedAt'], i == 9 ? 2000 : 900);
      expect(history.get('EP_$_episode'), main);
      expect(history.get('EP_$_priorEpisode'), olderEpisode);
      for (final key in [...initialAliases, 'late-alias']) {
        expect(history.containsKey(key), isFalse);
      }
      if (i == 0) {
        expect(probe.writes, [
          ['deleteAll', ...initialAliases],
          ['put', _target],
          ['put', 'EP_$_episode'],
        ]);
      }
    }
    beforeSave(missingCanonical: false);
    await storage.recordHistoryOpen(
      item, lastEpisodeUrl: _episode, season: 1, episode: 7,
    );
    final finalRow = Map<dynamic, dynamic>.from(history.get(_target) as Map);
    expect(finalRow['position'], 29);
    expect(finalRow['duration'], 100);
    expect(finalRow['animeWitcherSyncedUid'], 'new-owner');
    expect(history.get('EP_$_episode'), finalRow);
    expect(history.get('bad-row'), 'legacy scalar');
    expect(history.get('no-url'), {'title': 'Missing URL'});
    probe.expectScanWork(
      keys: oldKeys, values: oldValues, steps: sequentialSteps, label: 'open_import',
    );

    // Real on-disk persistence, not just the wrapper's view.
    await history.close();
    final reopened = await Hive.openBox<dynamic>(StorageService.kHistoryBox);
    expect(reopened.get(_target), finalRow);
    expect(reopened.get('EP_$_episode'), finalRow);
    expect(reopened.get('EP_$_priorEpisode'), olderEpisode);
  });

  test('known-history sync reindexes a late alias and respects account guard', () async {
    const a = 'https://animewitcher.com/watch/a';
    const b = 'https://animewitcher.com/watch/b';
    const aEpisode = 'https://fixture.invalid/a-episode';
    const bEpisode = 'https://fixture.invalid/b-episode';
    final canonicalA = _row(a, 'Canonical A', 2, 'old-a', episodeUrl: aEpisode);
    final lateB = _row(
      'https://www.animewitcher.com/watch/b?late=1',
      'Late B', 9000, 'late-owner', episodeUrl: bEpisode,
    );
    final fixture = await _fixture({
      ..._bulkRows(500),
      a: canonicalA,
      'alias-a': _row(a, 'Alias A', 7000, 'wrong-a', episodeUrl: aEpisode),
      'alias-b': _row(b, 'Old B', 3, 'old-b', episodeUrl: bEpisode),
      'EP_$aEpisode': _row(a, 'A episode', 2, 'old-a'),
      'EP_$bEpisode': _row(b, 'B episode', 3, 'old-b'),
      'bad': 17,
    });
    final history = fixture.history;
    final probe = _ProbeBox(history);
    final storage = StorageService()
      ..debugBindHistoryBoxes(history: probe, continueWatching: fixture.resume);
    final initialSize = history.length;
    int? secondSize;
    probe.afterPut = (key, value) async {
      if (key != a || value is! Map || value['animeWitcherSyncedAt'] != 111 || secondSize != null) return;
      // Hold the first completed account-mark write until the real Hive watch
      // stream has observed the late alias. The existing sync listener must
      // invalidate its temporary alias index before the second title.
      final event = history.watch(key: 'late-b').first;
      await history.put('late-b', lateB);
      await event;
      await Future<void>.delayed(Duration.zero);
      secondSize = history.length;
    };
    final updates = <RecentHistoryUpdate>[
      (url: a, episodeUrl: aEpisode, timestamp: 111, position: 77),
      (url: b, episodeUrl: bEpisode, timestamp: 222, position: 88),
    ];
    await storage.syncKnownRecentHistoryRows(
      updates, accountUid: 'active-account', isCurrent: () => true,
    );
    expect(secondSize, isNotNull);
    expect(history.get(a), {
      ...canonicalA, 'timestamp': 111, 'position': 77,
      'animeWitcherSyncedUid': 'active-account', 'animeWitcherSyncedAt': 111,
    });
    expect(history.get(b), {
      ...lateB, 'url': b, 'timestamp': 222, 'position': 88,
      'animeWitcherSyncedUid': 'active-account', 'animeWitcherSyncedAt': 222,
    });
    expect(history.get('EP_$aEpisode'), containsPair('position', 77));
    expect(history.get('EP_$bEpisode'), containsPair('animeWitcherSyncedAt', 222));
    for (final key in ['alias-a', 'alias-b', 'late-b']) {
      expect(history.containsKey(key), isFalse);
    }
    final expectedIndexed = initialSize + secondSize!;
    probe.expectScanWork(
      keys: expectedIndexed, values: expectedIndexed, steps: expectedIndexed, label: 'sync_reindex',
    );

    probe.resetReads();
    final before = history.toMap();
    await storage.syncKnownRecentHistoryRows(
      updates, accountUid: 'stale-account', isCurrent: () => false,
    );
    expect(history.toMap(), before);
    probe.expectScanWork(keys: 0, values: 0, steps: 0, label: 'stale_account');
    // Revoking the guard during the first accepted local update prevents its
    // later account mark and all subsequent rows, as in the stock path.
    var current = true;
    probe.afterPut = (key, value) async {
      if (key == a && value is Map && value['timestamp'] == 333) current = false;
    };
    await storage.syncKnownRecentHistoryRows([
      (url: a, episodeUrl: aEpisode, timestamp: 333, position: 33),
      (url: b, episodeUrl: bEpisode, timestamp: 444, position: 44),
    ], accountUid: 'revoked-account', isCurrent: () => current);
    expect(history.get(a), containsPair('timestamp', 333));
    expect(history.get(a), containsPair('animeWitcherSyncedUid', 'active-account'));
    expect(history.get(a), containsPair('animeWitcherSyncedAt', 111));
    expect(history.get(b), before[b]);
    expect(history.get('EP_$bEpisode'), before['EP_$bEpisode']);
  });

  test('delete and second-put failures preserve exact write boundaries', () async {
    final originalEpisode = _row(_target, 'Original episode', 5, 'old-ep');
    final fixture = await _fixture({
      'old-alias': _row(_alias, 'Original', 50, 'old-owner'),
      'EP_$_episode': originalEpisode,
    });
    final probe = _ProbeBox(fixture.history);
    final storage = StorageService()
      ..debugBindHistoryBoxes(history: probe, continueWatching: fixture.resume);
    final before = fixture.history.toMap();
    final heldSnapshot = storage.getWatchHistory();
    Future<void> save() => storage.saveProgress(
      _item(), 80, 100, lastEpisodeUrl: _episode, timestamp: 75,
    );
    probe.rejectDelete = true;
    await expectLater(save(), throwsStateError);
    expect(fixture.history.toMap(), before);
    expect(probe.writes, [['deleteAll', 'old-alias']]);
    expect(storage.getWatchHistory(), same(heldSnapshot));

    probe.rejectDelete = false;
    probe.rejectPut = 'EP_$_episode';
    probe.writes.clear();
    await expectLater(save(), throwsStateError);
    expect(probe.writes, [
      ['deleteAll', 'old-alias'], ['put', _target], ['put', 'EP_$_episode'],
    ]);
    expect(fixture.history.containsKey('old-alias'), isFalse);
    expect(fixture.history.get(_target), containsPair('animeWitcherSyncedUid', 'old-owner'));
    expect(fixture.history.get(_target), containsPair('position', 80));
    expect(fixture.history.get('EP_$_episode'), originalEpisode);
    // Stock invalidates only after both puts succeed; don't silently change
    // that failure boundary as part of this traversal optimization.
    expect(storage.getWatchHistory(), same(heldSnapshot));
    probe.rejectPut = null;
    await save();
    expect(storage.getWatchHistory(), isNot(same(heldSnapshot)));
    expect(storage.getWatchHistory().single['position'], 80);
    expect(heldSnapshot.single['position'], 10);
  });
}
