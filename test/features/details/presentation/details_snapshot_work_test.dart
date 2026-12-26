import 'dart:collection';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/episode_sort_provider.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _Downloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => const [];

  void publish(List<DownloadItem> rows) => state = AsyncData(rows);
}

class _Sort extends EpisodeSortAscendingNotifier {
  @override
  bool build() => true;
}

class _History extends WatchHistory {
  @override
  List<HistoryItem> build() => const [];
}

class _Watch extends Fake implements EpisodeWatchRepository {
  bool firstWatched = false;
  final updates = <List<Episode>>[];

  @override
  Future<void> setManyWatched(
    String mainUrl,
    Iterable<Episode> episodes,
    bool watched,
  ) async {
    updates.add(episodes.toList(growable: false));
    if (updates.last.any((e) => e.episode == 1)) firstWatched = watched;
  }

  @override
  bool isWatched(String mainUrl, Episode episode) =>
      firstWatched && episode.url == 'episode://1';
}

class _Continue extends ContinueWatchingNotifier {
  @override
  List<HistoryItem> build() => const [];

  @override
  Future<void> remove(String url) async {}
}

class _Files extends DownloadedFiles {
  final checked = <String>[];

  @override
  Map<String, File?> build() => const {};

  @override
  Future<void> checkFile(MultimediaItem item, {Episode? episode}) async =>
      checked.add(episode?.url ?? item.url);
}

class _CountedRows extends ListBase<DownloadItem> {
  _CountedRows(this.items);

  final List<DownloadItem> items;
  int reads = 0;

  @override
  int get length => items.length;

  @override
  set length(int value) => throw UnsupportedError('snapshot');

  @override
  DownloadItem operator [](int index) {
    reads++;
    return items[index];
  }

  @override
  void operator []=(int index, DownloadItem value) =>
      throw UnsupportedError('snapshot');
}

class _Reads {
  int count = 0;
}

class _CountedEpisode extends Episode {
  _CountedEpisode(int number, this.reads)
    : super(
        name: 'Episode $number',
        url: 'episode://$number',
        season: 1,
        episode: number,
      );

  final _Reads reads;

  @override
  int get episode {
    reads.count++;
    return super.episode;
  }
}

class _SelectionEpisode extends Episode {
  _SelectionEpisode(int n, this.probe)
    : super(name: 'Episode $n', url: 'episode://$n', season: 1, episode: n);

  final _Reads probe;

  @override
  String get url {
    probe.count++;
    return super.url;
  }
}

class _CountedProviderItem extends MultimediaItem {
  _CountedProviderItem(String url, this.reads)
    : super(
        title: 'Downloads fixture',
        url: url,
        posterUrl: '',
        provider: 'unrelated.extension',
      );

  final _Reads reads;

  @override
  String? get provider {
    reads.count++;
    return super.provider;
  }
}

MultimediaItem _title(List<Episode> episodes) => MultimediaItem(
  title: 'Details snapshots',
  url: 'https://details.fixture/show',
  posterUrl: '',
  provider: 'Local',
  contentType: MultimediaContentType.anime,
  episodes: episodes,
);

DownloadItem _download(
  MultimediaItem parent,
  int row,
  TaskStatus status, {
  Episode? episode,
  String? alias,
  double progress = .20,
}) => DownloadItem(
  task: DownloadTaskPresentation(
    taskId: 'snapshot-$row',
    url: 'https://details.fixture/stream.mp4',
    filename: 'stream.mp4',
  ),
  item: parent,
  episode: episode,
  trackingUrl: alias,
  timestamp: row,
  status: status,
  progress: progress,
);

ProviderContainer _container(_Downloads downloads, _Watch watch, _Files files) {
  final value = ProviderContainer(
    overrides: [
      storageServiceProvider.overrideWithValue(MemoryStorageService()),
      episodeSortAscendingProvider.overrideWith(_Sort.new),
      downloadsProvider.overrideWith(() => downloads),
      watchHistoryProvider.overrideWith(_History.new),
      continueWatchingProvider.overrideWith(_Continue.new),
      episodeWatchRepositoryProvider.overrideWithValue(watch),
      downloadedFilesProvider.overrideWith(() => files),
    ],
  );
  addTearDown(value.dispose);
  return value;
}

