import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

const _titles = 8;
const _episodes = 3;
const _rounds = 20;
const _opens = _titles * _episodes * _rounds;
const _uid = 'animeWitcherSyncedUid';
const _syncedAt = 'animeWitcherSyncedAt';

String _url(int title) => 'https://animewitcher.com/watch/fixture-$title';
String _episodeUrl(int title, int episode) =>
    'https://example.invalid/title-$title/episode-$episode';
String _episodeKey(int title, int episode) => 'EP_${_episodeUrl(title, episode)}';
String _streamUrl(int title, int episode) =>
    'https://example.invalid/stream/$title/$episode';
String _owner(int title, int episode) => 'fixture-owner-$title-$episode';
int _ownerStamp(int title, int episode) => 1000 + title * 10 + episode;
int _position(int title, int episode) => 123 + title * 1000 + episode * 10;
int _duration(int title, int episode) => 600000 + title * 1000 + episode;
String _openedTitle(int round, int title, int episode) => 'Open $round/$title/$episode';

MultimediaItem _item(int title) => MultimediaItem(
  title: 'Fixture title $title',
  url: _url(title),
  posterUrl: 'https://example.invalid/poster/$title.jpg',
  bannerUrl: 'https://example.invalid/banner/$title.jpg',
  description: 'Fixture story $title',
  contentType: MultimediaContentType.anime,
  catalogType: 'TV',
  year: 2020 + title,
  isDubbed: title.isEven,
  provider: 'AnimeWitcher',
  tmdbId: title + 10,
  imdbId: 'fixture-$title',
);

Map<String, dynamic> _expectedRow(
  int title, int episode, int timestamp, String episodeTitle, {
  required String owner,
  required int syncedAt,
}) {
  final item = _item(title);
  return {
    'title': item.title,
    'url': item.url,
    'posterUrl': item.posterUrl,
    'bannerUrl': item.bannerUrl,
    'description': item.description,
    'contentType': item.contentType.name,
    'catalogType': item.catalogType,
    'year': item.year,
    'isDubbed': item.isDubbed,
    'provider': item.provider,
    'tmdbId': item.tmdbId,
    'imdbId': item.imdbId,
    'position': _position(title, episode),
    'duration': _duration(title, episode),
    'lastStreamUrl': _streamUrl(title, episode),
    'lastEpisodeUrl': _episodeUrl(title, episode),
    'season': title % 3 + 1,
    'episode': episode,
    'episodeTitle': episodeTitle,
    'episodeServerName': 'fixture-server',
    'episodeServerNumber': '2',
    'episodePosterUrl': 'https://example.invalid/episode/$title/$episode.jpg',
    'timestamp': timestamp,
    _uid: owner,
    _syncedAt: syncedAt,
  };
}

Future<void> _seedWriterRows(StorageService storage) async {
  for (var title = 0; title < _titles; title++) {
    for (var episode = 1; episode <= _episodes; episode++) {
      await storage.saveProgress(
        _item(title),
        _position(title, episode),
        _duration(title, episode),
        lastStreamUrl: _streamUrl(title, episode),
        lastEpisodeUrl: _episodeUrl(title, episode),
        season: title % 3 + 1,
        episode: episode,
        episodeTitle: 'Initial $title/$episode',
        episodeServerName: 'fixture-server',
        episodeServerNumber: '2',
        episodePosterUrl: 'https://example.invalid/episode/$title/$episode.jpg',
        timestamp: 100 + title * 10 + episode,
        syncedAccountUid: _owner(title, episode),
        syncedAt: _ownerStamp(title, episode),
      );
    }
  }
}

final class _ProbeBox extends Fake implements Box<dynamic> {
  _ProbeBox(this.box);
  final Box<dynamic> box;
  final reads = <dynamic>[];
  final puts = <dynamic>[];
  final deletes = <List<dynamic>>[];
  Object? rejectPut;

