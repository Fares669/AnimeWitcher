import 'dart:io';

import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
// Can inject a test folder instead of touching actual application storage.
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _LocalPaths extends PathProviderPlatform {
  _LocalPaths(this.directory);
  final Directory directory;

  @override
  Future<String?> getApplicationSupportPath() async => directory.path;
}

class _DummyAccount extends Fake implements AnimeWitcherAccountService {}

void main() {
  test('paired timeline keeps exact episode and same-season fallback parity', () async {
    final folder = await Directory.systemTemp.createTemp('episode-timeline-');
    final original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _LocalPaths(folder);
    addTearDown(() async {
      PathProviderPlatform.instance = original;
      await Hive.close();
      await folder.delete(recursive: true);
    });
    final storage = StorageService();
    await storage.init();
    final repository = HistoryRepository(storage, _DummyAccount());
    final show = MultimediaItem(
      title: 'Offline timeline',
      url: 'https://history.test/series',
      posterUrl: '',
      contentType: MultimediaContentType.series,
    );
    const ep = 'https://history.test/episodes/3';
    const fallback = 'https://history.test/episodes/fallback';
    await storage.saveProgress(
      show, 88, 300, lastEpisodeUrl: ep, season: 2, episode: 3,
    );
    await storage.saveProgress(show, 15, 200, season: 2, episode: 3);

    void verify(
      String url,
      int? season,
      int? episode,
      ({int position, int duration}) target,
    ) {
      final actual = repository.getEpisodeTimeline(
        url, mainUrl: show.url, season: season, episode: episode,
      );
      expect(actual, target);
      expect(actual, (
        position: repository.getEpisodePosition(
          url, mainUrl: show.url, season: season, episode: episode,
        ),
        duration: repository.getEpisodeDuration(
          url, mainUrl: show.url, season: season, episode: episode,
        ),
      ));
    }

    verify(ep, 2, 3, (position: 88, duration: 300));
    verify(ep, null, null, (position: 88, duration: 300));
    verify(fallback, 2, 3, (position: 15, duration: 200));
    verify(fallback, 1, 3, (position: 0, duration: 0));
    verify(fallback, 2, 4, (position: 0, duration: 0));
    verify(fallback, null, null, (position: 0, duration: 0));
    await storage.saveContinueWatchingProgress(
      show, 42, 350, lastEpisodeUrl: ep, season: 2, episode: 3,
    );
    verify(ep, 2, 3, (position: 42, duration: 350));
    verify(fallback, 2, 3, (position: 42, duration: 350));
  });
}
