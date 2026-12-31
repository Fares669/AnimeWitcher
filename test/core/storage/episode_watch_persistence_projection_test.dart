import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

const _title = 'https://animewitcher.com/watch/fixture';
const _searchTitle = '$_title?source=search#result';
const _v2 = 'episode_watch_states_v2';
const _v1 = 'episode_watch_overrides_v1';
const _rows = 2000;
const _writes = 24;

String _digest(String value) => sha256.convert(utf8.encode(value)).toString();

String _canonicalTitle() =>
    Uri.parse(_title).replace(query: '', fragment: '').toString();

Episode _episode(int i) => Episode(
  name: 'Episode $i',
  url: 'fixture|episode-$i',
  season: 1,
  episode: i + 1,
);

String _key(Episode episode) =>
    _digest('episode_watch_v2|url:${episode.url}:none');

String _legacyKey(Episode episode) =>
    _digest('${_canonicalTitle()}|1:${episode.episode}:none');

Map<String, dynamic> _row(bool watched, String? owner) => {
  'watched': watched,
  if (owner != null) 'owner_uid': owner,
};

Object _owner(int i) => i == 61
    ? 'owner "quoted"\nعربي'
    : switch (i % 5) {
        0 => 'owner-a',
        1 => 'owner-b',
        2 => '  ',
        3 => ' owner-a ',
        _ => 47,
      };

class _Storage extends StorageService {
  _Storage(Box<dynamic> box, this.events) {
    debugBindSettingsBox(box);
  }

  final List<String> events;
  final failure = StateError('fixture persistence failure');
  String? failSetKey;
  String? failRemoveKey;

  @override
  Future<void> setString(String key, String? value) async {
    if (key == failSetKey) throw failure;
    await super.setString(key, value);
    events.add('set:$key');
  }

  @override
  Future<void> remove(String key) async {
    if (key == failRemoveKey) throw failure;
    await super.remove(key);
    events.add('remove:$key');
  }
}

class _Account extends AnimeWitcherAccountService {
  _Account(_Storage storage)
    : events = storage.events,
      super(storage: storage, secureStorage: SecureTokenStorage(storage));

  final List<String> events;
  String? owner = 'owner-a';
  Set<String> remote = const <String>{};

  @override
  String? get accountUid => owner;

  @override
  bool get isSignedIn => owner != null;

  @override
  bool isEpisodeWatchedCached(String mainUrl, String episodeUrl) => false;

  @override
  bool hasPendingEpisodeWatched(String mainUrl, String episodeUrl) => false;

  @override
  Future<Set<String>> watchedEpisodeIds(
    String mainUrl, {
    bool refresh = false,
  }) async {
    events.add('remote:$mainUrl:$refresh:$owner');
    return remote;
  }

  @override
  Future<void> setEpisodeWatched({
    required String mainUrl,
    required String episodeUrl,
    required bool watched,
    String animeType = 'anime',
  }) async {
    events.add('cloud:$mainUrl:$episodeUrl:$watched:$owner:$animeType');
  }
}

EpisodeWatchRepository _repository(_Storage storage, _Account account) =>
    EpisodeWatchRepository(
      storage,
      HistoryRepository(storage, account),
      account,
      () => storage.events.add('notify'),
    );