  @override
  int get length => box.length;
  @override
  Iterable<dynamic> get keys => box.keys;
  @override
  Iterable<dynamic> get values => box.values;
  @override
  dynamic get(dynamic key, {dynamic defaultValue}) {
    reads.add(key);
    return box.get(key, defaultValue: defaultValue);
  }
  @override
  Future<void> put(dynamic key, dynamic value) async {
    puts.add(key);
    if (key == rejectPut) throw StateError('fixture episode write rejected');
    await box.put(key, value);
  }
  @override
  Future<void> deleteAll(Iterable<dynamic> keys) async {
    final snapshot = keys.toList(growable: false);
    deletes.add(snapshot);
    await box.deleteAll(snapshot);
  }
}

final class _Account extends Fake implements AnimeWitcherAccountService {
  final opened = <String>[];

  @override
  Future<void> recordLastWatched({required MultimediaItem item}) async {
    opened.add(item.url);
  }
}

final class _VirtualBox extends Fake implements Box<dynamic> {
  final rows = <dynamic, dynamic>{};
  final reads = <dynamic>[];
  final puts = <dynamic>[];
  void Function(dynamic key)? beforeGet;

  @override
  int get length => rows.length;
  @override
  Iterable<dynamic> get keys => rows.keys;
  @override
  Iterable<dynamic> get values => rows.values;
  @override
  dynamic get(dynamic key, {dynamic defaultValue}) {
    reads.add(key);
    beforeGet?.call(key);
    return rows.containsKey(key) ? rows[key] : defaultValue;
  }
  @override
  Future<void> put(dynamic key, dynamic value) async {
    puts.add(key);
    rows[key] = value;
  }
  @override
  Future<void> deleteAll(Iterable<dynamic> keys) async {
    for (final key in keys) {
      rows.remove(key);
    }
  }
}

final class _ObservedTitle extends MultimediaItem {
  _ObservedTitle(this.onTitle) : super(
    title: 'Fixture title 0', url: _url(0), posterUrl: '',
    contentType: MultimediaContentType.anime,
    provider: 'AnimeWitcher',
  );
  final void Function() onTitle;
  @override
  String get title {
    onTitle();
    return super.title;
  }
}

final class _NonstandardRow extends MapBase<String, dynamic> {
  _NonstandardRow(this.delegate, {this.rejectCopy = false});
  final Map<String, dynamic> delegate;
  final bool rejectCopy;
  int copyVisits = 0;
  @override
  dynamic operator [](Object? key) => delegate[key];
  @override
  void operator []=(String key, dynamic value) => delegate[key] = value;
  @override
  Iterable<String> get keys {
    if (rejectCopy) throw StateError('fixture copy rejected');
    copyVisits++;
    return delegate.keys;
  }
  @override
  void forEach(void Function(String key, dynamic value) action) {
    if (rejectCopy) throw StateError('fixture copy rejected');
    copyVisits++;
    delegate.forEach(action);
  }
  @override
  dynamic remove(Object? key) => delegate.remove(key);
  @override
  void clear() => delegate.clear();
}

final class _MatchingEpisodeToken {
  _MatchingEpisodeToken(this.expected, this.onCompare);
  final String expected;
  final void Function() onCompare;

  @override
  bool operator ==(Object other) {
    onCompare();
    return other == expected;
  }

