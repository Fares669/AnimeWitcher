import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

const _stock = bool.fromEnvironment('HISTORY_REMOVAL_SCAN_STOCK');
const _owner = 'owner-a';

// Count the actual accesses used by the deletion path, delegating all row
// traversal and writes to a real reopened eager Hive box.
final class _RemovalBox extends Fake implements Box<dynamic> {
  _RemovalBox(this.box);
  final Box<dynamic> box;
  int indexedKeys = 0;
  int indexedValues = 0;
  int keySteps = 0;
  int valueSteps = 0;
  final deletes = <List<dynamic>>[];
  bool rejectDelete = false;
  Future<void>? deleteHold;
  Completer<void>? deleteStarted;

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
  Future<void> deleteAll(Iterable<dynamic> keys) async {
    final requested = keys.toList(growable: false);
    deletes.add(requested);
    if (rejectDelete) throw StateError('fixture deletion rejected');
    final hold = deleteHold;
    if (hold != null) {
      deleteStarted?.complete();
      await hold;
    }
    await box.deleteAll(requested);
  }

  void resetReads() {
    indexedKeys = indexedValues = keySteps = valueSteps = 0;
  }

  void expectScan(int rows, String label) {
    expect(indexedKeys, _stock ? rows : 0, reason: label);
    expect(indexedValues, _stock ? rows : 0, reason: label);
    expect(keySteps, _stock ? 0 : rows, reason: label);
    expect(valueSteps, _stock ? 0 : rows, reason: label);
    debugPrint('HISTORY_REMOVAL_SCAN label=$label stock=$_stock '
        'indexedKeys=$indexedKeys indexedValues=$indexedValues '
        'keySteps=$keySteps valueSteps=$valueSteps requestedDeletes=${deletes.length}');
  }
}

final class _Account extends Fake implements AnimeWitcherAccountService {
  String? owner = _owner;
  final animeRemoved = <String>[];
  final mangaRemoved = <String>[];

  @override
  String? get accountUid => owner;
  @override
  Future<void> removeLastWatched(String mainUrl) async {
    animeRemoved.add(mainUrl);
  }
  @override
  Future<void> removeLastWatchedManga(String mainUrl) async {
    mangaRemoved.add(mainUrl);
  }
}

String _url(String id) => 'https://animewitcher.com/watch/$id';
String _alias(String id) => 'https://www.animewitcher.com/watch/$id/extra?episode=7';

Map<String, dynamic> _row(
  String url, {
  int timestamp = 1,
  String? owner = _owner,
  String? provider = 'AnimeWitcher',
  String kind = 'anime',
}) => {
  'url': url,
  'title': 'Fixture $timestamp',
  'timestamp': timestamp,
  'position': 10,
  'duration': 100,
  'contentType': kind,
  'provider': provider,
  if (owner != null) 'animeWitcherSyncedUid': owner,
};

MultimediaItem _item(
  String url, {
  String? provider = 'AnimeWitcher',
  MultimediaContentType kind = MultimediaContentType.anime,
}) => MultimediaItem(
  title: 'Selected fixture',
  url: url,
  posterUrl: '',
  provider: provider,
  contentType: kind,
);

Future<({Box<dynamic> history, Box<dynamic> resume})> _fixture(
  Map<dynamic, dynamic> rows,
  Map<dynamic, dynamic> resumeRows,
) async {
  final root = await Directory.systemTemp.createTemp('aw-history-removal-');
  Hive.init(root.path);
  addTearDown(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });
  final history = await Hive.openBox<dynamic>(StorageService.kHistoryBox);
  final resume = await Hive.openBox<dynamic>(StorageService.kContinueWatchingBox);
  await history.putAll(rows);
  await resume.putAll(resumeRows);
  await history.close();
  await resume.close();
  return (
    history: await Hive.openBox<dynamic>(StorageService.kHistoryBox),
    resume: await Hive.openBox<dynamic>(StorageService.kContinueWatchingBox),
  );
}