Future<Box<dynamic>> _temporaryHive() async {
  final root = await Directory.systemTemp.createTemp('aw-watch-persistence-');
  Hive.init(root.path);
  addTearDown(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });
  return Hive.openBox<dynamic>(StorageService.kSettingsBox);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('reopened large watch-state document retains exact wire and mutation order', () async {
    var box = await _temporaryHive();
    final episodes = List<Episode>.generate(_rows - 1, _episode);
    final legacyEpisode = _episode(3000);
    final seed = <String, dynamic>{};
    final expected = <String, Map<String, dynamic>>{};
    for (var i = 0; i < episodes.length; i++) {
      final key = _key(episodes[i]);
      final owner = _owner(i);
      final Object watched = i % 3 == 0 ? 'true' : i.isEven;
      seed[key] = <String, dynamic>{
        'owner_uid': owner,
        'watched': watched,
        'ignored_legacy_field': <String, int>{'old': i},
      };
      final normalized = owner.toString().trim();
      expected[key] = _row(watched == true, normalized.isEmpty ? null : normalized);
    }
    // A previously migrated v1 key in the v2 document is still readable.
    seed[_legacyKey(legacyEpisode)] = {'watched': true};
    expected[_legacyKey(legacyEpisode)] = _row(true, null);
    seed['ignored-non-map'] = 'not a state';
    await box.putAll({_v2: jsonEncode(seed), _v1: '{"obsolete":true}'});
    await box.close();
    box = await Hive.openBox<dynamic>(StorageService.kSettingsBox);

    final events = <String>[];
    final expectedEvents = <String>[];
    final storage = _Storage(box, events);
    final account = _Account(storage);
    final repo = _repository(storage, account);
    final wireDigests = <String>[];

    void checkWrite() {
      final wire = box.get(_v2) as String;
      expect(expected.length, _rows);
      expect(wire, jsonEncode(expected));
      expect(box.containsKey(_v1), isFalse);
      expect(events, expectedEvents);
      wireDigests.add(_digest(wire));
    }

    void expectLocalWrite() => expectedEvents.addAll([
      'set:$_v2', 'remove:$_v1', 'notify',
    ]);

    void expectCloudWrite(Episode episode, bool watched) => expectedEvents.add(
      'cloud:$_searchTitle:${episode.url}:$watched:${account.owner}:anime',
    );

    // EPISODE_WATCH_PERSIST_TRACE_BEGIN
    for (var i = 0; i < 12; i++) {
      final episode = episodes[i];
      final watched = i.isOdd;
      expected[_key(episode)] = _row(watched, account.owner);
      expectLocalWrite();
      expectCloudWrite(episode, watched);
      await repo.setWatched(_searchTitle, episode, watched);
      expect(repo.getExplicitState(_title, episode), watched);
      checkWrite();
    }

    for (var i = 0; i < 8; i++) {
      final start = 12 + 3 * i;
      final batch = episodes.sublist(start, start + 3);
      final watched = i.isEven;
      expectLocalWrite();
      for (final episode in batch) {
        expected[_key(episode)] = _row(watched, account.owner);
        expectCloudWrite(episode, watched);
      }
      await repo.setManyWatched(_searchTitle, batch, watched);
      for (final episode in batch) {
        expect(repo.getExplicitState(_title, episode), watched);
      }
      checkWrite();
    }

    // Cloud reconciliation changes the owner of existing rows; it must not
    // reorder their keys, resurrect obsolete fields, or upload foreign marks.
    account.owner = 'owner-b';
    final migrationKey = 'episode_watch_cloud_migrated_v1:'
        '${_digest('owner-b|${_canonicalTitle()}')}';
    for (var i = 0; i < 4; i++) {
      final index = 100 + 5 * i;
      final episode = episodes[index];
      account.remote = {'episode-$index'};
      expect(repo.getExplicitState(_searchTitle, episode), isNull);
      expectedEvents.add('remote:$_searchTitle:true:owner-b');
      if (i == 0) expectedEvents.add('set:$migrationKey');
      expected[_key(episode)] = _row(true, account.owner);
      expectLocalWrite();
      await repo.reconcileWithCloud(_searchTitle, [episode]);
      expect(repo.getExplicitState(_title, episode), isTrue);
      expect(box.get(migrationKey), '1');
      checkWrite();
    }
    // EPISODE_WATCH_PERSIST_TRACE_END

    expect(wireDigests, hasLength(_writes));
    expect(events.where((event) => event == 'set:$_v2'), hasLength(_writes));
    expect(events.where((event) => event == 'remove:$_v1'), hasLength(_writes));
    expect(events.where((event) => event == 'notify'), hasLength(_writes));
    expect(events.where((event) => event.startsWith('cloud:')), hasLength(36));
    expect(events.where((event) => event.startsWith('remote:')), hasLength(4));

    final finalWire = box.get(_v2) as String;
    await box.close();
    box = await Hive.openBox<dynamic>(StorageService.kSettingsBox);
    expect(box.get(_v2), finalWire);
    expect(box.get(migrationKey), '1');
    expect(box.containsKey(_v1), isFalse);
    storage.debugBindSettingsBox(box);
    final reopened = _repository(storage, account);
    expect(reopened.getExplicitState(_searchTitle, legacyEpisode), isTrue);
    expect(reopened.getExplicitState(_searchTitle, episodes[100]), isTrue);
    expect(reopened.getExplicitState(_searchTitle, episodes[0]), isNull);
    account.owner = 'owner-a';
    expect(reopened.getExplicitState(_searchTitle, episodes[0]), isFalse);
    expect(reopened.getExplicitState(_searchTitle, episodes[100]), isNull);
    account.owner = null;
    expect(reopened.getExplicitState(_searchTitle, episodes[100]), isTrue,
        reason: 'Guest visibility retains the existing explicit-state scope.');
    expect(reopened.getExplicitState(_searchTitle, episodes[0]), isFalse);

    debugPrint('EPISODE_WATCH_PERSIST_WIRE rows=$_rows writes=$_writes '
        'cloudWrites=36 cloudReads=4 notifications=$_writes '
        'sequenceSha=${_digest(jsonEncode(wireDigests))} '
        'eventsSha=${_digest(jsonEncode(events))} '
        'reopenedSha=${_digest(finalWire)}');
  });

  test('malformed v2 migrates legacy values with the same owner visibility', () async {
    final box = await _temporaryHive();
    final first = _episode(9);
    final second = _episode(10);
    final third = _episode(11);
    final legacy = <String, dynamic>{
      _legacyKey(first): true,
      _legacyKey(second): false,
      _legacyKey(third): 'true',
    };
    await box.putAll({_v2: '{"truncated":', _v1: jsonEncode(legacy)});
    final events = <String>[];
    final storage = _Storage(box, events);
    final account = _Account(storage)..owner = null;
    final repo = _repository(storage, account);
    expect(repo.getExplicitState(_searchTitle, first), isTrue);
    expect(repo.getExplicitState(_searchTitle, second), isFalse);
    expect(repo.getExplicitState(_searchTitle, third), isFalse);
    account.owner = 'owner-a';
    await repo.setWatched(_searchTitle, first, false);
    expect(box.get(_v2), jsonEncode({
      _legacyKey(first): _row(true, null),
      _legacyKey(second): _row(false, null),
      _legacyKey(third): _row(false, null),
      _key(first): _row(false, 'owner-a'),
    }));
    expect(box.containsKey(_v1), isFalse);
    expect(repo.getExplicitState(_searchTitle, first), isFalse);
    account.owner = 'owner-b';
    expect(repo.getExplicitState(_searchTitle, first), isTrue,
        reason: 'Invisible current state still falls back to ownerless v1.');
    expect(events, [
      'set:$_v2', 'remove:$_v1', 'notify',
      'cloud:$_searchTitle:${first.url}:false:owner-a:anime',
    ]);
  });

  test('failed write or legacy removal preserves existing cache and notification order', () async {
    final box = await _temporaryHive();
    final first = _episode(0);
    final second = _episode(1);
    final seed = jsonEncode({_key(first): _row(false, 'owner-a')});
    const legacy = '{"untouched":true}';
    await box.putAll({_v2: seed, _v1: legacy});
    final events = <String>[];
    final storage = _Storage(box, events);
    final account = _Account(storage);
    final repo = _repository(storage, account);

    storage.failSetKey = _v2;
    await expectLater(repo.setWatched(_searchTitle, first, true),
        throwsA(same(storage.failure)));
    expect(box.get(_v2), seed);
    expect(box.get(_v1), legacy);
    expect(events, isEmpty);
    // _persist publishes its in-memory state before attempting disk I/O.
    // This existing behavior must remain unchanged on both failure paths.
    expect(repo.getExplicitState(_searchTitle, first), isTrue);

    storage.failSetKey = null;
    storage.failRemoveKey = _v1;
    await expectLater(repo.setWatched(_searchTitle, second, true),
        throwsA(same(storage.failure)));
    expect(box.get(_v2), jsonEncode({
      _key(first): _row(true, 'owner-a'),
      _key(second): _row(true, 'owner-a'),
    }));
    expect(box.get(_v1), legacy);
    expect(repo.getExplicitState(_searchTitle, second), isTrue);
    expect(events, ['set:$_v2']);

    storage.failRemoveKey = null;
    await repo.setWatched(_searchTitle, second, false);
    expect(box.get(_v2), jsonEncode({
      _key(first): _row(true, 'owner-a'),
      _key(second): _row(false, 'owner-a'),
    }));
    expect(box.containsKey(_v1), isFalse);
    expect(events, [
      'set:$_v2', 'set:$_v2', 'remove:$_v1', 'notify',
      'cloud:$_searchTitle:${second.url}:false:owner-a:anime',
    ]);
  });
}
