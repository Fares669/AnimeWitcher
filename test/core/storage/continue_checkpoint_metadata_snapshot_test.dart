import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

const _url = 'https://fixture.invalid/anime/checkpoint';
const _ep = 'https://fixture.invalid/episode/1';
const _epKey = 'EP_$_ep';
const _uidKey = 'animeWitcherSyncedUid';
const _atKey = 'animeWitcherSyncedAt';
const _owner = 'fixture-owner-a';
const _duration = 600000;
const _saves = 240;

MultimediaItem _item() => MultimediaItem(
  title: 'Fixture title',
  url: _url,
  posterUrl: 'https://artwork.invalid/poster.jpg',
  bannerUrl: 'https://artwork.invalid/banner.jpg',
  description: 'Fixture story',
  contentType: MultimediaContentType.anime,
  catalogType: 'مسلسل',
  year: 2026,
  isDubbed: true,
  provider: 'AnimeWitcher',
  tmdbId: 11,
  imdbId: 'fixture-id',
);

Future<void> _checkpoint(
  StorageService storage,
  MultimediaItem item,
  int position,
  int timestamp, {
  String? owner,
  int? syncedAt,
}) => storage.saveContinueWatchingProgress(
  item,
  position,
  _duration,
  lastStreamUrl: 'https://fixture.invalid/stream',
  lastEpisodeUrl: _ep,
  season: 1,
  episode: 1,
  episodeTitle: 'Fixture episode',
  episodeServerName: 'fixture-server',
  episodeServerNumber: '2',
  episodePosterUrl: 'https://artwork.invalid/episode.jpg',
  timestamp: timestamp,
  syncedAccountUid: owner,
  syncedAt: syncedAt,
);

Map<String, dynamic> _expected(int position, int timestamp, Object? owner, Object? at) => {
  'title': 'Fixture title',
  'url': _url,
  'posterUrl': 'https://artwork.invalid/poster.jpg',
  'bannerUrl': 'https://artwork.invalid/banner.jpg',
  'description': 'Fixture story',
  'contentType': 'anime',
  'catalogType': 'مسلسل',
  'year': 2026,
  'isDubbed': true,
  'provider': 'AnimeWitcher',
  'tmdbId': 11,
  'imdbId': 'fixture-id',
  'position': position,
  'duration': _duration,
  'progress': ((position / _duration) * 100).round().clamp(0, 100),
  'lastStreamUrl': 'https://fixture.invalid/stream',
  'lastEpisodeUrl': _ep,
  'season': 1,
  'episode': 1,
  'episodeTitle': 'Fixture episode',
  'episodeServerName': 'fixture-server',
  'episodeServerNumber': '2',
  'episodePosterUrl': 'https://artwork.invalid/episode.jpg',
  'timestamp': timestamp,
  if (owner != null) _uidKey: owner,
  if (at != null) _atKey: at,
};

final class _ProbeBox extends Fake implements Box<dynamic> {
  _ProbeBox(this.box);
  final Box<dynamic> box;
  final reads = <dynamic>[];
  final puts = <dynamic>[];
  bool rejectEpisode = false;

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
    if (rejectEpisode && key == _epKey) throw StateError('fixture second put rejected');
    await box.put(key, value);
  }
}

final class _VirtualBox extends Fake implements Box<dynamic> {
  final rows = <dynamic, dynamic>{};
  final puts = <dynamic>[];
  @override
  dynamic get(dynamic key, {dynamic defaultValue}) => rows.containsKey(key) ? rows[key] : defaultValue;
  @override
  Future<void> put(dynamic key, dynamic value) async {
    puts.add(key);
    rows[key] = value;
  }
}