  @override
  int get hashCode => expected.hashCode;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('real typed history rows retain exact episode-open progress and account marks over 480 opens', () async {
    final directory = await Directory.systemTemp.createTemp('aw-history-open-snapshot-');
    Hive.init(directory.path);
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    var history = await Hive.openBox<dynamic>(StorageService.kHistoryBox);
    final resume = await Hive.openBox<dynamic>(StorageService.kContinueWatchingBox);
    final storage = StorageService()
      ..debugBindHistoryBoxes(history: history, continueWatching: resume);
    await history.put('unrelated-scalar', 'keep');
    await resume.put('unrelated-resume', {'url': 'unrelated', 'position': 9});
    final resumeBefore = jsonEncode(resume.toMap());
    await _seedWriterRows(storage);
    await history.close();
    history = await Hive.openBox<dynamic>(StorageService.kHistoryBox);
    storage.debugBindHistoryBoxes(history: history, continueWatching: resume);
    // Hive's reopened dynamic map is a legitimate old defensive-copy path.
    expect(history.get(_url(0)), isA<Map>());
    expect(history.get(_url(0)), isNot(isA<Map<String, dynamic>>()));
    await storage.recordHistoryOpen(
      _item(0), lastEpisodeUrl: _episodeUrl(0, 1), season: 1, episode: 1,
    );
    expect(history.get(_url(0)), containsPair('position', _position(0, 1)));
    expect(history.get(_url(0)), containsPair('lastStreamUrl', _streamUrl(0, 1)));
    expect(history.get(_url(0)), containsPair(_uid, _owner(0, _episodes)));

    // Populate the exact ordinary typed rows through the actual production
    // writer. The measured workload is reopening previously watched episodes
    // in the running app, rather than pretending every cold read is typed.
    await _seedWriterRows(storage);
    final probe = _ProbeBox(history);
    storage.debugBindHistoryBoxes(history: probe, continueWatching: resume);
    final account = _Account();
    final repository = HistoryRepository(storage, account);
    final expectedReads = <String>[];
    final expectedPuts = <String>[];
    final expectedOpened = <String>[];
    final logicalTimestamps = <String, int>{};
    final plainTypedMaps = {
      <String, dynamic>{}.runtimeType,
      <String, Object?>{}.runtimeType,
      <String, Object>{}.runtimeType,
    };
    var step = 0;
    var previousFieldReferences = 0;

    debugPrintSynchronously('C53_HISTORY_OPEN_TRACE_BEGIN');
    for (var round = 0; round < _rounds; round++) {
      for (var title = 0; title < _titles; title++) {
        for (var episode = 1; episode <= _episodes; episode++) {
          final mainKey = _url(title);
          final episodeKey = _episodeKey(title, episode);
          final previousMain = history.get(mainKey) as Map<String, dynamic>;
          final previousEpisode = history.get(episodeKey) as Map<String, dynamic>;
          expect(plainTypedMaps, contains(previousMain.runtimeType));
          expect(plainTypedMaps, contains(previousEpisode.runtimeType));
          expect(previousMain, hasLength(25));
          expect(previousEpisode, hasLength(25));
          previousFieldReferences += previousMain.length + previousEpisode.length;
          final mainSnapshot = jsonEncode(previousMain);
          final episodeSnapshot = jsonEncode(previousEpisode);
          final caption = _openedTitle(round, title, episode);
          final before = DateTime.now().millisecondsSinceEpoch;
          await repository.recordOpened(
            _item(title),
            lastEpisodeUrl: _episodeUrl(title, episode),
            season: title % 3 + 1,
            episode: episode,
            episodeTitle: caption,
            episodeServerName: 'fixture-server',
            episodeServerNumber: '2',
            episodePosterUrl: 'https://example.invalid/episode/$title/$episode.jpg',
          );
          final after = DateTime.now().millisecondsSinceEpoch;
          final row = history.get(mainKey) as Map<String, dynamic>;
          final timestamp = row['timestamp'] as int;
          expect(timestamp, inInclusiveRange(before, after));
          expect(row, _expectedRow(title, episode, timestamp, caption,
            owner: _owner(title, _episodes),
            syncedAt: _ownerStamp(title, _episodes),
          ));
          expect(history.get(episodeKey), same(row));
          expect(jsonEncode(previousMain), mainSnapshot);
          expect(jsonEncode(previousEpisode), episodeSnapshot);
          expectedReads.addAll([mainKey, episodeKey, mainKey]);
          expectedPuts.addAll([mainKey, episodeKey]);
          expectedOpened.add(mainKey);
          logicalTimestamps[mainKey] = ++step;
          logicalTimestamps[episodeKey] = step;
        }
      }
    }
    debugPrintSynchronously('C53_HISTORY_OPEN_TRACE_END');
    expect(step, _opens);
    expect(probe.reads, expectedReads);
    expect(probe.puts, expectedPuts);
    expect(probe.deletes, isEmpty);
    expect(account.opened, expectedOpened);
    expect(history.get('unrelated-scalar'), 'keep');
    expect(jsonEncode(resume.toMap()), resumeBefore);
    expect(previousFieldReferences, _opens * 2 * 25);
    final projected = repository.getWatchHistory();
    expect(projected, hasLength(_titles));
    for (var i = 1; i < projected.length; i++) {
      expect(projected[i - 1].timestamp, greaterThanOrEqualTo(projected[i].timestamp));
    }
    final byUrl = {for (final row in projected) row.item.url: row};
    for (var title = 0; title < _titles; title++) {
      final row = byUrl[_url(title)]!;
      expect(row.position, _position(title, _episodes));
      expect(row.duration, _duration(title, _episodes));
      expect(row.lastStreamUrl, _streamUrl(title, _episodes));
      expect(row.lastEpisodeUrl, _episodeUrl(title, _episodes));
      expect(row.episodeTitle, _openedTitle(_rounds - 1, title, _episodes));
      expect(row.timestamp, (history.get(_url(title)) as Map)['timestamp']);
    }

    // Compare all persisted fields across the paired runs. Only the freshly
    // generated wall-clock timestamp is normalized to its verified open
    // ordinal: it was already checked for every actual write above.
    final normalizedWire = jsonEncode([
      for (final entry in history.toMap().entries)
        [
          entry.key,
          if (logicalTimestamps.containsKey(entry.key))
            {...(entry.value as Map<String, dynamic>),
              'timestamp': logicalTimestamps[entry.key]}
          else
            entry.value,
        ],
    ]);
    final actualWire = jsonEncode(history.toMap());
    debugPrintSynchronously('C53_HISTORY_OPEN_WIRE opens=$step '
        'maps=${_opens * 2} fields=$previousFieldReferences '
        'reads=${probe.reads.length} puts=${probe.puts.length} '
        'accountOpens=${account.opened.length} '
        'normalizedSha=${sha256.convert(utf8.encode(normalizedWire))}');
    await history.close();
    history = await Hive.openBox<dynamic>(StorageService.kHistoryBox);
    expect(jsonEncode(history.toMap()), actualWire);
    expect(jsonEncode(resume.toMap()), resumeBefore);

    // A failed episode put still leaves the accepted first write and the
    // previously published history snapshot unchanged, as in the old path.
    final failureProbe = _ProbeBox(history);
    storage.debugBindHistoryBoxes(history: failureProbe, continueWatching: resume);
    final held = repository.getWatchHistory();
    final epKey = _episodeKey(0, 1);
    final previousEpisode = jsonEncode(history.get(epKey));
    failureProbe.rejectPut = epKey;
    await expectLater(repository.recordOpened(
      _item(0), lastEpisodeUrl: _episodeUrl(0, 1), season: 1, episode: 1,
      episodeTitle: 'Failed second write',
    ), throwsStateError);
    expect(failureProbe.puts, [_url(0), epKey]);
    expect(history.get(_url(0)), containsPair('episodeTitle', 'Failed second write'));
    expect(jsonEncode(history.get(epKey)), previousEpisode);
    expect(repository.getWatchHistory(), same(held));
    expect(account.opened, expectedOpened);
  });

