import 'dart:async';

import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../core/services/download_v2/download_v2_test_support.dart';
import '../../../support/memory_storage_service.dart';

// Exercise the real local projection before transport recovery. There is no
// downloader, path resolution, native storage, or account behind these rows.
final class _Offline extends Fake implements BackgroundDownloaderGateway {
  @override
  Future<void> initialize() => Completer<void>().future;
}

typedef _Row = Map<String, dynamic>;

final class _Fixtures extends MemoryStorageService {
  _Fixtures(this.rows);
  final Map<String, _Row> rows;
  Object? error;

  @override
  Future<Map<String, _Row>> getAllDownloadMetadata() async {
    if (error case final Object problem) throw problem;
    return rows;
  }
}

LogicalDownloadRecordV2 _record(int number, {bool manga = false}) {
  final id = manga
      ? logicalDownloadIdForMangaChapter(
          mangaId: 'book',
          chapterId: number.toString(),
        )
      : logicalDownloadIdFor(
          animeId: 'show',
          episodeKey: number.toString(),
          variantKey: 'sub',
        );
  return LogicalDownloadRecordV2(
    schemaVersion: kLogicalDownloadSchemaVersionV2,
    logicalId: id,
    mediaKind: manga
        ? DownloadMediaKind.mangaChapter
        : DownloadMediaKind.videoEpisode,
    mediaId: manga ? 'book' : 'show',
    unitKey: number.toString(),
    variantKey: 'sub',
    generation: 1,
    taskId: taskIdForGeneration(id, 1),
    intent: DownloadUserIntent.paused,
    destinationPath: 'fixture/$number',
    sourceDescriptor: const {},
    updatedAtMillis: 100 * number,
    expectedBytes: 1024 * number,
  );
}

_Row _metadata(LogicalDownloadRecordV2 record) => {
  'logicalId': record.logicalId.value,
  'item': {'title': 'العنوان ${record.unitKey}', 'url': '/${record.mediaId}'},
  if (record.mediaKind == DownloadMediaKind.videoEpisode)
    'episode': {'name': 'حلقة', 'url': '/episode/${record.unitKey}'}
  else
    'taskSnapshot': {
      'chapter': {
        'name': 'فصل',
        'url': '/chapter/${record.unitKey}',
        'mangaId': record.mediaId,
        'id': record.unitKey,
      },
    },
};