final class _ReentrantTitle extends MultimediaItem {
  _ReentrantTitle(this.onTitle) : super(
    title: 'Fixture title',
    url: _url,
    posterUrl: 'https://artwork.invalid/poster.jpg',
    bannerUrl: 'https://artwork.invalid/banner.jpg',
    description: 'Fixture story',
    contentType: MultimediaContentType.anime,
    catalogType: 'مسلسل',
    year: 2026,
    isDubbed: true,
    provider: 'AnimeWitcher',
    tmdbId: 11,
    imdbId: 'fixture-id',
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
    if (rejectCopy) throw StateError('fixture map copy rejected');
    copyVisits++;
    return delegate.keys;
  }
  @override
  void forEach(void Function(String key, dynamic value) action) {
    if (rejectCopy) throw StateError('fixture map copy rejected');
    copyVisits++;
    delegate.forEach(action);
  }
  @override
  dynamic remove(Object? key) => delegate.remove(key);
  @override
  void clear() => delegate.clear();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('reopened real Hive checkpoints retain only the prior sync metadata, with the same writes', () async {
    final directory = await Directory.systemTemp.createTemp('aw-checkpoint-metadata-');
    Hive.init(directory.path);
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    final history = await Hive.openBox<dynamic>(StorageService.kHistoryBox);
    var resume = await Hive.openBox<dynamic>(StorageService.kContinueWatchingBox);
    final storage = StorageService()..debugBindHistoryBoxes(history: history, continueWatching: resume);
    final item = _item();
    await history.put('unrelated-history', {'title': 'History fixture', 'url': 'unrelated-history'});
    final historyBefore = history.toMap();
    await _checkpoint(storage, item, 0, 1, owner: _owner, syncedAt: 9);
    expect(resume.get(_url), _expected(0, 1, _owner, 9));
    await resume.close();
    resume = await Hive.openBox<dynamic>(StorageService.kContinueWatchingBox);
    final probe = _ProbeBox(resume);
    storage.debugBindHistoryBoxes(history: history, continueWatching: probe);
    final reopenedRow = resume.get(_url);
    expect(reopenedRow, isA<Map>());
    expect(reopenedRow, isNot(isA<Map<String, dynamic>>()));
    expect((reopenedRow as Map).length, 26);

    // CONTINUE_CHECKPOINT_METADATA_TRACE_BEGIN
    for (var i = 1; i <= _saves; i++) {
      final before = resume.get(_url) as Map;
      final beforeWire = jsonEncode(before);
      final position = i * 2000;
      final timestamp = i + 1;
      await _checkpoint(storage, item, position, timestamp);
      final current = resume.get(_url);
      expect(current, isA<Map<String, dynamic>>());
      expect(current.runtimeType, <String, dynamic>{}.runtimeType);
      expect(current, _expected(position, timestamp, _owner, 9));
      expect(resume.get(_epKey), same(current));
      expect(jsonEncode(before), beforeWire, reason: 'the old map was not changed');
    }
    // CONTINUE_CHECKPOINT_METADATA_TRACE_END

    expect(probe.reads, List.filled(_saves, _url));
    expect(probe.puts, [for (var i = 0; i < _saves; i++) ...[_url, _epKey]]);
    expect(history.toMap(), historyBefore);
    final finalRow = _expected(_saves * 2000, _saves + 1, _owner, 9);
    final persisted = jsonEncode(resume.toMap());
    expect(jsonDecode(persisted), {_url: finalRow, _epKey: finalRow});
    debugPrint('CONTINUE_CHECKPOINT_METADATA_WIRE reads=${probe.reads.length} '
        'puts=${probe.puts.length} rowFields=${finalRow.length} '
        'sha=${sha256.convert(utf8.encode(persisted))}');

    // An unchanged synchronized import must still preserve the published
    // snapshot and issue neither the main nor the episode write.
    await _checkpoint(storage, item, 200000, 777, owner: 'owner-b', syncedAt: 777);
    final held = storage.getContinueWatching();
    final writesBeforeNoop = probe.puts.length;
    await _checkpoint(storage, item, 200000, 777, owner: 'owner-b', syncedAt: 777);
    expect(probe.puts, hasLength(writesBeforeNoop));
    expect(storage.getContinueWatching(), same(held));

    // User model getters can re-enter application code. The metadata used
    // for this checkpoint must be captured before any such getter mutates it.
    final oldRaw = resume.get(_url) as Map<String, dynamic>;
    var titleReads = 0;
    final reentrant = _ReentrantTitle(() {
      titleReads++;
      oldRaw[_uidKey] = 'mutated-after-snapshot';
      oldRaw[_atKey] = -1;
    });
    await _checkpoint(storage, reentrant, 201000, 778);
    expect(titleReads, 1);
    expect(oldRaw[_uidKey], 'mutated-after-snapshot');
    expect(resume.get(_url), _expected(201000, 778, 'owner-b', 777));
    expect(held.single[_uidKey], 'owner-b');
    expect(held.single[_atKey], 777);
    expect(held.single['position'], 200000);

    // Explicit empty/zero metadata is different from null (inherit).
    await _checkpoint(storage, item, 202000, 779, owner: '', syncedAt: 0);
    await _checkpoint(storage, item, 203000, 780);
    expect(resume.get(_url), _expected(203000, 780, '', 0));
    final malformedMetadata = Map<String, dynamic>.from(resume.get(_url) as Map)
      ..[_uidKey] = null
      ..[_atKey] = 'legacy-timestamp';
    await resume.put(_url, malformedMetadata);
    await _checkpoint(storage, item, 204000, 781);
    expect(resume.get(_url), _expected(204000, 781, null, 'legacy-timestamp'));

    final beforeFailure = storage.getContinueWatching();
    final episodeBeforeFailure = resume.get(_epKey);
    probe.rejectEpisode = true;
    await expectLater(_checkpoint(storage, item, 205000, 782, owner: 'owner-c', syncedAt: 4),
        throwsStateError);
    expect(resume.get(_url), _expected(205000, 782, 'owner-c', 4));
    expect(resume.get(_epKey), same(episodeBeforeFailure));
    expect(storage.debugOwnedHistorySnapshotRows.continueWatching, 0);
    expect(beforeFailure.single['position'], 204000);
    expect(storage.getContinueWatching().single['position'], 205000);
    expect(history.toMap(), historyBefore);

    await resume.close();
    resume = await Hive.openBox<dynamic>(StorageService.kContinueWatchingBox);
    expect(resume.get(_url), _expected(205000, 782, 'owner-c', 4));
    expect(resume.get(_epKey), _expected(204000, 781, null, 'legacy-timestamp'));
  });