  test('history open captures main progress before a reentrant episode lookup', () async {
    final history = _VirtualBox();
    final storage = StorageService()
      ..debugBindHistoryBoxes(history: history, continueWatching: _VirtualBox());
    final main = _url(0);
    final episode = _episodeUrl(0, 1);
    final epKey = _episodeKey(0, 1);
    Map<String, dynamic> prior(String knownEpisode) => {
      'url': main, 'position': 15, 'duration': 100,
      'lastStreamUrl': 'https://example.invalid/old-stream',
      'lastEpisodeUrl': knownEpisode, _uid: 'before-owner', _syncedAt: 7,
    };

    for (final matches in [true, false]) {
      final previous = prior(matches ? episode : _episodeUrl(0, 2));
      history.rows
        ..clear()
        ..[main] = previous;
      history.reads.clear();
      history.puts.clear();
      history.beforeGet = (key) {
        if (key != epKey) return;
        previous['position'] = 999;
        previous['duration'] = 999;
        previous['lastStreamUrl'] = 'https://example.invalid/new-stream';
        previous['lastEpisodeUrl'] = matches ? _episodeUrl(0, 2) : episode;
        previous[_uid] = 'after-owner';
        previous[_syncedAt] = 9;
      };
      final before = DateTime.now().millisecondsSinceEpoch;
      await storage.recordHistoryOpen(_item(0), lastEpisodeUrl: episode, season: 1, episode: 1);
      final after = DateTime.now().millisecondsSinceEpoch;
      final row = history.rows[main] as Map;
      expect(row['position'], matches ? 15 : 0);
      expect(row['duration'], matches ? 100 : 0);
      expect(row['lastStreamUrl'], matches ? 'https://example.invalid/old-stream' : null);
      expect(row['lastEpisodeUrl'], episode);
      expect(previous['position'], 999);
      // Owner still comes from saveProgress's *later* live previous-row
      // lookup, not from the earlier opening/resume snapshot.
      expect(row[_uid], 'after-owner');
      expect(row[_syncedAt], 9);
      expect(row['timestamp'], inInclusiveRange(before, after));
      expect(history.reads, [main, epKey, main]);
      expect(history.puts, [main, epKey]);
      expect(history.rows[epKey], same(row));
    }

    // Equality of the captured old episode token may also run caller code.
    // The selected position must still be the pre-comparison shallow value.
    history.beforeGet = null;
    final previous = prior(episode);
    var comparisons = 0;
    previous['lastEpisodeUrl'] = _MatchingEpisodeToken(episode, () {
      comparisons++;
      previous['position'] = 777;
      previous[_uid] = 'comparison-owner';
    });
    history.rows
      ..clear()
      ..[main] = previous;
    await storage.recordHistoryOpen(_item(0), lastEpisodeUrl: episode);
    expect(comparisons, 1);
    expect(previous['position'], 777);
    expect(history.rows[main], containsPair('position', 15));
    expect(history.rows[main], containsPair(_uid, 'comparison-owner'));
  });