List<dynamic> _selectedKeys(int i) => [
  5000 + i,
  _url('selected-$i'),
  'legacy-selected-$i',
  'EP_selected-$i',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('selected and ordinary history removal scan paired Hive rows in '
      'the same order and leave continue watching alone', () async {
    final rows = <dynamic, dynamic>{
      for (var i = 0; i < 1000; i++) ...{
        'unrelated-$i': _row('https://fixture.invalid/title/$i',
            timestamp: i, owner: 'foreign-owner', provider: 'extension-B'),
        'EP_unrelated-$i': _row('https://fixture.invalid/title/$i',
            timestamp: i, owner: 'foreign-owner', provider: 'extension-B'),
      },
      for (var i = 0; i < 20; i++) ...{
        5000 + i: _row(_alias('selected-$i'), timestamp: 1000 + i, owner: null),
        _url('selected-$i'): _row(_url('selected-$i'), timestamp: 2000 + i),
        'legacy-selected-$i': _row(_alias('selected-$i'),
            timestamp: 1500 + i, owner: ' $_owner ', provider: 'Local'),
        'EP_selected-$i': _row(_alias('selected-$i'),
            timestamp: 3000 + i, owner: '', provider: null),
      },
      _alias('ordinary'): _row(_alias('ordinary'), timestamp: 4001),
      _url('ordinary'): _row(_url('ordinary'), timestamp: 4002),
      'legacy-ordinary': _row(_alias('ordinary'), timestamp: 4003),
      'EP_ordinary': _row(_url('ordinary'), timestamp: 4004),
      'bad-scalar': 'ignored',
      'no-url': {'title': 'Legacy without URL', 'timestamp': 9000},
    };
    final resumeRows = <dynamic, dynamic>{
      for (var i = 0; i < 20; i++)
        _url('selected-$i'): _row(_url('selected-$i'), timestamp: 5000 + i),
      _url('ordinary'): _row(_url('ordinary'), timestamp: 6000),
    };
    final fixture = await _fixture(rows, resumeRows);
    final history = fixture.history;
    final probe = _RemovalBox(history);
    final storage = StorageService()
      ..debugBindHistoryBoxes(history: probe, continueWatching: fixture.resume);
    final account = _Account();
    final repo = HistoryRepository(storage, account);
    final held = repo.getWatchHistory();
    final heldResume = repo.getContinueWatching();
    expect(held, hasLength(1022));
    expect(heldResume, hasLength(21));
    expect(() => held.clear(), throwsUnsupportedError);
    final heldUrls = held.map((record) => record.item.url).toList();
    final expected = Map<dynamic, dynamic>.of(rows);

    expect(history.length, 2086);
    probe.resetReads();
    var scanned = 0;
    for (var i = 0; i < 20; i++) {
      final wanted = _selectedKeys(i);
      final ordered = history.keys.where(wanted.contains).toList();
      expect(ordered, hasLength(4));
      scanned += history.length;
      expect(await repo.removeSelectedFromHistory(
        _item(_alias('selected-$i')),
        isCurrent: () => account.owner == _owner,
      ), isTrue);
      expect(probe.deletes.last, ordered);
      expect(history.keys.where(wanted.contains), isEmpty);
      for (final key in ordered) {
        expected.remove(key);
      }
    }
    expect(scanned, 40960);
    probe.expectScan(scanned, 'selected');
    expect(probe.deletes, hasLength(20));
    expect(account.animeRemoved, [for (var i = 0; i < 20; i++) _alias('selected-$i')]);
    expect(account.mangaRemoved, isEmpty);
    expect(storage.debugOwnedHistorySnapshotRows.history, 0);
    expect(held.map((record) => record.item.url), heldUrls);
    expect(repo.getContinueWatching(), same(heldResume));
    expect(repo.getWatchHistory(), hasLength(1002)); // also warms the ordinary read

    final ordinaryAlias = _alias('ordinary');
    final ordinaryMain = _url('ordinary');
    final ordinaryKeys = {ordinaryAlias, ordinaryMain, 'legacy-ordinary', 'EP_ordinary'};
    final ordered = <dynamic>{
      ordinaryAlias, ordinaryMain, ...history.keys.where(ordinaryKeys.contains),
    }.toList();
    expect(ordered, hasLength(4));
    expect(history.length, 2006);
    probe.resetReads();
    await repo.removeFromHistory(ordinaryAlias);
    probe.expectScan(2006, 'ordinary');
    expect(probe.deletes.last, ordered);
    for (final key in ordered) {
      expected.remove(key);
    }
    expect(account.animeRemoved.last, ordinaryAlias);
    expect(account.animeRemoved, hasLength(21));
    expect(repo.getWatchHistory(), hasLength(1001));
    expect(held.map((record) => record.item.url), heldUrls);
    expect(repo.getContinueWatching(), same(heldResume));
    expect(history.toMap(), expected);
    expect(fixture.resume.toMap(), resumeRows);
    await history.close();
    await fixture.resume.close();
    final persistedHistory = await Hive.openBox<dynamic>(StorageService.kHistoryBox);
    final persistedResume = await Hive.openBox<dynamic>(StorageService.kContinueWatchingBox);
    expect(persistedHistory.toMap(), expected);
    expect(persistedResume.toMap(), resumeRows);
  });

  test('history selection scan fails closed, keeps failed snapshots, and '
      'does not sync after the account changes during a deletion', () async {
    final ownerUrl = _url('owner-conflict');
    final providerUrl = _url('provider-conflict');
    final kindUrl = _url('kind-conflict');
    final onlyEpisodeUrl = _url('only-episode');
    final failedUrl = _url('held-delete');
    const mangaUrl = 'https://animewitcher.com/manga/synthetic';
    final rows = <dynamic, dynamic>{
      ownerUrl: _row(ownerUrl),
      'EP_owner-safe': _row(_alias('owner-conflict')),
      'zz-owner-conflict': _row(_alias('owner-conflict'), owner: 'foreign-owner'),
      providerUrl: _row(providerUrl, provider: 'extension-A'),
      'EP_provider-conflict': _row(_alias('provider-conflict'), provider: 'extension-B'),
      kindUrl: _row(kindUrl),
      'zz-kind-conflict': _row(_alias('kind-conflict'), kind: 'manga'),
      'EP_only': _row(onlyEpisodeUrl),
      failedUrl: _row(failedUrl),
      'legacy-held': _row(_alias('held-delete'), owner: null),
      'EP_held': _row(failedUrl),
      mangaUrl: _row(mangaUrl, kind: 'manga'),
      'EP_manga': _row(mangaUrl, kind: 'manga', provider: 'Local'),
      'unrelated': _row('https://fixture.invalid/other', owner: 'foreign-owner'),
    };
    final resumeRows = {failedUrl: _row(failedUrl)};
    final fixture = await _fixture(rows, resumeRows);
    final history = fixture.history;
    final probe = _RemovalBox(history);
    final storage = StorageService()
      ..debugBindHistoryBoxes(history: probe, continueWatching: fixture.resume);
    final account = _Account();
    final repo = HistoryRepository(storage, account);
    final held = repo.getWatchHistory();
    final resume = repo.getContinueWatching();
    final orderedKeys = history.keys.toList();
    bool isCurrent() => account.owner == _owner;
    for (final (item, conflict, label) in [
      (_item(ownerUrl), 'zz-owner-conflict', 'owner-conflict'),
      (_item(providerUrl, provider: 'extension-A'), 'EP_provider-conflict', 'provider-conflict'),
      (_item(kindUrl), 'zz-kind-conflict', 'kind-conflict'),
      (_item(onlyEpisodeUrl), null, 'no-visible-main'),
    ]) {
      probe.resetReads();
      expect(await repo.removeSelectedFromHistory(item, isCurrent: isCurrent), isFalse);
      probe.expectScan(conflict == null ? orderedKeys.length : orderedKeys.indexOf(conflict) + 1, label);
      expect(probe.deletes, isEmpty);
      expect(repo.getWatchHistory(), same(held));
      expect(repo.getContinueWatching(), same(resume));
      expect(history.toMap(), rows);
      expect(account.animeRemoved, isEmpty);
      expect(account.mangaRemoved, isEmpty);
    }
    probe.resetReads();
    expect(await repo.removeSelectedFromHistory(_item(failedUrl),
        isCurrent: () => false), isFalse);
    probe.expectScan(0, 'not-current');
    expect(probe.deletes, isEmpty);

    // A legitimate manga selection still removes all of its own aliases
    // and uses the manga remote callback, never anime history.
    final expected = Map<dynamic, dynamic>.of(rows);
    expect(await repo.removeSelectedFromHistory(
      _item(mangaUrl, kind: MultimediaContentType.manga), isCurrent: isCurrent,
    ), isTrue);
    final mangaKeys = orderedKeys.where({mangaUrl, 'EP_manga'}.contains).toList();
    expect(probe.deletes.last, mangaKeys);
    for (final key in mangaKeys) {
      expected.remove(key);
    }
    expect(account.mangaRemoved, [mangaUrl]);
    expect(account.animeRemoved, isEmpty);
    final heldAfterManga = repo.getWatchHistory();

    final failedKeys = history.keys.where({failedUrl, 'legacy-held', 'EP_held'}.contains).toList();
    probe.rejectDelete = true;
    probe.resetReads();
    await expectLater(repo.removeSelectedFromHistory(_item(failedUrl), isCurrent: isCurrent),
        throwsStateError);
    probe.expectScan(expected.length, 'delete-rejected');
    expect(probe.deletes.last, failedKeys);
    expect(history.toMap(), expected);
    expect(repo.getWatchHistory(), same(heldAfterManga));
    expect(account.animeRemoved, isEmpty);

    probe.rejectDelete = false;
    final gate = Completer<void>();
    final enteredDelete = Completer<void>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    probe.deleteHold = gate.future;
    probe.deleteStarted = enteredDelete;
    final beforeCalls = probe.deletes.length;
    final authorized = repo.removeSelectedFromHistory(_item(failedUrl), isCurrent: isCurrent);
    await enteredDelete.future;
    expect(probe.deletes, hasLength(beforeCalls + 1));
    expect(probe.deletes.last, failedKeys);
    // Existing authorization has already been validated locally; a switch
    // while that write is held must prevent any subsequent cloud mutation.
    account.owner = 'owner-b';
    gate.complete();
    expect(await authorized, isTrue);
    for (final key in failedKeys) {
      expected.remove(key);
    }
    expect(account.animeRemoved, isEmpty);
    expect(account.mangaRemoved, [mangaUrl]);
    expect(heldAfterManga.any((row) => row.item.url == failedUrl), isTrue);
    final fresh = repo.getWatchHistory();
    expect(fresh, isNot(same(heldAfterManga)));
    expect(fresh.any((row) => row.item.url == failedUrl), isFalse);
    expect(repo.getContinueWatching(), same(resume));
    expect(history.toMap(), expected);
    expect(fixture.resume.toMap(), resumeRows);
    await history.close();
    await fixture.resume.close();
    final persisted = await Hive.openBox<dynamic>(StorageService.kHistoryBox);
    final persistedResume = await Hive.openBox<dynamic>(StorageService.kContinueWatchingBox);
    expect(persisted.toMap(), expected);
    expect(persistedResume.toMap(), resumeRows);
  });
}
