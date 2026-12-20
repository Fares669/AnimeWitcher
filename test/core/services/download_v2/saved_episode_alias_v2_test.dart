import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'download_v2_test_support.dart';

const _provider = 'test.provider';
const _tracker = 'saved-before-migration';
final _work = MultimediaItem(
  title: 'The exact work',
  url: 'show://same-name',
  posterUrl: '',
  provider: _provider,
  tmdbId: 7102,
  contentType: MultimediaContentType.anime,
);
final _episode = Episode(
  name: 'Current episode',
  url: 'episode://canonical',
  season: 2,
  episode: 7,
  dubStatus: DubStatus.subbed,
);

class _ProjectedArchive extends DownloadsNotifier {
  _ProjectedArchive(this.rows);
  final List<DownloadItem> rows;
  int builds = 0;

  @override
  Future<List<DownloadItem>> build() async {
    builds++;
    return rows;
  }
}

class _NoTransport extends Fake implements BackgroundDownloaderGateway {}

LogicalDownloadRecordV2 _record(
  File file,
  String id, {
  String unit = _tracker,
  int updated = 1,
}) => LogicalDownloadRecordV2(
  schemaVersion: kLogicalDownloadSchemaVersionV2,
  logicalId: DownloadLogicalId(id),
  mediaId: _work.tmdbId.toString(),
  unitKey: unit,
  variantKey: 'fixture',
  generation: 1,
  taskId: 'task-$id',
  intent: DownloadUserIntent.active,
  destinationPath: file.path,
  sourceDescriptor: const {'providerId': _provider},
  updatedAtMillis: updated,
  completedAtMillis: updated,
  expectedBytes: 2,
);

DownloadItem _project(
  LogicalDownloadRecordV2 record, {
  Episode? episode,
  bool bound = true,
  MultimediaItem? item,
}) => DownloadItem(
  task: DownloadTask(
    taskId: record.taskId,
    url: 'https://downloads.invalid/media',
    filename: record.taskId,
  ),
  mediaKind: DownloadMediaKind.videoEpisode,
  status: TaskStatus.complete,
  progress: 1,
  item: item ?? _work,
  episode: episode ?? _episode,
  logicalId: record.logicalId.value,
  trackingUrl: record.unitKey,
  destinationPath: record.destinationPath,
  artworkMetadataVerified: bound,
  timestamp: record.updatedAtMillis,
);

void main() {
  late Directory folder;
  late File mine;
  late File other;
  late LogicalDownloadRecordV2 saved;
  late LogicalDownloadRecordV2 distractor;
  late InMemoryLogicalDownloadStoreV2 store;

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('aw-episode-alias-v2-');
    addTearDown(() => folder.delete(recursive: true));
    mine = await File('${folder.path}/exact.mp4').writeAsBytes([1, 2]);
    other = await File('${folder.path}/wrong.mp4').writeAsBytes([3, 4]);
    saved = _record(mine, 'exact');
    distractor = _record(other, 'newer-unbound-variant', updated: 9);
    store = InMemoryLogicalDownloadStoreV2();
    await store.put(saved);
    await store.put(distractor);
  });

  Future<DownloadedFiles> resolver(
    _ProjectedArchive archive, {
    bool catalogueReady = true,
    bool available = true,
  }) async {
    final manager = DownloadManagerV2(
      store: store,
      gateway: _NoTransport(),
      sourceResolver: StaticSourceResolverV2(),
      sourceAllowed: (_) => available,
    );
    addTearDown(manager.dispose);
    final container = ProviderContainer(
      overrides: [
        downloadsProvider.overrideWith(() => archive),
        downloadManagerV2Provider.overrideWithValue(manager),
        logicalDownloadStoreV2Provider.overrideWithValue(store),
      ],
    );
    addTearDown(container.dispose);
    if (catalogueReady) {
      container.read(downloadManagerV2Provider);
      await container.read(downloadsProvider.future);
    }
    return container.read(downloadedFilesProvider.notifier);
  }

  Future<File?> choose(DownloadedFiles resolver) =>
      resolver.resolveEpisodeFileForPlayback(_work, episode: _episode);

  test('an exact saved alias wins over a newer unbound variant', () async {
    final local = await resolver(_ProjectedArchive([_project(saved)]));
    expect(await local.resolveFile(_work, episode: _episode), isNull);
    expect((await choose(local))?.path, mine.path);
  });

  test('the original valid canonical lookup still wins', () async {
    await store.put(_record(other, 'canonical', unit: _episode.url));
    final local = await resolver(_ProjectedArchive([_project(saved)]));
    expect((await choose(local))?.path, other.path);
  });

  for (final (label, edit)
      in <(String, LogicalDownloadRecordV2 Function(LogicalDownloadRecordV2))>[
        ('different work', (row) => row.copyWith(mediaId: '7103')),
        (
          'different provider',
          (row) =>
              row.copyWith(sourceDescriptor: {'providerId': 'other.provider'}),
        ),
        (
          'different generation',
          (row) => row.copyWith(generation: 2, taskId: 'new-writer'),
        ),
        ('different durable unit', (row) => row.copyWith(unitKey: 'wrong')),
        ('invalid bytes', (row) => row.copyWith(expectedBytes: 3)),
      ]) {
    test('a projected alias is not permission to open $label', () async {
      final local = await resolver(_ProjectedArchive([_project(saved)]));
      final changed = edit(saved);
      await store.put(changed);
      expect(await choose(local), isNull);
      expect((await store.get(saved.logicalId))?.toJson(), changed.toJson());
      expect(
        (await store.get(distractor.logicalId))?.toJson(),
        distractor.toJson(),
      );
      expect(await mine.readAsBytes(), [1, 2]);
      expect(await other.readAsBytes(), [3, 4]);
    });
  }

  test(
    'same URL alone is not the same season, audio edition, or work',
    () async {
      final local = await resolver(
        _ProjectedArchive([
          _project(saved, episode: _episode.copyWith(season: 1)),
          _project(
            saved,
            episode: _episode.copyWith(dubStatus: DubStatus.dubbed),
          ),
          _project(saved, item: _work.copyWith(tmdbId: 7103)),
          _project(saved, bound: false),
        ]),
      );
      expect(await choose(local), isNull);
    },
  );

  test('two plausible saved aliases never pick one by update time', () async {
    final another = _record(other, 'ambiguous', unit: 'second-old-unit');
    await store.put(another);
    final local = await resolver(
      _ProjectedArchive([_project(saved), _project(another)]),
    );
    expect(await choose(local), isNull);
  });

  test('provider access is checked again after the archive snapshot', () async {
    final local = await resolver(
      _ProjectedArchive([_project(saved)]),
      available: false,
    );
    expect(await choose(local), isNull);
  });

  test('an ordinary miss does not start the archive projection', () async {
    final archive = _ProjectedArchive([_project(saved)]);
    final local = await resolver(archive, catalogueReady: false);
    expect(await choose(local), isNull);
    expect(archive.builds, 0);
  });
}