  test('history open defers casts until the selected source and keeps original map validation', () async {
    final history = _VirtualBox();
    final storage = StorageService()
      ..debugBindHistoryBoxes(history: history, continueWatching: _VirtualBox());
    final main = _url(0);
    final episode = _episodeUrl(0, 1);
    final epKey = _episodeKey(0, 1);
    Map<String, dynamic> validMain() => {
      'url': main, 'lastEpisodeUrl': episode,
      'position': 40, 'duration': 400, 'lastStreamUrl': 'main-stream',
      _uid: 'owner', _syncedAt: 8,
    };
    Map<String, dynamic> validEpisode() => {
      'url': main, 'position': 7, 'duration': 70, 'lastStreamUrl': 'episode-stream',
    };
    Future<void> open() => storage.recordHistoryOpen(_item(0), lastEpisodeUrl: episode, season: 1, episode: 1);
    void seed(Object? mainRow, Object? episodeRow) {
      history.rows
        ..clear()
        ..[main] = mainRow
        ..[epKey] = episodeRow;
      history.reads.clear();
      history.puts.clear();
    }
    seed(validMain()
      ..['position'] = 'bad'
      ..['duration'] = true
      ..['lastStreamUrl'] = 123,
      validEpisode());
    await open();
    expect(history.rows[main], containsPair('position', 7));
    expect(history.rows[main], containsPair('duration', 70));
    expect(history.rows[main], containsPair('lastStreamUrl', 'episode-stream'));
    seed(validMain()
      ..['lastEpisodeUrl'] = _episodeUrl(0, 2)
      ..['position'] = 'bad'
      ..['duration'] = true,
      null);
    await open();
    expect(history.rows[main], containsPair('position', 0));
    expect(history.rows[main], containsPair('duration', 0));

    var titleReads = 0;
    Future<void> observedOpen() => storage.recordHistoryOpen(
      _ObservedTitle(() => titleReads++), lastEpisodeUrl: episode,
    );
    seed(validMain(), validEpisode()..['position'] = 'bad');
    await expectLater(observedOpen(), throwsA(isA<TypeError>()));
    expect(history.reads, [main, epKey]);
    expect(history.puts, isEmpty);
    expect(titleReads, 0);
    seed(_NonstandardRow(validMain(), rejectCopy: true), validEpisode());
    await expectLater(observedOpen(), throwsStateError);
    expect(history.reads, [main]);
    expect(history.puts, isEmpty);
    expect(titleReads, 0);
    // Even a nonselected main row is still required to be string-keyed.
    seed(<dynamic, dynamic>{1: 'invalid extra field', ...validMain()}, validEpisode());
    await expectLater(observedOpen(), throwsA(isA<TypeError>()));
    expect(history.reads, [main]);
    expect(history.puts, isEmpty);
    expect(titleReads, 0);
    seed(validMain(), <dynamic, dynamic>{1: 'invalid extra field', ...validEpisode()});
    await expectLater(observedOpen(), throwsA(isA<TypeError>()));
    expect(history.reads, [main, epKey]);
    expect(history.puts, isEmpty);
    expect(titleReads, 0);

    final custom = _NonstandardRow(validEpisode());
    seed(validMain(), custom);
    await open();
    expect(custom.copyVisits, greaterThan(0));
    expect(history.rows[main], containsPair('position', 7));
    final rejected = _NonstandardRow(validEpisode(), rejectCopy: true);
    seed(validMain(), rejected);
    await expectLater(observedOpen(), throwsStateError);
    expect(history.reads, [main, epKey]);
    expect(history.puts, isEmpty);
    expect(titleReads, 0);

    // Snapshot conversion must still normalize custom equality into ordinary
    // string-key equality, not accidentally consult the original lookup.
    final customEquality = LinkedHashMap<String, dynamic>(
      equals: (a, b) => a.toLowerCase() == b.toLowerCase(),
      hashCode: (key) => key.toLowerCase().hashCode,
    )..['POSITION'] = 99
     ..['duration'] = 70;
    expect(customEquality['position'], 99);
    seed(validMain(), customEquality);
    await open();
    expect(history.rows[main], containsPair('position', 0));
    expect(history.rows[main], containsPair('duration', 70));
    final identity = Map<String, dynamic>.identity();
    identity[String.fromCharCodes('position'.codeUnits)] = 12;
    identity[String.fromCharCodes('duration'.codeUnits)] = 120;
    seed(validMain(), identity);
    await open();
    expect(history.rows[main], containsPair('position', 12));
    expect(history.rows[main], containsPair('duration', 120));

    // Null and scalar legacy values keep the zero defaults. No episode
    // lookup may be introduced for a null/empty episode URL.
    seed('legacy scalar', 'legacy scalar');
    await open();
    expect(history.rows[main], containsPair('position', 0));
    expect(history.rows[main], containsPair('duration', 0));
    seed(validMain(), validEpisode());
    await storage.recordHistoryOpen(_item(0));
    expect(history.reads, [main, main]);
    expect(history.puts, [main]);
    expect(history.rows[main], containsPair('position', 40));
    expect(history.rows[main], containsPair('lastStreamUrl', 'main-stream'));
    seed(validMain(), validEpisode());
    await storage.recordHistoryOpen(_item(0), lastEpisodeUrl: '');
    expect(history.reads, [main, main]);
    // Existing saveProgress semantics still write the literal EP_ key for
    // an anime with a non-null (even empty) episode string.
    expect(history.puts, [main, 'EP_']);
    expect(history.rows[main], containsPair('position', 40));
  });