ProviderContainer _queue(
  List<LogicalDownloadRecordV2> records,
  Map<String, _Row> rows,
) {
  final resolver = StaticSourceResolverV2();
  final manager = DownloadManagerV2(
    store: InMemoryLogicalDownloadStoreV2(),
    gateway: _Offline(),
    sourceResolver: resolver,
    sourceAllowed: (source) => source['blocked'] != true,
  );
  final container = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      logicalDownloadStoreV2Provider.overrideWithValue(
        InMemoryLogicalDownloadStoreV2({
          for (final r in records) r.logicalId.value: r.toJson(),
        }),
      ),
      downloadManagerV2Provider.overrideWithValue(manager),
      storageServiceProvider.overrideWithValue(_Fixtures(rows)),
    ],
  );
  addTearDown(() async {
    container.dispose();
    await manager.dispose();
    expect(resolver.calls, 0);
  });
  return container;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final a = _record(1);
  final b = _record(2);
  final c = _record(3, manga: true);
  final first = a.logicalId.value;
  final second = b.logicalId.value;
  final chapter = c.logicalId.value;

  Future<void> onlyHealthy(
    Map<String, _Row> metadata, {
    LogicalDownloadRecordV2? bad,
  }) async {
    final container = _queue(
      [bad ?? a, b],
      {...metadata, second: _metadata(b)},
    );
    final visible = await container.read(downloadsProvider.future);
    expect(visible.single.id, b.taskId);
    expect(visible.single.item.title, 'العنوان 2');
    final progress = container.read(downloadProgressProvider);
    expect(progress.keys, unorderedEquals([second, '/episode/2']));
    expect(progress[second]?.totalSize, 2048);
  }

  group('Local projection', () {
    test(
      'An orphan with a non-text ID cannot hide another queued title',
      () async {
        final container = _queue(
          [a],
          {
            'orphan': {'logicalId': 3},
            first: _metadata(a),
          },
        );
        expect(
          (await container.read(downloadsProvider.future)).single.id,
          a.taskId,
        );
      },
    );
    test(
      'An invalid direct owner cannot resurrect an older alias',
      () => onlyHealthy({
        first: {..._metadata(a), 'logicalId': false},
        'old': _metadata(a),
      }),
    );
    test(
      'A blank declared owner is not treated as a legacy unowned row',
      () => onlyHealthy({
        first: {..._metadata(a), 'logicalId': '  '},
      }),
    );
    test(
      'A task-key fallback cannot attach another title to this writer',
      () => onlyHealthy({a.taskId: _metadata(c)}),
    );
    test(
      'A corrupt direct title does not fall through to a shadow title',
      () => onlyHealthy({
        first: {
          ..._metadata(a),
          'item': {'title': 4},
        },
        'stale': _metadata(a),
      }),
    );
    test(
      'An invalid episode header cannot hide sibling progress',
      () => onlyHealthy({
        first: {
          ..._metadata(a),
          'episode': {
            'headers': {'lang': true},
          },
        },
      }),
    );
    test(
      'An out-of-range publication date is isolated to its title',
      () => onlyHealthy({
        first: {
          ..._metadata(a),
          'item': {'publishedAt': 9000000000000000},
        },
      }),
    );
    test(
      'A nonfinite date from a legacy cache does not break the queue',
      () => onlyHealthy({
        first: {
          ..._metadata(a),
          'item': {'publishedAt': double.nan},
        },
      }),
    );
    test(
      'A malformed saved chapter leaves video rows readable',
      () => onlyHealthy({
        chapter: {
          ..._metadata(c),
          'taskSnapshot': {
            'chapter': {4: 'x'},
          },
        },
      }, bad: c),
    );
    test('A broken optional timestamp falls back to record order without rewriting it', () async {
      final row = _metadata(a)..['timestamp'] = '999';
      final container = _queue([b, a], {first: row, second: _metadata(b)});
      final items = await container.read(downloadsProvider.future);
      expect(items.map((item) => item.timestamp), [100, 200]);
      expect(row['timestamp'], '999');
    });
    test(
      'An undated alias cannot displace a dated owner in either input order',
      () async {
        for (final timestamp in [30, 0, -30]) {
          final aliases = <String, _Row>{
            'valid': {
              ..._metadata(a),
              'timestamp': timestamp,
              'trackingUrl': '/good',
            },
            'corrupt': {
              ..._metadata(a),
              'timestamp': true,
              'trackingUrl': '/wrong',
            },
          };
          for (final entries in [
            aliases.entries,
            aliases.entries.toList().reversed,
          ]) {
            final container = _queue([a], Map.fromEntries(entries));
            final row = (await container.read(downloadsProvider.future)).single;
            expect(row.trackingUrl, '/good');
            expect(row.timestamp, timestamp);
          }
        }
      },
    );
    test(
      'A malformed tracking value falls back to the episode, not the show',
      () async {
        final container = _queue(
          [a],
          {
            first: {
              ..._metadata(a),
              'trackingUrl': ['bad'],
            },
          },
        );
        final row = (await container.read(downloadsProvider.future)).single;
        expect(row.trackingUrl, '/episode/1');
        expect(
          container.read(downloadProgressProvider).keys,
          unorderedEquals([first, '/episode/1']),
        );
      },
    );
    test(
      'A malformed tracking value preserves the saved chapter progress key',
      () async {
        final container = _queue(
          [c],
          {
            chapter: {..._metadata(c), 'trackingUrl': 12},
          },
        );
        final row = (await container.read(downloadsProvider.future)).single;
        expect(row.chapter?.id, '3');
        final progress = container.read(downloadProgressProvider);
        expect(progress['/chapter/3']?.taskId, c.taskId);
        expect(progress['/chapter/3']?.completedPages, 0);
      },
    );
    test(
      'A corrected durable row is parsed again even if its map was reused',
      () async {
        final row = _metadata(a)..['episode'] = {'name': false};
        final container = _queue([a, b], {first: row, second: _metadata(b)});
        expect(
          (await container.read(downloadsProvider.future)).single.id,
          b.taskId,
        );
        row['episode'] = {'name': 'جديدة', 'url': '/renewed'};
        final recovered = await container.refresh(downloadsProvider.future);
        expect(recovered.map((item) => item.id), [a.taskId, b.taskId]);
        expect(
          container.read(downloadProgressProvider)['/renewed']?.taskId,
          a.taskId,
        );
      },
    );
    test(
      'Legacy task metadata without a declared owner remains readable',
      () async {
        final legacy = _metadata(a)..remove('logicalId');
        final container = _queue([a], {a.taskId: legacy});
        final row = (await container.read(downloadsProvider.future)).single;
        expect(row.id, a.taskId);
        expect(row.artworkMetadataVerified, isFalse);
      },
    );
    test(
      'Blocked and inactive canceled titles stay out of the projection',
      () async {
        final container = _queue(
          [
            a.copyWith(intent: DownloadUserIntent.canceled),
            c.copyWith(sourceDescriptor: const {'blocked': true}),
            b,
          ],
          {first: _metadata(a), second: _metadata(b), chapter: _metadata(c)},
        );
        expect(
          (await container.read(downloadsProvider.future)).single.id,
          b.taskId,
        );
        expect(
          container.read(downloadProgressProvider).keys,
          unorderedEquals([second, '/episode/2']),
        );
      },
    );
    test('A storage failure is not misreported as an empty queue', () async {
      final container = _queue([a], {});
      final failure = StateError('synthetic storage failure');
      (container.read(storageServiceProvider) as _Fixtures).error = failure;
      await expectLater(
        container.read(downloadsProvider.future),
        throwsA(same(failure)),
      );
    });
  });

  group('Progress identity', () {
    test(
      'A video tracking alias cannot overwrite a chapter progress entry',
      () async {
        final container = _queue(
          [a, c],
          {
            first: {..._metadata(a), 'trackingUrl': ' $chapter '},
            chapter: _metadata(c),
          },
        );
        await container.read(downloadsProvider.future);
        final progress = container.read(downloadProgressProvider);
        expect(progress[chapter]?.taskId, c.taskId);
        expect(progress[chapter]?.completedPages, 0);
        expect(progress[first]?.completedPages, isNull);
      },
    );
    test(
      'A shadowing alias cannot propagate to an unrelated episode link',
      () async {
        final container = _queue(
          [a, b],
          {
            first: {..._metadata(a), 'trackingUrl': second},
            second: _metadata(b),
          },
        );
        await container.read(downloadsProvider.future);
        final progress = container.read(downloadProgressProvider);
        expect(progress['/episode/2']?.taskId, b.taskId);
        expect(progress['/episode/2']?.totalSize, 2048);
        expect(progress['/episode/2'], same(progress[second]));
      },
    );
    test(
      'A shared legacy link stays ambiguous while both owners remain usable',
      () async {
        final container = _queue(
          [a, b],
          {
            first: {..._metadata(a), 'trackingUrl': '/same'},
            second: {..._metadata(b), 'trackingUrl': ' /same '},
          },
        );
        await container.read(downloadsProvider.future);
        final progress = container.read(downloadProgressProvider);
        expect(progress.keys, unorderedEquals([first, second]));
        expect(progress[first]?.taskId, a.taskId);
        expect(progress[second]?.taskId, b.taskId);
        expect(progress.clear, throwsUnsupportedError);
      },
    );
  });
}