  test('custom and legacy prior maps keep their original defensive copy behavior', () async {
    final resume = _VirtualBox();
    final storage = StorageService()..debugBindHistoryBoxes(history: _VirtualBox(), continueWatching: resume);
    final item = _item();

    final custom = _NonstandardRow({_uidKey: 'custom-owner', _atKey: 7});
    resume.rows[_url] = custom;
    await _checkpoint(storage, item, 1, 1);
    expect(custom.copyVisits, greaterThan(0));
    expect(resume.rows[_url], _expected(1, 1, 'custom-owner', 7));

    // The original ordinary map copy converts custom equality into normal
    // string-key equality. A direct lookup on such a map would change data.
    final customEquality = LinkedHashMap<String, dynamic>(
      equals: (a, b) => a.toLowerCase() == b.toLowerCase(),
      hashCode: (key) => key.toLowerCase().hashCode,
    )..[_uidKey.toUpperCase()] = 'must-not-inherit'
     ..[_atKey] = 8;
    expect(customEquality[_uidKey], 'must-not-inherit');
    resume.rows[_url] = customEquality;
    await _checkpoint(storage, item, 2, 2);
    expect(resume.rows[_url], _expected(2, 2, null, 8));

    final identity = Map<String, dynamic>.identity();
    identity[String.fromCharCodes(_uidKey.codeUnits)] = 'identity-owner';
    identity[String.fromCharCodes(_atKey.codeUnits)] = 9;
    resume.rows[_url] = identity;
    await _checkpoint(storage, item, 3, 3);
    expect(resume.rows[_url], _expected(3, 3, 'identity-owner', 9));

    resume.rows[_url] = <dynamic, dynamic>{1: 'ignored legacy key', _uidKey: 31, _atKey: 'legacy-value'};
    await _checkpoint(storage, item, 4, 4);
    expect(resume.rows[_url], _expected(4, 4, 31, 'legacy-value'));

    final rejected = _NonstandardRow({_uidKey: 'rejected-owner'}, rejectCopy: true);
    resume.rows[_url] = rejected;
    final writesBeforeFailure = resume.puts.length;
    var getterCalls = 0;
    await expectLater(_checkpoint(storage, _ReentrantTitle(() => getterCalls++), 5, 5),
        throwsStateError);
    expect(getterCalls, 0, reason: 'copy failure must precede item field reads');
    expect(resume.puts, hasLength(writesBeforeFailure));
    expect(resume.rows[_url], same(rejected));

    resume.rows[_url] = 'not a stored map';
    await _checkpoint(storage, item, 6, 6);
    expect(resume.rows[_url], _expected(6, 6, null, null));
  });
}