  test('history save captures raw sync fields before reentrant item getters and honors explicit overrides', () async {
    final history = _VirtualBox();
    final storage = StorageService()
      ..debugBindHistoryBoxes(history: history, continueWatching: _VirtualBox());
    final main = _url(0);
    final episode = _episodeUrl(0, 1);
    final episodeKey = _episodeKey(0, 1);

    // Sync fields historically were copied shallowly, not cast. Deliberately
    // unusual values let the test check reference preservation (and lack of
    // new coercion), not just equal normal strings or integers.
    for (final (uid, at) in <(String?, int?)>[
      (null, null), ('explicit-owner', null), (null, 22), ('explicit-owner', 22),
    ]) {
      final beforeOwner = <String>['original owner'];
      final beforeAt = <String, int>{'original stamp': 17};
      final prior = <String, dynamic>{
        'url': main, 'position': 100, 'duration': 500,
        _uid: beforeOwner, _syncedAt: beforeAt,
      };
      history.rows
        ..clear()
        ..[main] = prior;
      history.reads.clear();
      history.puts.clear();
      var titleReads = 0;
      final item = _ObservedTitle(() {
        titleReads++;
        prior[_uid] = 'reentrant-owner';
        prior[_syncedAt] = 999;
        // The old copy was shallow: mutations of the *referenced objects*
        // remain visible, but replacing their row fields does not.
        beforeOwner.add('edited object');
        beforeAt['edited stamp'] = 18;
      });
      await storage.saveProgress(item, 300, 800,
        lastEpisodeUrl: episode, season: 1, episode: 1, timestamp: 1234,
        syncedAccountUid: uid, syncedAt: at,
      );
      final row = history.rows[main] as Map;
      if (uid == null) {
        expect(row[_uid], same(beforeOwner));
        expect(row[_uid], ['original owner', 'edited object']);
      } else {
        expect(row[_uid], uid);
      }
      if (at == null) {
        expect(row[_syncedAt], same(beforeAt));
        expect(row[_syncedAt], {'original stamp': 17, 'edited stamp': 18});
      } else {
        expect(row[_syncedAt], at);
      }
      expect(titleReads, 1);
      expect(prior[_uid], 'reentrant-owner');
      expect(prior[_syncedAt], 999);
      expect(row['position'], 300);
      expect(row['duration'], 800);
      expect(row['timestamp'], 1234);
      expect(history.reads, [main]);
      expect(history.puts, [main, episodeKey]);
      expect(history.rows[episodeKey], same(row));
    }

    // A present-but-null field in a normal map is still absent from the
    // written row. A subsequent getter cannot introduce a new owner.
    final emptyPrior = <String, dynamic>{'url': main, _uid: null, _syncedAt: null};
    history.rows
      ..clear()
      ..[main] = emptyPrior;
    await storage.saveProgress(_ObservedTitle(() {
      emptyPrior[_uid] = 'late owner';
      emptyPrior[_syncedAt] = 88;
    }), 1, 2, timestamp: 3);
    expect((history.rows[main] as Map).containsKey(_uid), isFalse);
    expect((history.rows[main] as Map).containsKey(_syncedAt), isFalse);
  });

