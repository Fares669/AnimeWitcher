import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_continued_processing_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/storage_service.dart';

import '../../../core/services/download_v2/download_v2_test_support.dart';
import '../../../support/manga_image_fixtures.dart';
import '../../../support/memory_storage_service.dart';

import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:flutter_test/flutter_test.dart';

final class _EmptyDownloadsNotifier extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => const <DownloadItem>[];
}

final class _CountedRows extends ListBase<DownloadItem> {
  _CountedRows(this._rows);

  final List<DownloadItem> _rows;
  int visits = 0;

  @override
  int get length => _rows.length;

  @override
  set length(int value) => throw UnsupportedError('read-only fixture');

  @override
  DownloadItem operator [](int index) {
    visits++;
    return _rows[index];
  }

  @override
  void operator []=(int index, DownloadItem value) =>
      throw UnsupportedError('read-only fixture');
}

final class _FixedDownloadsNotifier extends DownloadsNotifier {
  _FixedDownloadsNotifier(this.rows);
  final List<DownloadItem> rows;

  @override
  Future<List<DownloadItem>> build() async => rows;

  void publish(List<DownloadItem> updated) => state = AsyncData(updated);
}

void main() {
  test('a narrow live tick reuses all unchanged archive progress values', () async {
    DownloadItem row(String id, double progress) => DownloadItem(
      logicalId: id,
      task: DownloadTaskPresentation(taskId: id, url: 'https://example.invalid/fixture'),
      item: MultimediaItem(title: id, url: 'anime://$id', posterUrl: ''),
      status: progress == 1 ? TaskStatus.complete : TaskStatus.running,
      timestamp: 1,
      progress: progress,
      trackingUrl: 'fixture://$id',
    );
    final rows = [
      for (var index = 0; index < 500; index++) row('archive-$index', 1),
      row('in-progress', .1),
    ];
    final notifier = _FixedDownloadsNotifier(rows);
    final manager = DownloadManagerV2(
      store: InMemoryLogicalDownloadStoreV2(), gateway: _ReaddGateway(),
      sourceResolver: StaticSourceResolverV2(),
    );
    final container = ProviderContainer(overrides: [
      downloadsProvider.overrideWith(() => notifier),
      downloadManagerV2Provider.overrideWithValue(manager),
    ]);
    final listener = container.listen(downloadProgressProvider, (_, _) {});
    addTearDown(() async {
      listener.close();
      container.dispose();
      await manager.dispose();
    });
    await container.read(downloadsProvider.future);
    final before = container.read(downloadProgressProvider);
    notifier.publish([...rows.take(500), row('in-progress', .2)]);
    final after = container.read(downloadProgressProvider);
    expect(after['in-progress']!.progress, .2);
    expect(before['in-progress']!.progress, .1);
    expect(after['fixture://in-progress'], same(after['in-progress']));
    expect([
      for (var index = 0; index < 500; index++)
        identical(before['archive-$index'], after['archive-$index']),
    ], everyElement(isTrue));
  });

  test('legacy progress projection visits each row only once', () async {
    const rowCount = 500;
    final legacy = DownloadItem(
      task: DownloadTaskPresentation(
        taskId: 'legacy',
        url: 'https://example.invalid/offline-fixture',
      ),
      item: MultimediaItem(title: 'Example', url: '/legacy', posterUrl: ''),
      status: TaskStatus.complete,
      progress: 1,
      timestamp: 1,
    );
    final rows = _CountedRows(List.filled(rowCount, legacy));
    final container = ProviderContainer(
      overrides: [
        downloadsProvider.overrideWith(() => _FixedDownloadsNotifier(rows)),
        downloadManagerV2Provider.overrideWith(
          (ref) => throw StateError('Legacy progress must not start V2'),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(downloadsProvider.future);
    rows.visits = 0;
    expect(container.read(downloadProgressProvider), isEmpty);
    expect(rows.visits, rowCount);
  });

  for (final (count, selection, accepted) in [
    (3, [0], true),
    (3, [1, 2], true),
    (3, [0, 1, 2], true),
    (3, [0], false),
    (20, List<int>.generate(16, (index) => 19 - index), true),
  ]) {
    test('deletion hides $selection before native cancellation finishes (accepted: $accepted)', () async {
      final temp = await Directory.systemTemp.createTemp('aw-immediate-delete-');
      final gate = Completer<void>();
      final store = InMemoryLogicalDownloadStoreV2();
      final storage = _DownloadMetadataStorage();
      final gateway = _ReaddGateway(cancelGate: gate.future, cancelAccepted: accepted);
      final manager = DownloadManagerV2(store: store, gateway: gateway,
        sourceResolver: StaticSourceResolverV2());
      final container = ProviderContainer(overrides: [
        downloadManagerV2Provider.overrideWithValue(manager),
        logicalDownloadStoreV2Provider.overrideWithValue(store),
        storageServiceProvider.overrideWithValue(storage),
      ]);
      final subscription = container.listen(downloadsProvider, (_, _) {});
      addTearDown(() async {
        if (!gate.isCompleted) gate.complete();
        subscription.close(); container.dispose(); await manager.dispose();
        await temp.delete(recursive: true);
      });
      await container.read(downloadsProvider.future);
      for (var i = 0; i < count; i++) {
        final id = DownloadLogicalId('immediate-$i');
        storage.metadata[id.value] = {'logicalId': id.value, 'timestamp': i + 1,
          'item': MultimediaItem(title: 'Episode $i', url: 'anime://test', posterUrl: '').toJson()};
        await manager.start(DownloadStartRequestV2(logicalId: id, mediaId: 'anime',
          unitKey: '$i', variantKey: 'original', destinationPath: '${temp.path}/$i.mp4',
          sourceDescriptor: const {}, allowPause: true, retries: 0, parallelChunks: 1));
      }
      await _waitForDownloadCount(container, count);
      final items = container.read(downloadsProvider).requireValue;
      final removal = container.read(downloadsProvider.notifier)
          .removeDownloads([for (final i in selection) items[i]]);
      final outcome = removal.then<Object>((value) => value, onError: (Object error) => error);
      expect(container.read(downloadsProvider).requireValue, hasLength(count - selection.length));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(container.read(downloadsProvider).requireValue, hasLength(count - selection.length),
        reason: 'native progress and record updates must not resurrect pending removals');
      gate.complete();
      expect(await outcome, accepted ? isTrue : isA<StateError>());
      await _waitForDownloadCount(container, accepted ? count - selection.length : count);
    });
  }

  testWidgets('idle downloads do not publish a new list every second', (
    tester,
  ) async {
    final store = InMemoryLogicalDownloadStoreV2();
    final manager = DownloadManagerV2(
      store: store,
      gateway: _EmptyGateway(),
      sourceResolver: StaticSourceResolverV2(),
    );
    final storage = _IdleStorage();
    final container = ProviderContainer(
      overrides: [
        downloadManagerV2Provider.overrideWithValue(manager),
        logicalDownloadStoreV2Provider.overrideWithValue(store),
        storageServiceProvider.overrideWithValue(storage),
      ],
    );
    try {
      var publications = 0;
      container.listen(downloadsProvider, (_, next) {
        if (next.hasValue) publications++;
      });
      await container.read(downloadsProvider.future);
      await tester.pump();
      final afterBuild = publications;
      final metadataReadsAfterBuild = storage.metadataReads;

      await tester.pump(const Duration(seconds: 31));

      expect(publications, afterBuild);
      expect(storage.metadataReads, metadataReadsAfterBuild);
    } finally {
      // testWidgets checks for pending timers before addTearDown callbacks run.
      // Dispose the keepAlive provider here so its periodic timers are canceled.
      container.dispose();
      await manager.dispose();
    }
  });

  test('refused legacy deletion keeps its metadata and reports failure', () async {
    final temp = await Directory.systemTemp.createTemp('aw-legacy-owner-');
    final file = File('${temp.path}/episode.mp4');
    await file.writeAsBytes([1, 2, 3]);
    final store = InMemoryLogicalDownloadStoreV2();
    final id = logicalDownloadIdFor(animeId: 'a1', episodeKey: '1', variantKey: 'original');
    await store.put(LogicalDownloadRecordV2(schemaVersion: kLogicalDownloadSchemaVersionV2,
      logicalId: id, mediaId: 'a1', unitKey: '1', variantKey: 'original', generation: 1,
      taskId: taskIdForGeneration(id, 1), intent: DownloadUserIntent.paused,
      destinationPath: file.path, sourceDescriptor: const {}, updatedAtMillis: 1));
    final media = MultimediaItem(title: 'Example', url: '/anime', posterUrl: '');
    final storage = _DownloadMetadataStorage();
    storage.metadata['legacy-row'] = {'item': media.toJson(), 'filePath': file.path, 'timestamp': 1};
    final manager = DownloadManagerV2(store: store, gateway: _EmptyGateway(), sourceResolver: StaticSourceResolverV2());
    final container = ProviderContainer(overrides: [
      downloadManagerV2Provider.overrideWithValue(manager), logicalDownloadStoreV2Provider.overrideWithValue(store),
      storageServiceProvider.overrideWithValue(storage),
    ]);
    final subscription = container.listen(downloadsProvider, (_, __) {});
    addTearDown(() async {
      subscription.close(); container.dispose(); await manager.dispose(); await temp.delete(recursive: true);
    });
    await container.read(downloadsProvider.future);
    final legacy = DownloadItem(task: DownloadTaskPresentation(url: 'https://cdn.test/episode.mp4', taskId: 'legacy-row'),
      status: TaskStatus.complete, progress: 1, item: media, timestamp: 1, destinationPath: file.path);
    final removed = await container.read(downloadsProvider.notifier).removeDownloads([legacy]);
    expect(removed, isFalse);
    expect(storage.metadata.containsKey('legacy-row'), isTrue);
    expect(await file.readAsBytes(), [1, 2, 3]);
    expect((await store.get(id))!.intent, DownloadUserIntent.paused);
    await expectLater(
      container.read(downloadsProvider.notifier).removeDownload(legacy),
      throwsStateError,
    );
  });

  test('speed-only live snapshots do not republish unchanged downloads rows', () async {
    final temp = await Directory.systemTemp.createTemp('aw-v2-noop-tick-');
    final store = InMemoryLogicalDownloadStoreV2();
    final storage = _DownloadMetadataStorage();
    final gateway = _ReaddGateway();
    final observer = _RecordingDownloadProgressObserver();
    final manager = DownloadManagerV2(store: store, gateway: gateway,
        sourceResolver: StaticSourceResolverV2(), maxConcurrentDownloads: () => 4,
        presentationObservers: [observer]);
    final container = ProviderContainer(overrides: [
      downloadManagerV2Provider.overrideWithValue(manager),
      logicalDownloadStoreV2Provider.overrideWithValue(store),
      storageServiceProvider.overrideWithValue(storage),
    ]);
    var publications = 0;
    final subscription = container.listen(downloadsProvider, (_, next) {
      if (next.hasValue) publications++;
    });
    addTearDown(() async {
      subscription.close();
      container.dispose();
      await manager.dispose();
      await temp.delete(recursive: true);
    });
    await container.read(downloadsProvider.future);
    final handles = <_ReaddHandle>[];
    for (var index = 0; index < 2; index++) {
      final id = logicalDownloadIdFor(animeId: 'anilist:1',
          episodeKey: '$index', variantKey: 'sub:480p');
      storage.metadata[id.value] = {
        'logicalId': id.value, 'timestamp': index + 1,
        'item': MultimediaItem(title: 'Example $index',
            url: 'anime://example', posterUrl: '').toJson(),
      };
      final started = await manager.start(DownloadStartRequestV2(
        logicalId: id, mediaId: 'anilist:1', unitKey: '$index',
        variantKey: 'sub:480p', sourceDescriptor: const {},
        destinationPath: '${temp.path}/episode-$index.mp4',
        allowPause: true, retries: 0, parallelChunks: 1,
      ));
      handles.add(gateway.handles[started.taskId]!);
    }
    await _waitForDownloadCount(container, 2);
    await Future<void>.delayed(Duration.zero);
    final previous = container.read(downloadsProvider).requireValue;
    publications = 0;
    observer.seen.clear();
    var transportTicks = 0;
    final observed = manager.presentationChanges.listen((_) => transportTicks++);
    addTearDown(observed.cancel);
    for (var i = 0; i < 20; i++) {
      handles.first.emitCurrent();
      handles.first.emitTelemetry(
        speed: (i + 1).toDouble(),
        eta: Duration(seconds: 20 - i),
      );
      await Future<void>.delayed(Duration.zero);
    }
    expect(transportTicks, 40);
    expect(observer.seen, hasLength(40));
    expect(publications, 0);
    expect(identical(previous, container.read(downloadsProvider).requireValue),
        isTrue);
    final id = DownloadLogicalId(
      previous.firstWhere((row) => row.id == handles.first.taskId).logicalId!,
    );
    expect(manager.snapshotFor(id)?.networkSpeedMBps, 20);
    expect(manager.snapshotFor(id)?.timeRemaining, const Duration(seconds: 1));
    expect(observer.seen.last.networkSpeedMBps, 20);
    expect(observer.seen.last.timeRemaining, const Duration(seconds: 1));

    final handle = handles.first;
    DownloadItem row() => container.read(downloadsProvider).requireValue
        .firstWhere((item) => item.id == handle.taskId);
    handle.setProgress(.3);
    await Future<void>.delayed(Duration.zero);
    expect(publications, 1);
    expect(row().progress, .3);

    handle.emitTelemetry(connections: 1);
    await Future<void>.delayed(Duration.zero);
    expect(publications, 2);
    expect(row().activeConnections, 1);

    handle.emitTelemetry(transferredBytes: 300);
    await Future<void>.delayed(Duration.zero);
    expect(publications, 3);
    expect(row().transferredBytes, 300);
    expect(row().progress, .3, reason: 'byte-only updates still reach the row');
    handle.emitTelemetry(totalBytes: 1000);
    await Future<void>.delayed(Duration.zero);
    expect(publications, 4);
    expect(container.read(downloadProgressProvider)[id.value]?.totalSize, 1000);

    handle.emitTelemetry(completedPages: 3, totalPages: 10);
    await Future<void>.delayed(Duration.zero);
    expect(publications, 5);
    expect(row().completedPages, 3);
    expect(row().totalPages, 10);
    expect(row().progress, .3, reason: 'page-only updates still reach the row');

    handle.emitTelemetry(status: DownloadTransportStatus.held);
    await Future<void>.delayed(Duration.zero);
    expect(publications, 6);
    expect(row().status, TaskStatus.waitingToRetry);
    handle.emitTelemetry(status: DownloadTransportStatus.paused);
    await Future<void>.delayed(Duration.zero);
    expect(publications, 7);
    expect(row().status, TaskStatus.paused);

    handle.emitTelemetry(
      status: DownloadTransportStatus.failed,
      failureCategory: DownloadFailureCategory.filesystem,
      failureMessage: 'fixture storage failure',
    );
    await Future<void>.delayed(Duration.zero);
    expect(row().status, TaskStatus.failed);
    expect(observer.seen.last.failureCategory, DownloadFailureCategory.filesystem);
    expect(observer.seen.last.failureMessage, 'fixture storage failure');
  });

  test('live progress does not re-launch verified completed artwork', () async {
    final folder = await Directory.systemTemp.createTemp('aw-archive-tick-');
    final originalPaths = PathProviderPlatform.instance;
    final countedPaths = _ArchiveSupportPaths(folder.path);
    PathProviderPlatform.instance = countedPaths;
    final store = InMemoryLogicalDownloadStoreV2();
    final storage = _DownloadMetadataStorage();
    final gateway = _ReaddGateway();
    final manager = DownloadManagerV2(
      store: store,
      gateway: gateway,
      sourceResolver: StaticSourceResolverV2(),
    );
    final container = ProviderContainer(
      overrides: [
        downloadManagerV2Provider.overrideWithValue(manager),
        logicalDownloadStoreV2Provider.overrideWithValue(store),
        storageServiceProvider.overrideWithValue(storage),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await manager.dispose();
      PathProviderPlatform.instance = originalPaths;
      await folder.delete(recursive: true);
    });
    final archiveId = logicalDownloadIdFor(
      animeId: 'archive-fixture',
      episodeKey: '1',
      variantKey: 'original',
    );
    final archive = LogicalDownloadRecordV2(
      schemaVersion: kLogicalDownloadSchemaVersionV2,
      logicalId: archiveId,
      mediaId: 'archive-fixture',
      unitKey: '1',
      variantKey: 'original',
      generation: 1,
      taskId: taskIdForGeneration(archiveId, 1),
      intent: DownloadUserIntent.active,
      destinationPath: '${folder.path}/archive.mp4',
      sourceDescriptor: const {},
      updatedAtMillis: 1,
      completedAtMillis: 1,
    );
    await File(archive.destinationPath).writeAsBytes([1, 2, 3]);
    await store.put(archive);
    storage.metadata[archiveId.value] = {
      'logicalId': archiveId.value,
      'item': MultimediaItem(
        title: 'Archived episode',
        url: archive.mediaId,
        posterUrl: '',
      ).toJson(),
    };
    final imageDirectory = Directory(
      '${folder.path}/download_artwork_v2/'
      '${sha256.convert(utf8.encode(archiveId.value))}',
    );
    await imageDirectory.create(recursive: true);
    await File('${imageDirectory.path}/poster.img').writeAsBytes(tinyMangaJpeg);
    await File('${imageDirectory.path}/episode.img').writeAsBytes(tinyMangaPng);
    container.listen(downloadsProvider, (_, _) {});
    final initial = await container.read(downloadsProvider.future);
    expect(initial.single.status, TaskStatus.complete);
    expect(initial.single.artworkMetadataVerified, isTrue);
    // Positive control: the real Downloads projection looks up both retained
    // images. A broken or disconnected artwork observer must fail this test.
    await countedPaths.initialProjection.future.timeout(
      const Duration(seconds: 5),
    );
    expect(countedPaths.reads, 2);

    final runningId = logicalDownloadIdFor(
      animeId: 'live-fixture',
      episodeKey: '1',
      variantKey: 'original',
    );
    storage.metadata[runningId.value] = {
      'logicalId': runningId.value,
      'item': MultimediaItem(
        title: 'Live episode',
        url: 'live-fixture',
        posterUrl: '',
      ).toJson(),
    };
    final running = await manager.start(
      DownloadStartRequestV2(
        logicalId: runningId,
        mediaId: 'live-fixture',
        unitKey: '1',
        variantKey: 'original',
        sourceDescriptor: const {},
        destinationPath: '${folder.path}/live.mp4',
        allowPause: true,
        retries: 0,
        parallelChunks: 1,
      ),
    );
    await _waitForDownloadCount(container, 2);
    final handle = gateway.handles[running.taskId]!;
    for (var tick = 1; tick <= 12; tick++) {
      final progress = tick / 20;
      handle.setProgress(progress);
      await Future<void>.delayed(Duration.zero);
      final rows = container.read(downloadsProvider).requireValue;
      expect(
        rows.firstWhere((row) => row.id == running.taskId).progress,
        progress,
      );
      expect(
        rows.firstWhere((row) => row.id == archive.taskId).status,
        TaskStatus.complete,
      );
    }
    expect(countedPaths.reads, 2);
  });

  test('a re-downloaded episode is visible without rebuilding the downloads provider', () async {
    final temp = await Directory.systemTemp.createTemp('aw-v2-readd-');
    final store = InMemoryLogicalDownloadStoreV2();
    final storage = _DownloadMetadataStorage();
    final gateway = _ReaddGateway();
    final manager = DownloadManagerV2(
      store: store,
      gateway: gateway,
      sourceResolver: StaticSourceResolverV2(),
    );
    final container = ProviderContainer(
      overrides: [
        downloadManagerV2Provider.overrideWithValue(manager),
        logicalDownloadStoreV2Provider.overrideWithValue(store),
        storageServiceProvider.overrideWithValue(storage),
      ],
    );
    final subscription = container.listen(downloadsProvider, (_, __) {});
    addTearDown(() async {
      subscription.close();
      container.dispose();
      await manager.dispose();
      await temp.delete(recursive: true);
    });

    await container.read(downloadsProvider.future);
    final logicalId = logicalDownloadIdFor(
      animeId: 'anilist:101',
      episodeKey: '1',
      variantKey: 'sub:480p',
    );
    final request = DownloadStartRequestV2(
      logicalId: logicalId,
      mediaId: 'anilist:101',
      unitKey: '1',
      variantKey: 'sub:480p',
      destinationPath: '${temp.path}/episode.mp4',
      sourceDescriptor: const <String, Object?>{'providerId': 'provider.example'},
      allowPause: true,
      retries: 2,
      parallelChunks: 1,
    );
    final media = MultimediaItem(
      title: 'Episode 1',
      url: 'https://animewitcher.test/101',
      posterUrl: '',
      contentType: MultimediaContentType.anime,
    );

    storage.metadata[logicalId.value] = <String, dynamic>{
      'logicalId': logicalId.value,
      'item': media.toJson(),
      'timestamp': 1,
    };
    final first = await manager.start(request);
    await _waitForDownloadCount(container, 1);
    final previous = container.read(downloadsProvider).requireValue.single;
    expect(previous.id, first.taskId);

    await container.read(downloadsProvider.notifier).removeDownload(previous);
    await _waitForDownloadCount(container, 0);
    expect(storage.metadata, isEmpty);

    // A fresh start for the same logical episode uses the original g1 taskId.
    storage.metadata[logicalId.value] = <String, dynamic>{
      'logicalId': logicalId.value,
      'item': media.toJson(),
      'timestamp': 2,
    };
    final second = await manager.start(request);
    expect(second.taskId, first.taskId);
    await _waitForDownloadCount(container, 1);
    final visible = container.read(downloadsProvider).requireValue.single;
    expect(visible.id, second.taskId);
    expect(visible.status, isNot(TaskStatus.canceled));
  });

  test('projection reload reparses reused metadata after renewal and delete/re-add', () async {
    final temp = await Directory.systemTemp.createTemp('aw-memo-refresh-');
    final store = InMemoryLogicalDownloadStoreV2();
    final storage = _DownloadMetadataStorage()..reuseMetadataMap = true;
    final gateway = _ReaddGateway();
    final resolver = StaticSourceResolverV2();
    final manager = DownloadManagerV2(
      store: store,
      gateway: gateway,
      sourceResolver: resolver,
    );
    final container = ProviderContainer(
      overrides: [
        downloadManagerV2Provider.overrideWithValue(manager),
        logicalDownloadStoreV2Provider.overrideWithValue(store),
        storageServiceProvider.overrideWithValue(storage),
      ],
    );
    final sub = container.listen(downloadsProvider, (_, _) {});
    addTearDown(() async {
      sub.close();
      container.dispose();
      await manager.dispose();
      await temp.delete(recursive: true);
    });
    await container.read(downloadsProvider.future);
    final id = logicalDownloadIdFor(
      animeId: 'memo-refresh',
      episodeKey: '1',
      variantKey: '720p',
    );
    final request = DownloadStartRequestV2(
      logicalId: id,
      mediaId: 'memo-refresh',
      unitKey: '1',
      variantKey: '720p',
      destinationPath: '${temp.path}/episode.mp4',
      sourceDescriptor: const {'providerId': 'audit'},
      allowPause: true,
      retries: 0,
      parallelChunks: 1,
    );
    Map<String, dynamic> metadata(String title) => {
      'logicalId': id.value,
      'item': MultimediaItem(
        title: title,
        url: 'https://example.invalid/media',
        posterUrl: '',
      ).toJson(),
      'episode': 'not an episode map',
      'taskSnapshot': 'not a chapter map',
      'timestamp': 10,
    };

    Future<DownloadItem> waitForTitle(String title) async {
      for (var i = 0; i < 150; i++) {
        final rows = container.read(downloadsProvider).value;
        if (rows?.length == 1 && rows!.single.item.title == title)
          return rows.single;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      fail('Expected one row titled $title');
    }

    storage.metadata['same-logical-first'] = metadata('Earlier alias');
    final sameMap = metadata('Later alias');
    storage.metadata['same-logical-last'] = sameMap;
    final first = await manager.start(request);
    final original = await waitForTitle('Later alias');
    expect(original.id, first.taskId);
    expect(original.episode, isNull);
    expect(original.chapter, isNull);

    // Same outer map and same alias entry object, but a new storage read after
    // source renewal owns a new metadata snapshot.
    (sameMap['item'] as Map)['title'] = 'Renewed title';
    gateway.handles[first.taskId]!.expireSource();
    final renewed = await waitForTitle('Renewed title');
    expect(renewed.id, isNot(first.taskId));
    expect(resolver.calls, greaterThanOrEqualTo(2));

    // Direct metadata wins over aliases, even if its item is malformed.
    storage.metadata[id.value] = {'logicalId': id.value, 'item': null};
    await manager.restart(id);
    await _waitForDownloadCount(container, 0);
    await manager.delete(id);

    // The same logical ID/initial task ID can be reused after delete.
    storage.metadata[id.value] = metadata('Re-added item');
    final fresh = await manager.start(request);
    final readded = await waitForTitle('Re-added item');
    expect(fresh.taskId, first.taskId);
    expect(readded.id, fresh.taskId);
  });

  test('does not construct the V2 manager for an empty projection', () {
    final container = ProviderContainer(
      overrides: [
        downloadsProvider.overrideWith(() => _EmptyDownloadsNotifier()),
        downloadManagerV2Provider.overrideWith((ref) {
          throw StateError(
            'V2 manager must not be read for an empty projection',
          );
        }),
      ],
    );
    addTearDown(container.dispose);

    expect(container.read(downloadProgressProvider), isEmpty);
  });

  test('deletion cannot erase replacement metadata after the logical queue releases', () async {
    final temp = await Directory.systemTemp.createTemp('aw-v2-delete-readd-');
    final store = InMemoryLogicalDownloadStoreV2();
    final storage = _DownloadMetadataStorage();
    final manager = DownloadManagerV2(
      store: store,
      gateway: _ReaddGateway(),
      sourceResolver: StaticSourceResolverV2(),
    );
    final container = ProviderContainer(overrides: [
      downloadManagerV2Provider.overrideWithValue(manager),
      logicalDownloadStoreV2Provider.overrideWithValue(store),
      storageServiceProvider.overrideWithValue(storage),
    ]);
    final subscription = container.listen(downloadsProvider, (_, __) {});
    addTearDown(() async {
      subscription.close();
      container.dispose();
      await manager.dispose();
      await temp.delete(recursive: true);
    });
    await container.read(downloadsProvider.future);
    final logicalId = logicalDownloadIdFor(animeId: 'delete-readd', episodeKey: '1', variantKey: 'original');
    final request = DownloadStartRequestV2(
      logicalId: logicalId,
      mediaId: 'delete-readd',
      unitKey: '1',
      variantKey: 'original',
      destinationPath: '${temp.path}/episode.mp4',
      sourceDescriptor: const {},
      allowPause: true,
      retries: 0,
      parallelChunks: 1,
    );
    final media = MultimediaItem(title: 'Replacement', url: '/delete-readd', posterUrl: '');
    Map<String, dynamic> metadata(int timestamp) => {
      'logicalId': logicalId.value,
      'item': media.toJson(),
      'timestamp': timestamp,
    };
    storage.metadata[logicalId.value] = metadata(1);
    await manager.start(request);
    await _waitForDownloadCount(container, 1);
    final previous = container.read(downloadsProvider).requireValue.single;

    Future<void>? replacement;
    storage.beforeRead = () async {
      if (replacement != null) return replacement;
      if (await store.get(logicalId) != null) return;
      // The launcher saves fresh metadata after start returns. Both occur
      // after manager.delete releases its queue, before the UI cleanup read.
      replacement = () async {
        await manager.start(request);
        storage.metadata[logicalId.value] = metadata(2);
      }();
      await replacement;
    };
    await container.read(downloadsProvider.notifier).removeDownload(previous);
    await replacement;

    expect(await store.get(logicalId), isNotNull);
    expect(storage.metadata[logicalId.value]?['timestamp'], 2);
    await _waitForDownloadCount(container, 1);
  });
}

final class _EmptyGateway implements BackgroundDownloaderGateway {
  @override
  Future<void> initialize() async {}

  @override
  Future<DownloadTransportHandle> start(DownloadTaskSpecV2 spec) async =>
      throw StateError('idle test must not start downloads');

  @override
  Future<DownloadTransportHandle?> attach(String taskId) async => null;

  @override
  Future<List<DownloadTransportHandle>> rehydrate() async => const [];

  @override
  Future<void> removeTracking(String taskId) async {}
}

final class _IdleStorage extends MemoryStorageService {
  int metadataReads = 0;

  @override
  Future<Map<String, Map<String, dynamic>>> getAllDownloadMetadata() async {
    metadataReads++;
    return const {};
  }
}

Future<void> _waitForDownloadCount(ProviderContainer container, int expected) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    if ((container.read(downloadsProvider).value?.length ?? -1) == expected) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('Expected $expected visible downloads; got ${container.read(downloadsProvider).value?.length}');
}

final class _ArchiveSupportPaths extends PathProviderPlatform {
  _ArchiveSupportPaths(this.root);

  final String root;
  final initialProjection = Completer<void>();
  int reads = 0;

  @override
  Future<String?> getApplicationSupportPath() async {
    reads++;
    if (reads == 2) initialProjection.complete();
    return root;
  }
}

final class _DownloadMetadataStorage extends MemoryStorageService {
  final Map<String, Map<String, dynamic>> metadata = {};
  bool reuseMetadataMap = false;
  Future<void> Function()? beforeRead;

  @override
  Future<Map<String, Map<String, dynamic>>> getAllDownloadMetadata() async {
    await beforeRead?.call();
    return reuseMetadataMap
        ? metadata
        : Map<String, Map<String, dynamic>>.from(metadata);
  }

  @override
  Future<void> removeDownloadMetadata(String taskId) async {
    metadata.remove(taskId);
  }

  @override
  Future<bool> removeDownloadMetadataIfUnchanged(String taskId, Map<String, dynamic> expected) async {
    if (!const DeepCollectionEquality().equals(metadata[taskId], expected)) return false;
    metadata.remove(taskId);
    return true;
  }
}

final class _ReaddGateway implements BackgroundDownloaderGateway {
  _ReaddGateway({this.cancelGate, this.cancelAccepted = true});
  final Future<void>? cancelGate;
  final bool cancelAccepted;
  final Map<String, _ReaddHandle> handles = {};

  @override
  Future<void> initialize() async {}

  @override
  Future<DownloadTransportHandle> start(DownloadTaskSpecV2 spec) async {
    final handle = _ReaddHandle(spec.taskId, cancelGate: cancelGate, cancelAccepted: cancelAccepted);
    handles[spec.taskId] = handle;
    return handle;
  }

  @override
  Future<DownloadTransportHandle?> attach(String taskId) async => handles[taskId];

  @override
  Future<List<DownloadTransportHandle>> rehydrate() async => handles.values.toList();

  @override
  Future<void> removeTracking(String taskId) async {
    handles.remove(taskId);
  }
}

final class _RecordingDownloadProgressObserver
    implements DownloadPresentationObserverV2 {
  final List<DownloadTransportSnapshot> seen = [];

  @override
  Future<void> observe(
    LogicalDownloadRecordV2 record,
    DownloadTransportSnapshot snapshot,
  ) async {
    seen.add(snapshot);
  }

  @override
  Future<void> dispose() async {}
}

final class _ReaddHandle implements DownloadTransportHandle {
  _ReaddHandle(this.taskId, {this.cancelGate, this.cancelAccepted = true}) : _current = DownloadTransportSnapshot(
    taskId: taskId,
    status: DownloadTransportStatus.running,
    progress: 0,
  );

  @override
  final String taskId;

  final Future<void>? cancelGate;
  final bool cancelAccepted;
  DownloadTransportSnapshot _current;
  final StreamController<DownloadTransportSnapshot> _changes =
      StreamController<DownloadTransportSnapshot>.broadcast(sync: true);

  @override
  DownloadTransportSnapshot get current => _current;

  @override
  Stream<DownloadTransportSnapshot> get snapshots => _changes.stream;

  void emitCurrent() => _changes.add(_current);

  void emitTelemetry({
    double? speed,
    Duration? eta,
    DownloadTransportStatus? status,
    int? transferredBytes,
    int? totalBytes,
    int? completedPages,
    int? totalPages,
    int? connections,
    DownloadFailureCategory? failureCategory,
    String? failureMessage,
  }) {
    final before = _current;
    _current = DownloadTransportSnapshot(
      taskId: taskId,
      status: status ?? before.status,
      progress: before.progress,
      transferredBytes: transferredBytes ?? before.transferredBytes,
      totalBytes: totalBytes ?? before.totalBytes,
      completedPages: completedPages ?? before.completedPages,
      totalPages: totalPages ?? before.totalPages,
      configuredConnections: before.configuredConnections,
      activeConnections: connections ?? before.activeConnections,
      networkSpeedMBps: speed ?? before.networkSpeedMBps,
      timeRemaining: eta ?? before.timeRemaining,
      failureCategory: failureCategory ?? before.failureCategory,
      failureMessage: failureMessage ?? before.failureMessage,
    );
    emitCurrent();
  }

  void setProgress(double value) {
    _current = DownloadTransportSnapshot(
      taskId: taskId,
      status: DownloadTransportStatus.running,
      progress: value,
    );
    emitCurrent();
  }

  void expireSource() {
    _current = DownloadTransportSnapshot(
      taskId: taskId,
      status: DownloadTransportStatus.failed,
      progress: 0.25,
      failureCategory: DownloadFailureCategory.sourceExpired,
    );
    _changes.add(_current);
  }

  @override
  Future<bool> pause() async => true;

  @override
  Future<bool> resume() async => true;

  @override
  Future<bool> cancel() async {
    if (cancelGate != null) await cancelGate;
    if (!cancelAccepted) return false;
    _current = DownloadTransportSnapshot(
      taskId: taskId,
      status: DownloadTransportStatus.canceled,
      progress: 0,
    );
    _changes.add(_current);
    return true;
  }
}
