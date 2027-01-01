import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

class _Account extends Fake implements AnimeWitcherAccountService {}

class _SnapshotStorage extends StorageService {
  _SnapshotStorage(this.rows);
  List<Map<String, dynamic>> rows;

  @override
  List<Map<String, dynamic>> getWatchHistory() => rows;
}

MultimediaItem _item(String url, [String? provider]) => MultimediaItem(
  title: 'Synthetic history',
  url: url,
  posterUrl: '',
  provider: provider,
);

Map<String, dynamic> _row(String url, String? provider, int position) => {
  'url': url,
  'provider': provider,
  'position': position,
  'duration': 300,
};

void main() {
  test('virtual watch-history snapshots keep exact object-identity reuse', () {
    const url = 'https://fixture.invalid/virtual';
    final raw = [_row(url, 'extension-A', 25)];
    final storage = _SnapshotStorage(raw);
    final repo = HistoryRepository(storage, _Account());
    final first = repo.getWatchHistory();
    expect(repo.getWatchHistory(), same(first));
    raw.single['position'] = 30;
    expect(repo.getWatchHistory(), same(first));
    expect(first.single.position, 25);
    storage.rows = List<Map<String, dynamic>>.of(raw);
    final changed = repo.getWatchHistory();
    expect(changed, isNot(same(first)));
    expect(changed.single.position, 30);
    storage.rows = raw;
    expect(repo.getWatchHistory(), isNot(same(changed)));
    expect(repo.getWatchHistory().single.position, 30);
    storage.rows = const <Map<String, dynamic>>[];
    final empty = repo.getWatchHistory();
    expect(empty, isEmpty);
    expect(repo.getWatchHistory(), same(empty));
  });

  test('uses exact URL, provider scope, and first row precedence', () {
    const url = 'https://example.test/series';
    final storage = _SnapshotStorage([
      _row(url, 'extension-A', 25),
      _row(url, 'AnimeWitcher', 20),
      _row(url, null, 19),
      _row(url, 'extension-A', 18),
      _row(url, 'extension-B', 17),
      _row('$url/', 'AnimeWitcher', 13),
    ]);
    final repo = HistoryRepository(storage, _Account());
    final first = repo.getWatchHistoryItem(_item(url, 'extension-A'));
    expect(first?.position, 25);
    expect(repo.getWatchHistoryItem(_item(url, ' extension-A ')), same(first));
    expect(repo.getWatchHistoryItem(_item(url, 'Extension-A')), isNull);
    expect(repo.getWatchHistoryItem(_item(url, 'extension-B'))?.position, 17);
    expect(repo.getWatchHistoryItem(_item(url, 'extension-C')), isNull);
    for (final provider in [
      null,
      '',
      'AnimeWitcher',
      'Local',
      'Remote',
      'com.fares669.animewitcher.native',
    ]) {
      expect(repo.getWatchHistoryItem(_item(url, provider))?.position, 20);
    }
    expect(repo.getWatchHistoryItem(_item('$url/'))?.position, 13);
    expect(repo.getWatchHistoryItem(_item('$url?query=1')), isNull);
    expect(repo.getWatchHistory().map((h) => h.position), [
      25,
      20,
      19,
      18,
      17,
      13,
    ]);

    storage.rows = [_row(url, 'extension-B', 33)];
    expect(repo.getWatchHistoryItem(_item(url, 'extension-A')), isNull);
    expect(repo.getWatchHistoryItem(_item(url, 'extension-B'))?.position, 33);
  });

  test(
    'rechecks the latest Hive snapshot after direct history writes',
    () async {
      final dir = await Directory.systemTemp.createTemp('aw-history-lookup-');
      addTearDown(() async {
        await Hive.close();
        await dir.delete(recursive: true);
      });
      Hive.init(dir.path);
      final storage = StorageService();
      await storage.initHistory();
      final repo = HistoryRepository(storage, _Account());
      final anime = _item('https://example.test/series');
      final another = _item('https://example.test/another');
      expect(repo.getWatchHistoryItem(anime), isNull);

      await storage.saveProgress(anime, 12, 100, timestamp: 100);
      await storage.saveProgress(another, 19, 100, timestamp: 101);
      final recorded = repo.getWatchHistoryItem(anime);
      expect(recorded?.position, 12);
      expect(repo.getWatchHistoryItem(anime), same(recorded));
      expect(repo.getWatchHistory().first.item.url, another.url);
      await storage.updateHistoryItemTimestampAndPosition(
        anime.url,
        null,
        102,
        42,
      );
      expect(repo.getWatchHistoryItem(anime)?.position, 42);
      expect(repo.getWatchHistory().first.item.url, anime.url);

      await storage.markHistoryItemSynced(
        anime.url,
        accountUid: 'fake-uid',
        syncedAt: 200,
      );
      expect(repo.getWatchHistoryItem(anime)?.position, 42);
      await storage.removeFromHistory(anime.url);
      expect(repo.getWatchHistoryItem(anime), isNull);
      expect(repo.getWatchHistoryItem(another)?.position, 19);
      await storage.clearAllHistory();
      expect(repo.getWatchHistoryItem(another), isNull);
    },
  );

  test('reopened built-in provider history preserves 2400 warm episode lookups', () async {
    final dir = await Directory.systemTemp.createTemp('aw-history-provider-scope-');
    addTearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });
    Hive.init(dir.path);
    var history = await Hive.openBox<dynamic>(StorageService.kHistoryBox);
    final resume = await Hive.openBox<dynamic>(StorageService.kContinueWatchingBox);
    final storage = StorageService()
      ..debugBindHistoryBoxes(history: history, continueWatching: resume);
    final titles = [
      MultimediaItem(title: 'Witanime history fixture',
        url: 'https://witanime.site/anime/scope-fixture', posterUrl: '',
        provider: 'witanime', contentType: MultimediaContentType.anime),
      MultimediaItem(title: 'Anime3rb history fixture',
        url: 'https://anime3rb.com/titles/scope-fixture', posterUrl: '',
        provider: 'anime3rb', contentType: MultimediaContentType.anime),
    ];
    String episodeUrl(int i) => 'https://example.invalid/${titles[i].provider}/episode-7';
    int position(int i) => 200 + i * 100;
    int duration(int i) => 1000 + i * 100;
    for (var i = 0; i < titles.length; i++) {
      await storage.saveProgress(titles[i], position(i), duration(i),
        lastEpisodeUrl: episodeUrl(i), season: 1, episode: 7,
        timestamp: 100 + i, syncedAccountUid: 'synthetic-owner-$i', syncedAt: 10 + i,
      );
    }
    expect(history.length, 4);
    final initialWire = jsonEncode(history.toMap());
    await history.close();
    history = await Hive.openBox<dynamic>(StorageService.kHistoryBox);
    storage.debugBindHistoryBoxes(history: history, continueWatching: resume);
    expect(jsonEncode(history.toMap()), initialWire);
    final repository = HistoryRepository(storage, _Account());

    // First query builds the index for the two real rows. Two cold query
    // scopes and two index scopes used the same built-in provider IDs.
    debugPrintSynchronously('C56_PROVIDER_SCOPE_COLD_BEGIN');
    final held = [for (final title in titles) repository.getWatchHistoryItem(title)!];
    debugPrintSynchronously('C56_PROVIDER_SCOPE_COLD_END');
    for (var i = 0; i < held.length; i++) {
      expect(held[i].item.title, titles[i].title);
      expect(held[i].item.provider, titles[i].provider);
      expect(held[i].item.url, titles[i].url);
      expect(held[i].position, position(i));
      expect(held[i].duration, duration(i));
      expect(held[i].lastEpisodeUrl, episodeUrl(i));
      expect(held[i].episode, 7);
    }
    final heldSnapshot = repository.getWatchHistory();
    expect(heldSnapshot, [held[1], held[0]]);

    // Unwatched mounted episode cards query the same parent history item.
    // Simulate repeated 60-row provider views with the index already warm;
    // these are the actual repository lookups, not a loop over a hash helper.
    var warmQueries = 0;
    debugPrintSynchronously('C56_PROVIDER_SCOPE_WARM_BEGIN');
    for (var round = 0; round < 20; round++) {
      for (var i = 0; i < titles.length; i++) {
        for (var row = 0; row < 60; row++) {
          final actual = repository.getWatchHistoryItem(titles[i])!;
          expect(actual, same(held[i]));
          expect(actual.position, position(i));
          expect(actual.item.title, titles[i].title);
          warmQueries++;
        }
      }
    }
    debugPrintSynchronously('C56_PROVIDER_SCOPE_WARM_END');
    expect(warmQueries, 2400);
    expect(repository.getWatchHistory(), same(heldSnapshot));
    expect(jsonEncode(history.toMap()), initialWire);

    // Whitespace still normalizes, whereas another known scope, an unknown
    // provider, or a different case must not match the stored provider.
    for (var i = 0; i < titles.length; i++) {
      final item = titles[i];
      final provider = item.provider!;
      expect(repository.getWatchHistoryItem(_item(item.url, ' $provider ')), same(held[i]));
      expect(downloadProviderScopeV2(' $provider '), downloadProviderScopeV2(provider));
      for (final other in [titles[1 - i].provider, provider.toUpperCase(), 'unknown', null]) {
        expect(repository.getWatchHistoryItem(_item(item.url, other)), isNull);
      }
    }
    // Neither provider isolation nor owner checks on an actual storage
    // mutation change just because the scope digest is reused.
    expect(await storage.removeSelectedHistory(_item(titles[0].url, titles[1].provider),
      ownerUid: 'synthetic-owner-0'), isFalse);
    expect(await storage.removeSelectedHistory(titles[0], ownerUid: 'other-owner'), isFalse);
    expect(jsonEncode(history.toMap()), initialWire);

    await storage.saveProgress(titles[0], 345, duration(0),
      lastEpisodeUrl: episodeUrl(0), season: 1, episode: 7, timestamp: 200);
    final updated = repository.getWatchHistoryItem(titles[0])!;
    expect(updated, isNot(same(held[0])));
    expect(updated.position, 345);
    expect(updated.item.title, titles[0].title);
    expect(held[0].position, position(0));
    expect(repository.getWatchHistoryItem(titles[1])!.position, position(1));
    expect(repository.getWatchHistory().first, same(updated));
    expect((history.get(titles[0].url) as Map)['animeWitcherSyncedUid'], 'synthetic-owner-0');
    expect((history.get(titles[0].url) as Map)['animeWitcherSyncedAt'], 10);
    expect((history.get('EP_${episodeUrl(0)}') as Map)['position'], 345);
    final updatedWire = jsonEncode(history.toMap());
    await history.close();
    history = await Hive.openBox<dynamic>(StorageService.kHistoryBox);
    storage.debugBindHistoryBoxes(history: history, continueWatching: resume);
    expect(jsonEncode(history.toMap()), updatedWire);
    final reopened = HistoryRepository(storage, _Account());
    expect(reopened.getWatchHistoryItem(titles[0])!.position, 345);
    expect(reopened.getWatchHistoryItem(titles[1])!.position, position(1));

    String digest(String value) => sha256.convert(utf8.encode(value)).toString();
    final projectedWire = jsonEncode([for (final row in heldSnapshot) {
      'item': row.item.toJson(), 'position': row.position,
      'duration': row.duration, 'episode': row.episode,
      'lastEpisodeUrl': row.lastEpisodeUrl, 'timestamp': row.timestamp,
    }]);
    debugPrintSynchronously('C56_PROVIDER_SCOPE_WIRE coldQueries=2 warmQueries=$warmQueries '
        'persistedRows=${history.length} initialSha=${digest(initialWire)} '
        'projectionSha=${digest(projectedWire)} updatedSha=${digest(updatedWire)}');
  });
}
