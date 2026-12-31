import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/safe_uri.dart';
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

class _ReconcileStorage extends _Storage {
  _ReconcileStorage(super.box, super.events);

  final reads = <String>[];

  @override
  String? getString(String key) {
    reads.add(key);
    return super.getString(key);
  }
}

class _ReconcileAccount extends _Account {
  _ReconcileAccount(super.storage);

  bool signedInWithoutUid = false;
  final pendingUrls = <String>{};
  final pendingQueries = <(String, String)>[];
  final cachedQueries = <(String, String)>[];

  @override
  bool get isSignedIn => super.isSignedIn || signedInWithoutUid;

  @override
  bool hasPendingEpisodeWatched(String mainUrl, String episodeUrl) {
    pendingQueries.add((mainUrl, episodeUrl));
    return pendingUrls.contains(episodeUrl);
  }

  @override
  bool isEpisodeWatchedCached(String mainUrl, String episodeUrl) {
    cachedQueries.add((mainUrl, episodeUrl));
    return false;
  }
}

class _FailingLegacyEpisode extends Episode {
  _FailingLegacyEpisode() : super(name: 'Fixture', url: 'fixture|failing');

  final failure = StateError('fixture legacy getter failure');
  int numberReads = 0;

  @override
  int get episode {
    numberReads++;
    throw failure;
  }
}