void main() {
  test('Details canonical load retains one published catalog array', () async {
    const count = 1600;
    final catalog = [
      for (var i = 1; i <= count; i++)
        Episode(name: 'Episode $i', url: 'episode://$i', season: 1, episode: i),
    ];
    final item = _title(catalog);
    final container = _container(_Downloads(), _Watch(), _Files());
    final provider = detailsControllerProvider(item.url);
    addTearDown(container.listen(provider, (_, _) {}).close);
    await container.read(provider.notifier).loadDetails(item);
    final loaded = container.read(provider);
    final visible = loaded.episodes.value!;
    final season = loaded.seasonMap[1]!;
    expect(visible, orderedEquals(catalog));
    expect(season, orderedEquals(catalog));
    final modelEpisodes = loaded.item!.episodes!;
    expect(modelEpisodes, orderedEquals(catalog));
    expect(loaded.targetEpisode, same(catalog.first));
    const stock = bool.fromEnvironment('AW_CYCLE0208_STOCK');
    expect(identical(visible, season), !stock);
    // MultimediaItem's constructor always makes its own sorted copy; only
    // the visible episode publication and season-map views can share today.
    final modelArrays = HashSet<List<Episode>>.identity()
      ..add(visible)
      ..add(season)
      ..add(modelEpisodes);
    expect(modelArrays.length, stock ? 3 : 2);
    final references = modelArrays.length * count;
    if (const bool.fromEnvironment('AW_CYCLE0208_INSTRUMENTED')) {
      debugPrint('DETAILS0208 published episode references=$references');
    }
    final mixed = item.copyWith(
      url: '${item.url}/mixed',
      episodes: [catalog.first, catalog[1].copyWith(season: 3)],
    );
    final mixedProvider = detailsControllerProvider(mixed.url);
    addTearDown(container.listen(mixedProvider, (_, _) {}).close);
    await container.read(mixedProvider.notifier).loadDetails(mixed);
    final mixedState = container.read(mixedProvider);
    expect(mixedState.episodes.value, same(mixedState.seasonMap[1]));
    expect(mixedState.episodes.value!.map((episode) => episode.season), [1, 1]);
    expect(mixedState.episodes.value!.first, same(catalog.first));
    expect(mixed.episodes!.last.season, 3);
  });

  test('Details completion scans each warm Downloads snapshot once', () async {
    final downloads = _Downloads();
    final files = _Files();
    final container = _container(downloads, _Watch(), files);
    final first = Episode(
      name: 'One',
      url: 'episode://1',
      season: 1,
      episode: 1,
    );
    final second = Episode(
      name: 'Two',
      url: 'episode://2',
      season: 1,
      episode: 2,
    );
    final item = _title([first, second]);
    final controller = detailsControllerProvider(item.url);
    addTearDown(container.listen(controller, (_, _) {}).close);
    await container.read(controller.notifier).loadDetails(item);
    await container.read(downloadsProvider.future);

    final foreign = item.copyWith(url: 'https://details.fixture/elsewhere');
    final foreignRows = [
      for (var i = 0; i < 1500; i++) _download(foreign, i, TaskStatus.complete),
    ];
    final wrongProvider = _download(
      item.copyWith(provider: 'unrelated.extension'),
      1800,
      TaskStatus.running,
      episode: first,
    );
    final historyAlias = item.copyWith(provider: 'AnimeWitcher');
    final ours = _download(
      historyAlias,
      1801,
      TaskStatus.running,
      episode: second,
      alias: first.url,
    );
    final oneOff = _download(item, 1802, TaskStatus.running, alias: item.url);
    _CountedRows snapshot(double progress) => _CountedRows([
      ...foreignRows,
      wrongProvider,
      ours,
      oneOff,
      _download(foreign, 1803, TaskStatus.running, progress: progress),
    ]);
    final warm = snapshot(.1);
    downloads.publish(warm);
    warm.reads = 0;
    var reads = 0;
    final measured = <_CountedRows>[warm];
    for (var i = 1; i <= 8; i++) {
      final next = snapshot(i / 10);
      measured.add(next);
      downloads.publish(next);
    }
    for (final snap in measured) {
      reads += snap.reads;
    }
    debugPrint('DETAILS0178 warm Downloads row reads=$reads');
    const stock = bool.fromEnvironment('AW_CYCLE0178_STOCK');
    expect(reads, (stock ? 16 : 8) * warm.length);
    expect(files.checked, isEmpty);

    downloads.publish([
      ...foreignRows,
      wrongProvider,
      _download(
        historyAlias,
        1801,
        TaskStatus.complete,
        episode: second,
        alias: first.url,
      ),
      _download(item, 1802, TaskStatus.canceled, alias: item.url),
    ]);
    expect(files.checked, [item.url, first.url, second.url]);
  });

  test(
    'Details progress preserves alias ownership and completion order',
    () async {
      const count = 96;
      final downloads = _Downloads();
      final files = _Files();
      final container = _container(downloads, _Watch(), files);
      final episodes = [
        for (var i = 1; i <= count; i++)
          Episode(
            name: 'Episode $i',
            url: 'episode://$i',
            season: 1,
            episode: i,
          ),
      ];
      final item = _title(episodes);
      final controller = detailsControllerProvider(item.url);
      addTearDown(container.listen(controller, (_, _) {}).close);
      await container.read(controller.notifier).loadDetails(item);
      await container.read(downloadsProvider.future);

      final legacy = item.copyWith(provider: 'AnimeWitcher');
      final whitespace = item.copyWith(provider: ' Local ');
      final foreign = item.copyWith(provider: 'details.fixture.extId');
      List<DownloadItem> snapshot(double progress, {bool finish = false}) => [
        for (var i = 0; i < count; i++) ...[
          _download(
            i.isEven ? legacy : whitespace,
            i,
            finish && i == count - 2
                ? TaskStatus.complete
                : finish && i == count - 1
                ? TaskStatus.canceled
                : TaskStatus.running,
            episode: episodes[i],
            alias: i == count - 2 ? '  ${episodes[i - 1].url}  ' : null,
            progress: progress,
          ),
          _download(
            foreign,
            count + i,
            TaskStatus.running,
            episode: episodes[i],
            progress: progress,
          ),
        ],
        _download(
          item,
          3 * count,
          finish ? TaskStatus.complete : TaskStatus.running,
          alias: item.url,
        ),
      ];

      downloads.publish(snapshot(0));
      // Measure real listener notifications, not the initial unscoped load.
      for (var step = 1; step <= 8; step++) {
        downloads.publish(snapshot(step / 10));
      }
      expect(files.checked, isEmpty);
      downloads.publish(snapshot(1, finish: true));
      expect(files.checked, [
        item.url,
        episodes[count - 2].url,
        episodes.last.url,
      ]);
      downloads.publish(snapshot(1, finish: true));
      expect(files.checked, [
        item.url,
        episodes[count - 2].url,
        episodes.last.url,
      ]);
    },
  );

  test('Details scope matching preserves native and extension aliases', () {
    final episode = Episode(name: 'One', url: 'episode://1');
    const provider = 'details.fixture.extensionId';
    final item = _title([episode]).copyWith(provider: provider);
    final rows = [
      for (var i = 0; i < 10; i++)
        _download(
          item.copyWith(provider: 'details.wrong.$i'),
          i,
          TaskStatus.running,
          alias: 'unrelated-$i',
        ),
      _download(
        item.copyWith(provider: ' $provider '),
        110,
        TaskStatus.running,
        alias: ' checked-tracking ',
        episode: episode,
      ),
      _download(item, 111, TaskStatus.running, alias: 'exact'),
      _download(
        item.copyWith(provider: 'Remote'),
        112,
        TaskStatus.running,
        alias: 'native',
      ),
      _download(
        item.copyWith(provider: ' $provider '),
        113,
        TaskStatus.canceled,
        alias: 'canceled',
      ),
    ];
    expect(activeVideoDownloadUrlsForItem(rows, item).toList(), [
      'checked-tracking',
      episode.url,
      'exact',
    ]);
  });

  test(
    'Details playback verifies canonical episode order only at publication',
    () async {
      final probe = _Reads();
      final watch = _Watch();
      final container = _container(_Downloads(), watch, _Files());
      final item = _title([
        for (var i = 1; i <= 1600; i++) _CountedEpisode(i, probe),
      ]);
      final controller = detailsControllerProvider(item.url);
      addTearDown(container.listen(controller, (_, _) {}).close);
      await container.read(controller.notifier).loadDetails(item);

      probe.count = 0;
      final outcomes = <String?>[];
      for (var i = 0; i < 8; i++) {
        watch.firstWatched = i.isEven;
        container.read(episodeWatchRevisionProvider.notifier).bump();
        outcomes.add(container.read(controller).targetEpisode?.url);
      }
      debugPrint('DETAILS0179 order-number reads=${probe.count}');
      const stock = bool.fromEnvironment('AW_CYCLE0179_STOCK');
      expect(probe.count, stock ? 8 * 2 * 1599 : 0);
      expect(outcomes, [
        for (var i = 0; i < 8; i++) 'episode://${i.isEven ? 2 : 1}',
      ]);
    },
  );

  test(
    'Details rejects unrelated and finished rows before resolving providers',
    () {
      final probe = _Reads();
      final episode = Episode(name: 'One', url: 'episode://1');
      final item = _title([episode]);
      final foreignUrl = _CountedProviderItem(
        'https://details.fixture/elsewhere',
        probe,
      );
      final sameUrl = _CountedProviderItem(item.url, probe);
      final legacy = item.copyWith(provider: 'AnimeWitcher');
      final rows = [
        for (var i = 0; i < 1500; i++)
          _download(foreignUrl, i, TaskStatus.running),
        for (var i = 1500; i < 1600; i++)
          _download(sameUrl, i, TaskStatus.complete),
        _download(
          sameUrl,
          1800,
          TaskStatus.running,
          alias: 'unrelated-provider',
        ),
        _download(
          legacy,
          1801,
          TaskStatus.running,
          episode: episode,
          alias: item.url,
        ),
      ];
      expect(activeVideoDownloadUrlsForItem(rows, item), {
        item.url,
        episode.url,
      });
      debugPrint('DETAILS0180 extension provider getter reads=${probe.count}');
      const stock = bool.fromEnvironment('AW_CYCLE0180_STOCK');
      // Drop terminal/foreign-title rows before reading provider. The
      // current projection checks the one eligible foreign provider once.
      expect(probe.count, stock ? 3202 : 1);
    },
  );
  test(
    'Details bulk watched action preserves an unchanged episode catalog',
    () async {
      final watch = _Watch();
      final container = _container(_Downloads(), watch, _Files());
      final episodes = [
        for (var i = 1; i <= 1600; i++)
          Episode(
            name: 'Episode $i',
            url: 'episode://$i',
            episode: i,
            season: 1,
          ),
      ];
      final item = _title(episodes);
      final controller = detailsControllerProvider(item.url);
      addTearDown(container.listen(controller, (_, _) {}).close);
      final notifier = container.read(controller.notifier);
      await notifier.loadDetails(item);
      final before = container.read(controller).seasonMap[1]!;
      notifier.toggleEpisodeSelection(before.first);
      await notifier.setSelectedEpisodesWatched(item.url, true);
      final current = container.read(controller);
      final replaced = identical(current.seasonMap[1], before) ? 0 : 1;
      debugPrint(
        'DETAILS0183 watched batch normalized row replacements=$replaced',
      );
      expect(
        replaced,
        const bool.fromEnvironment('AW_CYCLE0183_STOCK') ? 1 : 0,
      );
      expect(watch.updates.single.single, same(episodes.first));
      expect(current.targetEpisode, same(episodes[1]));
      expect(current.selectedEpisodeKeys, isEmpty);
    },
  );

  test('Details bulk select all reuses the known complete selection', () async {
    final watch = _Watch();
    final container = _container(_Downloads(), watch, _Files());
    final reads = _Reads();
    final episodes = [
      for (var i = 1; i <= 1600; i++) _SelectionEpisode(i, reads),
    ];
    final item = _title(episodes);
    final controller = detailsControllerProvider(item.url);
    addTearDown(container.listen(controller, (_, _) {}).close);
    final notifier = container.read(controller.notifier);
    await notifier.loadDetails(item);

    notifier.selectAllEpisodes();
    reads.count = 0;
    await notifier.setSelectedEpisodesWatched(item.url, false);
    debugPrint('DETAILS0184 all selected URL reads=${reads.count}');
    expect(
      reads.count,
      const bool.fromEnvironment('AW_CYCLE0184_STOCK') ? 1600 : 0,
    );
    expect(watch.updates.single, orderedEquals(episodes));
    expect(container.read(controller).selectedEpisodeKeys, isEmpty);

    notifier.selectAllEpisodes();
    notifier.toggleEpisodeSelection(episodes[12]);
    notifier.toggleEpisodeSelection(episodes.last);
    await notifier.setSelectedEpisodesWatched(item.url, false);
    final partial = [...episodes]
      ..removeAt(1599)
      ..removeAt(12);
    expect(watch.updates.last, orderedEquals(partial));
  });
  test(
    'explicit repeated Details links reuse the resolved episode row',
    () async {
      final container = _container(_Downloads(), _Watch(), _Files());
      final reads = _Reads();
      final episodes = [
        for (var i = 1; i <= 1600; i++) _SelectionEpisode(i, reads),
      ];
      final item = _title(episodes);
      final controller = detailsControllerProvider(item.url);
      addTearDown(container.listen(controller, (_, _) {}).close);
      final notifier = container.read(controller.notifier);
      await notifier.loadDetails(item);

      await notifier.loadLinkedEpisode('episode://1600');
      expect(container.read(controller).targetEpisode, same(episodes.last));
      reads.count = 0;
      final before = container.read(controller);
      for (var index = 0; index < 8; index++) {
        await notifier.loadLinkedEpisode('episode://1600');
        expect(container.read(controller).targetEpisode, same(episodes.last));
      }
      debugPrint('DETAILS0230 explicit repeated link URL reads=${reads.count}');
      const stock = bool.fromEnvironment('AW_CYCLE0230_STOCK');
      expect(reads.count, stock ? 12800 : 0);
      if (!stock) expect(container.read(controller), same(before));

      await notifier.loadLinkedEpisode('episode://1300');
      expect(container.read(controller).targetEpisode, same(episodes[1299]));
      await notifier.loadLinkedEpisode('episode://not-on-this-page');
      for (var index = 0; index < 3; index++) {
        await notifier.loadLinkedEpisode('episode://not-on-this-page');
      }
      expect(container.read(controller).targetEpisode, same(episodes[1299]));
    },
  );

  test(
    'Details deep link is resolved once on a stable canonical catalog',
    () async {
      final watch = _Watch();
      final container = _container(_Downloads(), watch, _Files());
      final reads = _Reads();
      final episodes = [
        for (var i = 1; i <= 1600; i++) _SelectionEpisode(i, reads),
      ];
      final item = _title(episodes);
      final controller = detailsControllerProvider(item.url);
      addTearDown(container.listen(controller, (_, _) {}).close);
      final notifier = container.read(controller.notifier);
      await notifier.loadDetails(item);
      await notifier.loadLinkedEpisode('episode://1600');
      final revision = container.read(episodeWatchRevisionProvider.notifier);
      revision.bump();
      reads.count = 0;

      for (var i = 0; i < 8; i++) {
        watch.firstWatched = i.isEven;
        revision.bump();
        expect(container.read(controller).targetEpisode, same(episodes.last));
      }
      debugPrint('DETAILS0195 linked URL reads=${reads.count}');
      const stock = bool.fromEnvironment('AW_CYCLE0195_STOCK');
      expect(reads.count, stock ? 12800 : 0);

      await notifier.loadLinkedEpisode('episode://missing');
      watch.firstWatched = true;
      revision.bump();
      expect(container.read(controller).targetEpisode, same(episodes[1]));
      watch.firstWatched = false;
      revision.bump();
      expect(container.read(controller).targetEpisode, same(episodes.first));
      await notifier.loadLinkedEpisode('episode://1300');
      revision.bump();
      expect(container.read(controller).targetEpisode, same(episodes[1299]));
    },
  );
}
