import 'dart:convert';

import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

class _Account extends AnimeWitcherAccountService {
  _Account(MemoryStorageService store)
    : super(storage: store, secureStorage: SecureTokenStorage(store));

  String? owner;
  bool cached = false;

  @override
  String? get accountUid => owner;

  @override
  bool isEpisodeWatchedCached(String mainUrl, String episodeUrl) => cached;

  @override
  Future<void> setEpisodeWatched({
    required String mainUrl,
    required String episodeUrl,
    required bool watched,
    String animeType = 'anime',
  }) async {}
}

class _Storage extends MemoryStorageService {
  int reads = 0;

  @override
  String? getString(String key) {
    reads++;
    return super.getString(key);
  }

  @override
  Future<void> remove(String key) async {
    settings.remove(key);
  }
}

class _CountedEpisode extends Episode {
  _CountedEpisode(int number, this._onUrlRead)
    : super(
        name: 'Episode $number',
        url: 'ep://$number',
        episode: number,
        season: 1,
      );

  final VoidCallback _onUrlRead;

  @override
  String get url {
    _onUrlRead();
    return super.url;
  }
}

String _digest(String identity) =>
    sha256.convert(utf8.encode(identity)).toString();

void main() {
  const title = 'https://animewitcher.com/watch/fixture';
  final episode = Episode(
    name: 'Episode 1',
    url: 'ep://1',
    season: 1,
    episode: 1,
  );

  test(
    'empty explicit store avoids keys while still reading cloud fallback',
    () {
      final store = _Storage();
      final account = _Account(store)..cached = true;
      final repo = EpisodeWatchRepository(
        store,
        HistoryRepository(store, account),
        account,
        () {},
      );
      var urlReads = 0;
      const episodeCount = 1500;
      for (var i = 1; i <= episodeCount; i++) {
        expect(
          repo.getExplicitState(title, _CountedEpisode(i, () => urlReads++)),
          isNull,
        );
      }
      const baseline = bool.fromEnvironment('AW_WATCH_EMPTY_BASELINE');
      debugPrint(
        'METRIC empty_watch_url_reads=$urlReads episodes=$episodeCount',
      );
      expect(urlReads, baseline ? episodeCount : 0);
      expect(
        store.reads,
        2,
        reason: 'Cold v2 then legacy read; cache used thereafter',
      );
      expect(repo.isWatched(title, episode), isTrue);
    },
  );

  test('an explicit write after an empty read still takes priority', () async {
    final store = _Storage();
    final account = _Account(store)..cached = true;
    final repo = EpisodeWatchRepository(
      store,
      HistoryRepository(store, account),
      account,
      () {},
    );
    expect(repo.getExplicitState(title, episode), isNull);
    await repo.setWatched(title, episode, false);
    expect(repo.getExplicitState(title, episode), isFalse);
    expect(repo.isWatched(title, episode), isFalse);
  });

  test(
    'nonempty stores retain v2 owner visibility and canonical v1 fallback',
    () {
      final store = _Storage();
      final account = _Account(store)..owner = 'A';
      final v2Key = _digest('episode_watch_v2|url:ep://1:none');
      final canonicalTitle = Uri.parse(title).replace(query: '', fragment: '');
      final v1Key = _digest('$canonicalTitle|1:1:none');
      // Migrated v1 records can still exist in the v2 document.
      store.settings['episode_watch_states_v2'] = jsonEncode({
        v2Key: {'watched': false, 'owner_uid': 'A'},
        v1Key: {'watched': true},
      });
      final repo = EpisodeWatchRepository(
        store,
        HistoryRepository(store, account),
        account,
        () {},
      );
      expect(
        repo.getExplicitState('$title?view=search#page', episode),
        isFalse,
      );
      account.owner = 'B';
      expect(repo.getExplicitState('$title?view=search#page', episode), isTrue);
      account.owner = 'A';
      expect(
        repo.getExplicitState('$title?view=search#page', episode),
        isFalse,
      );
    },
  );
}