// Keep the former normalization as an independent oracle for unusual parent
// links; the measured workload calls the actual repository reconciliation.
String _legacyParent(String mainUrl) {
  final value = mainUrl.trim();
  final uri = safeTryParseUri(value);
  if (uri == null) return value;
  final host = uri.host.toLowerCase();
  if ((host == 'animewitcher.com' || host == 'www.animewitcher.com') &&
      uri.pathSegments.isNotEmpty &&
      uri.pathSegments.first == 'watch') {
    return uri.replace(query: '', fragment: '').toString();
  }
  return value;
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

  test('cold reopened watch-state rows keep owner coercion and exact durable behavior', () async {
    var box = await _temporaryHive();
    const count = 2000;
    final episodes = List<Episode>.generate(count, _episode);
    final keys = [
      for (var i = 0; i < count; i++)
        i % 17 == 0 ? _legacyKey(episodes[i]) : _key(episodes[i]),
    ];
    expect(keys.toSet(), hasLength(count));
    final seed = <String, dynamic>{};
    final normalized = <String, Map<String, dynamic>>{};
    for (var i = 0; i < count; i++) {
      final Object? owner = switch (i % 20) {
        0 => 47,
        1 => true,
        2 => {'legacy': 'map'},
        3 => ['legacy', 'list'],
        4 => '  ',
        5 || 6 => null,
        7 => ' owner-a ',
        8 => 'owner "quoted"\nعربي',
        _ => i.isEven ? 'owner-a' : 'owner-b',
      };
      final Object? watched = switch (i % 13) {
        0 => 'true',
        1 => 1,
        2 => null,
        _ => i.isEven,
      };
      seed[keys[i]] = <String, dynamic>{
        'watched': watched,
        if (i % 20 != 6) 'owner_uid': owner,
        if (i % 20 == 0) 'ignored_legacy': {
          'index': i,
          'nested': [1, {'old': true}],
        },
      };
      final uid = owner?.toString().trim();
      normalized[keys[i]] = _row(watched == true,
        uid == null || uid.isEmpty ? null : uid);
    }
    // A valid V2 document remains authoritative even if some unrelated
    // rows are malformed, or V1 contains an otherwise matching episode.
    final legacyOnly = _episode(count + 1);
    final legacy = jsonEncode({_legacyKey(legacyOnly): true});
    seed.addAll({
      'ignored-null': null,
      'ignored-list': [1, 2],
      'ignored-string': 'old scalar',
      'ignored-number': 17,
    });
    final original = jsonEncode(seed);
    await box.putAll({_v2: original, _v1: legacy});
    await box.close();
    box = await Hive.openBox<dynamic>(StorageService.kSettingsBox);
    final events = <String>[];
    final storage = _ReconcileStorage(box, events);
    final account = _Account(storage);
    final repo = _repository(storage, account);

    bool? expectedFor(int i, String? owner) {
      final row = normalized[keys[i]]!;
      final rowOwner = row['owner_uid'] as String?;
      return owner == null || rowOwner == null || owner == rowOwner
          ? row['watched'] as bool
          : null;
    }

    final observed = <bool?>[];
    storage.reads.clear();
    // WATCH_RESTORE_OWNED_ROWS_TRACE_BEGIN
    for (var i = 0; i < count; i++) {
      final state = repo.getExplicitState(_searchTitle, episodes[i]);
      expect(state, expectedFor(i, account.owner));
      observed.add(state);
    }
    // WATCH_RESTORE_OWNED_ROWS_TRACE_END
    expect(storage.reads, [_v2]);
    expect(events, isEmpty);
    expect(box.get(_v2), original);
    expect(box.get(_v1), legacy);

    // Warm lookups retain only normalized scalar state. Verify mixed account
    // visibility, including the exact old coercions of malformed owner fields.
    for (final owner in ['owner-b', null]) {
      account.owner = owner;
      for (var i = 0; i < count; i++) {
        final state = repo.getExplicitState(_title, episodes[i]);
        expect(state, expectedFor(i, owner));
        observed.add(state);
      }
    }
    for (final owner in ['47', 'true', '{legacy: map}', '[legacy, list]',
      'owner "quoted"\nعربي', 'owner-a']) {
      account.owner = owner;
      for (var i = 0; i < 20; i++) {
        final state = repo.getExplicitState(_searchTitle, episodes[i]);
        expect(state, expectedFor(i, owner));
        observed.add(state);
      }
    }
    expect(repo.getExplicitState(_title, legacyOnly), isNull);
    expect(storage.reads, [_v2]);
    expect(events, isEmpty);
    debugPrint('WATCH_RESTORE_OWNED_ROWS_WIRE rows=$count '
      'reads=${storage.reads.length} states=${observed.length} '
      'v2Sha=${_digest(box.get(_v2) as String)} '
      'v1Sha=${_digest(box.get(_v1) as String)} '
      'visibleSha=${_digest(jsonEncode(observed))}');

    // An already loaded repository retains its existing state cache; an
    // independently opened repository must see the actual durable edits.
    account.owner = 'owner-a';
    const editedIndex = 0; // Previously a legacy key for owner 47.
    const deletedIndex = 10; // An owner-a V2 key with watched=true.
    expect(repo.getExplicitState(_title, episodes[editedIndex]), isNull);
    expect(repo.getExplicitState(_title, episodes[deletedIndex]), isTrue);
    final edited = <String, dynamic>{
      ...seed,
      keys[editedIndex]: _row(true, 'owner-a'),
    }..remove(keys[deletedIndex]);
    await box.put(_v2, jsonEncode(edited));
    await box.close();
    box = await Hive.openBox<dynamic>(StorageService.kSettingsBox);
    storage.debugBindSettingsBox(box);
    final fresh = _repository(storage, account);
    expect(fresh.getExplicitState(_title, episodes[editedIndex]), isTrue);
    expect(fresh.getExplicitState(_title, episodes[deletedIndex]), isNull);
    expect(repo.getExplicitState(_title, episodes[editedIndex]), isNull);
    expect(repo.getExplicitState(_title, episodes[deletedIndex]), isTrue);
    expect(storage.reads, [_v2, _v2]);

    // The normal writer must continue emitting only understood row fields,
    // preserving insertion order and legacy-key fallback across migration.
    final expectedWrite = <String, Map<String, dynamic>>{
      ...normalized,
      keys[editedIndex]: _row(true, 'owner-a'),
    }..remove(keys[deletedIndex]);
    expectedWrite[_key(episodes[editedIndex])] = _row(false, 'owner-a');
    await fresh.setWatched(_searchTitle, episodes[editedIndex], false);
    final written = box.get(_v2) as String;
    expect(written, jsonEncode(expectedWrite));
    expect(box.containsKey(_v1), isFalse);
    expect(events, [
      'set:$_v2', 'remove:$_v1', 'notify',
      'cloud:$_searchTitle:${episodes[editedIndex].url}:false:owner-a:anime',
    ]);
    expect(fresh.getExplicitState(_title, episodes[editedIndex]), isFalse);
    debugPrint('WATCH_RESTORE_OWNED_ROWS_WRITE_WIRE '
      'writtenSha=${_digest(written)} eventsSha=${_digest(jsonEncode(events))}');

    // Missing or malformed V2 still uses the original V1 bool coercion.
    // A valid but empty/ignored-row V2 does not backfill legacy rows.
    final old = jsonEncode({
      _legacyKey(episodes[0]): true,
      _legacyKey(episodes[1]): false,
      _legacyKey(episodes[2]): 'true',
    });
    for (final raw in <String?>[null, '', '{"incomplete":', '[]', 'null']) {
      if (raw == null) {
        await box.delete(_v2);
      } else {
        await box.put(_v2, raw);
      }
      await box.put(_v1, old);
      await box.close();
      box = await Hive.openBox<dynamic>(StorageService.kSettingsBox);
      storage.debugBindSettingsBox(box);
      storage.reads.clear();
      events.clear();
      final fallback = _repository(storage, account);
      expect(fallback.getExplicitState(_searchTitle, episodes[0]), isTrue);
      expect(fallback.getExplicitState(_searchTitle, episodes[1]), isFalse);
      expect(fallback.getExplicitState(_searchTitle, episodes[2]), isFalse);
      expect(storage.reads, [_v2, _v1]);
      expect(events, isEmpty);
      expect(box.get(_v2), raw);
      expect(box.get(_v1), old);
    }
    for (final raw in ['{}', '{"ignored":null,"list":[]}']) {
      await box.put(_v2, raw);
      storage.reads.clear();
      final authoritative = _repository(storage, account);
      expect(authoritative.getExplicitState(_title, episodes[0]), isNull);
      expect(storage.reads, [_v2]);
      expect(box.get(_v1), old);
      expect(events, isEmpty);
    }
  });

  test('reopened detailed episode reconciliation preserves all legacy and owner outcomes', () async {
    var box = await _temporaryHive();
    const count = 1100;
    final episodes = List<Episode>.generate(count, _episode);
    final seed = <String, Map<String, dynamic>>{};
    for (var i = 0; i < count; i++) {
      final episode = episodes[i];
      final category = i % 5;
      // Both v2 and legacy-key rows occur in the real stored v2 document.
      // Pending foreign rows must remain untouched; ownerless legacy rows
      // migrate only through the original first-account upload path.
      final key = category == 1 || category == 3
          ? _legacyKey(episode)
          : _key(episode);
      seed[key] = switch (category) {
        0 => _row(false, 'owner-a'),
        1 => _row(true, null),
        2 => _row(true, 'owner-b'),
        3 => _row(false, 'owner-a'),
        _ => _row(true, 'owner-b'),
      };
    }
    expect(seed, hasLength(count));
    final original = jsonEncode(seed);
    await box.putAll({_v2: original, _v1: '{"obsolete":true}'});
    await box.close();
    box = await Hive.openBox<dynamic>(StorageService.kSettingsBox);
    final events = <String>[];
    final storage = _ReconcileStorage(box, events);
    final account = _ReconcileAccount(storage)
      ..remote = {for (var i = 0; i < count; i += 5) 'episode-$i'}
      ..pendingUrls.addAll([
        for (var i = 0; i < count; i++)
          if (i % 5 == 3 || i % 5 == 4) episodes[i].url,
      ]);
    final repo = _repository(storage, account);
    final migrationKey = 'episode_watch_cloud_migrated_v1:'
        '${_digest('owner-a|${_canonicalTitle()}')}';
    final expected = <String, Map<String, dynamic>>{...seed};
    final expectedEvents = <String>['remote:$_searchTitle:true:owner-a'];
    for (var i = 0; i < count; i++) {
      final episode = episodes[i];
      final category = i % 5;
      if (category == 4) continue;
      final watched = category == 0 || category == 1;
      expected[_key(episode)] = _row(watched, 'owner-a');
      if (category == 1 || category == 3) {
        expectedEvents.add('cloud:$_searchTitle:${episode.url}:$watched:owner-a:anime');
        expected.remove(_legacyKey(episode));
      }
    }
    expectedEvents.addAll(['set:$migrationKey', 'set:$_v2', 'remove:$_v1', 'notify']);
    expect(box.get(_v2), original);
    storage.reads.clear();

    // WATCH_RECONCILE_PARENT_TRACE_BEGIN
    await repo.reconcileWithCloud(_searchTitle, episodes);
    // WATCH_RECONCILE_PARENT_TRACE_END

    expect(storage.reads, [_v2, migrationKey]);
    expect(events, expectedEvents);
    expect(account.pendingQueries, [
      for (final episode in episodes) (_searchTitle, episode.url),
    ]);
    expect(account.cachedQueries, [
      for (var i = 0; i < count; i++)
        if (i % 5 == 1 || i % 5 == 2) (_searchTitle, episodes[i].url),
    ]);
    expect(events.where((event) => event.startsWith('cloud:')), hasLength(440));
    expect(events.where((event) => event.startsWith('remote:')), hasLength(1));
    expect(expected, hasLength(count));
    final wire = box.get(_v2) as String;
    expect(wire, jsonEncode(expected));
    expect(box.get(migrationKey), '1');
    expect(box.containsKey(_v1), isFalse);
    debugPrint('WATCH_RECONCILE_PARENT_WIRE rows=$count pending=${account.pendingQueries.length} '
      'cached=${account.cachedQueries.length} reads=${storage.reads.length} '
      'cloudWrites=440 remoteReads=1 notifications=1 '
      'rowsSha=${_digest(wire)} eventsSha=${_digest(jsonEncode(events))} '
      'migrationSha=${_digest(migrationKey)}');

    await box.close();
    box = await Hive.openBox<dynamic>(StorageService.kSettingsBox);
    storage.debugBindSettingsBox(box);
    expect(box.get(_v2), wire);
    expect(box.get(migrationKey), '1');
    expect(box.containsKey(_v1), isFalse);
    final restored = _repository(storage, account);
    for (final owner in ['owner-a', 'owner-b', null]) {
      account.owner = owner;
      for (var i = 0; i < count; i++) {
        final category = i % 5;
        final rowOwner = category == 4 ? 'owner-b' : 'owner-a';
        final expectedVisible = owner == null || owner == rowOwner
            ? category == 0 || category == 1 || category == 4
            : null;
        expect(restored.getExplicitState(_title, episodes[i]), expectedVisible);
      }
    }
    expect(events, expectedEvents);
  });

  test('lazy reconciliation parent resolution preserves null-owner and legacy getter ordering', () async {
    final box = await _temporaryHive();
    final events = <String>[];
    final storage = _ReconcileStorage(box, events);
    final account = _ReconcileAccount(storage)..owner = null;
    final failing = _FailingLegacyEpisode();
    const malformed = 'https://animewitcher.com/watch/%FF?source=fixture';

    final signedOut = _repository(storage, account);
    await signedOut.reconcileWithCloud(malformed, [failing]);
    expect(events, isEmpty);
    expect(storage.reads, isEmpty);
    expect(failing.numberReads, 0);
    account.signedInWithoutUid = true;
    final missingOwner = _repository(storage, account);
    // WATCH_RECONCILE_GETTER_ORDER_TRACE_BEGIN
    await expectLater(missingOwner.reconcileWithCloud(malformed, [failing]),
      throwsA(same(failing.failure)));
    // WATCH_RECONCILE_GETTER_ORDER_TRACE_END
    expect(failing.numberReads, 1);
    expect(events, ['remote:$malformed:true:null']);
    expect(box.containsKey(_v2), isFalse);

    // A present UID still normalizes the migration key before reading an
    // episode getter. Follow the original URI parser's actual error type,
    // including SDK-specific malformed path handling.
    Object? parentError;
    try {
      _legacyParent(malformed);
    } catch (error) {
      parentError = error;
    }
    events.clear();
    account.owner = 'owner-a';
    final ownerFailure = _FailingLegacyEpisode();
    final owned = _repository(storage, account);
    if (parentError != null) {
      final expectedType = parentError.runtimeType;
      await expectLater(owned.reconcileWithCloud(malformed, [ownerFailure]),
        throwsA(predicate<Object>((caught) => caught.runtimeType == expectedType)));
      expect(ownerFailure.numberReads, 0);
    } else {
      await expectLater(owned.reconcileWithCloud(malformed, [ownerFailure]),
        throwsA(same(ownerFailure.failure)));
      expect(ownerFailure.numberReads, 1);
    }
    expect(events, ['remote:$malformed:true:owner-a']);
    expect(box.containsKey(_v2), isFalse);

    // A UID-less virtual session may still reconcile a valid legacy row.
    // Normalize different actual parents independently, including the old
    // relative and invalid-percent lenience, without a shared parent cache.
    account.owner = null;
    final first = _episode(0);
    final second = _episode(1);
    account.remote = {'episode-1'};
    final parents = [
      _searchTitle,
      ' https://www.animewitcher.com/watch/another?test=1#fragment ',
      'https://animewitcher.com/watch/%zz?source=fixture',
      'https://other.fixture.invalid/watch/one?query=kept#fragment',
      'relative/title?query=kept',
      'https://[invalid',
    ];
    for (final parent in parents) {
      final canonical = _legacyParent(parent);
      final legacy = {
        _digest('$canonical|1:${first.episode}:none'): _row(true, null),
        _digest('$canonical|1:${second.episode}:none'): _row(false, null),
      };
      await box.put(_v2, jsonEncode(legacy));
      events.clear();
      final repo = _repository(storage, account);
      await repo.reconcileWithCloud(parent, [first, second]);
      expect(box.get(_v2), jsonEncode({
        _key(first): _row(false, null), _key(second): _row(true, null),
      }));
      expect(events, ['remote:$parent:true:null', 'set:$_v2', 'remove:$_v1', 'notify']);
    }
  });

  test('failed migration marker keeps the existing legacy document and retry order', () async {
    final box = await _temporaryHive();
    final first = _episode(0);
    final original = jsonEncode({_legacyKey(first): _row(true, null)});
    await box.put(_v2, original);
    final events = <String>[];
    final storage = _ReconcileStorage(box, events);
    final account = _ReconcileAccount(storage);
    final repo = _repository(storage, account);
    final migrationKey = 'episode_watch_cloud_migrated_v1:'
        '${_digest('owner-a|${_canonicalTitle()}')}';
    final remote = 'remote:$_searchTitle:true:owner-a';
    final upload = 'cloud:$_searchTitle:${first.url}:true:owner-a:anime';
    storage.failSetKey = migrationKey;
    await expectLater(repo.reconcileWithCloud(_searchTitle, [first]),
      throwsA(same(storage.failure)));
    expect(events, [remote, upload]);
    expect(box.get(_v2), original);
    expect(box.containsKey(migrationKey), isFalse);
    expect(repo.getExplicitState(_title, first), isTrue);

    storage.failSetKey = null;
    await repo.reconcileWithCloud(_searchTitle, [first]);
    expect(events, [
      remote, upload, remote, upload,
      'set:$migrationKey', 'set:$_v2', 'remove:$_v1', 'notify',
    ]);
    expect(box.get(_v2), jsonEncode({_key(first): _row(true, 'owner-a')}));
    expect(box.get(migrationKey), '1');
  });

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