  test('history save retains original dynamic, custom and legacy snapshot behavior', () async {
    final history = _VirtualBox();
    final storage = StorageService()
      ..debugBindHistoryBoxes(history: history, continueWatching: _VirtualBox());
    final main = _url(0);
    final episode = _episodeUrl(0, 1);
    final episodeKey = _episodeKey(0, 1);

    void seed(Object? raw) {
      history.rows
        ..clear()
        ..[main] = raw;
      history.reads.clear();
      history.puts.clear();
    }

    final dynamicRow = <dynamic, dynamic>{
      7: 'allowed by the old dynamic-key snapshot', 'url': main,
      _uid: 'dynamic owner', _syncedAt: 7,
    };
    seed(dynamicRow);
    await storage.saveProgress(_ObservedTitle(() {
      dynamicRow[_uid] = 'replaced';
      dynamicRow[_syncedAt] = 999;
    }), 9, 10, timestamp: 11);
    expect(history.rows[main], containsPair(_uid, 'dynamic owner'));
    expect(history.rows[main], containsPair(_syncedAt, 7));
    expect((history.rows[main] as Map).containsKey(7), isFalse);
    expect(history.reads, [main]);
    expect(history.puts, [main]);

    final custom = _NonstandardRow(<String, dynamic>{
      'url': main, _uid: 'custom owner', _syncedAt: 12,
    });
    seed(custom);
    await storage.saveProgress(_ObservedTitle(() {
      custom[_uid] = 'replaced';
      custom[_syncedAt] = 999;
    }), 1, 2, timestamp: 3);
    expect(custom.copyVisits, greaterThan(0));
    expect(history.rows[main], containsPair(_uid, 'custom owner'));
    expect(history.rows[main], containsPair(_syncedAt, 12));

    // The old Map.from still runs and may fail even when neither prior sync
    // field would be selected because both replacement arguments are given.
    final rejecting = _NonstandardRow(<String, dynamic>{'url': main}, rejectCopy: true);
    seed(rejecting);
    var titleReads = 0;
    await expectLater(storage.saveProgress(_ObservedTitle(() => titleReads++),
      1, 2, timestamp: 3, syncedAccountUid: 'explicit', syncedAt: 4,
    ), throwsStateError);
    expect(titleReads, 0);
    expect(history.reads, [main]);
    expect(history.puts, isEmpty);
    expect(history.rows[main], same(rejecting));

    final customEquality = LinkedHashMap<String, dynamic>(
      equals: (a, b) => a.toLowerCase() == b.toLowerCase(),
      hashCode: (key) => key.toLowerCase().hashCode,
    )..[_uid.toUpperCase()] = 'case-only owner'
     ..[_syncedAt] = 19;
    expect(customEquality[_uid], 'case-only owner');
    seed(customEquality);
    await storage.saveProgress(_item(0), 1, 2, timestamp: 3);
    expect((history.rows[main] as Map).containsKey(_uid), isFalse);
    expect(history.rows[main], containsPair(_syncedAt, 19));

    final identity = Map<String, dynamic>.identity();
    identity[String.fromCharCodes(_uid.codeUnits)] = 'identity owner';
    identity[String.fromCharCodes(_syncedAt.codeUnits)] = 20;
    seed(identity);
    await storage.saveProgress(_item(0), 1, 2, timestamp: 3);
    expect(history.rows[main], containsPair(_uid, 'identity owner'));
    expect(history.rows[main], containsPair(_syncedAt, 20));

    // A missing/nonmap canonical row must still consult the latest legacy
    // main alias and copy it at the original selection point. The later
    // cleanup removes those aliases, not unrelated or episode history.
    final older = <String, dynamic>{
      'url': '$main?older=1', 'timestamp': 10, _uid: 'older', _syncedAt: 1,
    };
    final newer = <String, dynamic>{
      'url': '$main?newer=1', 'timestamp': 20, _uid: 'newer', _syncedAt: 2,
    };
    final unrelated = <String, dynamic>{'url': _url(1), 'timestamp': 99};
    final otherEpisode = <String, dynamic>{
      'url': main, 'timestamp': 9999, _uid: 'episode is not a main alias',
    };
    seed('legacy scalar');
    history.rows.addAll({
      'legacy-old': older, 'legacy-new': newer, 'unrelated': unrelated,
      _episodeKey(0, 2): otherEpisode,
    });
    await storage.saveProgress(_ObservedTitle(() {
      newer[_uid] = 'late legacy owner';
      newer[_syncedAt] = 999;
    }), 15, 30, lastEpisodeUrl: episode, timestamp: 40);
    final row = history.rows[main] as Map;
    expect(row[_uid], 'newer');
    expect(row[_syncedAt], 2);
    expect(row['position'], 15);
    expect(row['duration'], 30);
    expect(history.rows.containsKey('legacy-old'), isFalse);
    expect(history.rows.containsKey('legacy-new'), isFalse);
    expect(history.rows['unrelated'], same(unrelated));
    expect(history.rows[_episodeKey(0, 2)], same(otherEpisode));
    expect(history.rows[episodeKey], same(row));
    expect(history.reads, [main]);
    expect(history.puts, [main, episodeKey]);
  });
}
