import 'dart:io';

import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_persistent_storage_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/download_persistence_worker.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'download_v2_test_support.dart';

final class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationDocumentsPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

const _total = 16 * 1024 * 1024;
const _reported = (
  progress: .375,
  transferredBytes: 6 * 1024 * 1024,
  totalBytes: _total,
);

DownloadLogicalId _logical(String label) =>
    logicalDownloadIdFor(animeId: label, episodeKey: '1', variantKey: '720p');

ParallelDownloadTask _task(
  String label, {
  int generation = 1,
  int chunks = 4,
}) => ParallelDownloadTask(
  taskId: taskIdForGeneration(_logical(label), generation),
  url: 'https://example.invalid/$label',
  filename: '$label.mp4',
  chunks: chunks,
  group: kDownloadV2PackageGroup,
  allowPause: true,
);

final class _Fixture {
  _Fixture(this.root, this.previousPaths, this.worker, this.store, this.pkg);

  final Directory root;
  final PathProviderPlatform previousPaths;
  final DownloadPersistenceWorker worker;
  final DownloadPersistentStorageV2 store;
  final FileDownloader pkg;

  static Future<_Fixture> open() async {
    final root = await Directory.systemTemp.createTemp('aw-cold-bytes-');
    final previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    final worker = DownloadPersistenceWorker.forDirectory(
      '${root.path}/store',
      documentsDirectory: root.path,
    );
    final store = DownloadPersistentStorageV2(worker: worker);
    final pkg = FileDownloader(persistentStorage: store);
    final fixture = _Fixture(root, previousPaths, worker, store, pkg);
    await pkg.ready;
    await pkg.trackTasks();
    return fixture;
  }

  Future<void> save(
    DownloadTask task, {
    TaskStatus status = TaskStatus.paused,
    double progress = .375,
    int size = _total,
  }) => store.storeTaskRecord(TaskRecord(task, status, progress, size));

  PackageBackgroundDownloaderGateway openGateway() =>
      PackageBackgroundDownloaderGateway(
        downloader: pkg,
        isIOS: () => false,
        initializePackage: () async {},
      );

  Future<void> dispose() async {
    await pkg.trackTasksInGroup(kDownloadV2PackageGroup);
    pkg.destroy();
    pkg.database.destroy();
    await worker.close();
    PathProviderPlatform.instance = previousPaths;
    await root.delete(recursive: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // FileDownloader is a process singleton; destroy does not reset its
  // constructor. Keep one real private database for the file, and isolate
  // test records and transfer listeners between independent controls.
  late _Fixture f;
  setUpAll(() async {
    f = await _Fixture.open();
  });
  tearDown(() async {
    await f.pkg.transfers.clear(cancelActive: false);
    await f.pkg.database.deleteAllRecords(group: kDownloadV2PackageGroup);
    await f.pkg.resetUpdates();
  });
  tearDownAll(() async {
    await f.dispose();
  });

  test('cold package records restore last-reported paused byte metrics before any network update, not owned prefix credit', () async {
    final rehydrated = _task('rehydrate');
    final attached = _task('attach');
    final wrongRequest = _task('wrong-request');
    final wrongWidth = _task('wrong-width');
    final wrongStatus = _task('wrong-status');
    final wrongProgress = _task('wrong-progress');
    final wrongTotal = _task('wrong-total');
    final invalidIdentity = _task('invalid')
        .copyWith(taskId: 'aw_v2_cold_byte_metric_g1');
    for (final task in [
      rehydrated,
      attached,
      wrongRequest,
      wrongWidth,
      wrongStatus,
      wrongProgress,
      wrongTotal,
      invalidIdentity,
    ]) {
      await f.save(task);
    }
    // Package handles may already be present before creation of a cold
    // gateway. Their cached progress/size can disagree with the exact row.
    await f.pkg.transfers.rehydrateFromDatabase();
    await f.save(
      wrongRequest.copyWith(url: 'https://example.invalid/replaced'),
    );
    await f.save(_task('wrong-width', chunks: 8));
    await f.save(wrongStatus, status: TaskStatus.running);
    await f.save(wrongProgress, progress: .5);
    await f.save(wrongTotal, size: _total * 2);
    expect(
      f.pkg.transfers.forId(wrongRequest.taskId)?.task.url,
      wrongRequest.url,
    );
    expect(
      f.pkg.transfers.forId(wrongStatus.taskId)?.status,
      TaskStatus.paused,
    );
    expect(f.pkg.transfers.forId(wrongProgress.taskId)?.progress, .375);

    final gateway = f.openGateway();
    final first = (await gateway.attach(attached.taskId))!;
    final handles = {
      for (final handle in await gateway.rehydrate()) handle.taskId: handle,
    };
    // Both exact DB attach and cold rehydrate retain the original 6/16 MiB
    // presentation value; neither a file nor a native receipt is present.
    for (final task in [attached, rehydrated]) {
      final handle = handles[task.taskId]!;
      expect(handle.current.status, DownloadTransportStatus.paused);
      expect(handle.current.progress, .375);
      expect(handle.current.reportedPausedMetrics, _reported);
      expect(handle.current.transferredBytes, isNull);
      expect(handle.current.totalBytes, isNull);
      expect(
        (await gateway.attach(task.taskId))?.current.reportedPausedMetrics,
        _reported,
      );
    }
    expect(identical(first, handles[attached.taskId]), true);
    for (final task in [
      wrongRequest,
      wrongWidth,
      wrongStatus,
      wrongProgress,
      wrongTotal,
      invalidIdentity,
    ]) {
      final handle = handles[task.taskId]!;
      expect(
        handle.current.reportedPausedMetrics,
        isNull,
        reason: 'mismatched record cannot seed display: ${task.taskId}',
      );
      expect(handle.current.transferredBytes, isNull);
    }
    expect(await gateway.attach(_task('attach', generation: 2).taskId), isNull);

    final latest = first.snapshots.first;
    final transfer = f.pkg.transfers.forId(attached.taskId)!;
    transfer.updateStatus(TaskStatusUpdate(attached, TaskStatus.running));
    expect(
      (await latest.timeout(const Duration(seconds: 5))).reportedPausedMetrics,
      isNull,
    );
    expect(first.current.reportedPausedMetrics, isNull);
    expect(first.current.transferredBytes, isNull);
    final live = first.snapshots.first;
    transfer.updateProgress(TaskProgressUpdate(attached, .5, _total));
    expect(
      (await live.timeout(const Duration(seconds: 5))).transferredBytes,
      _total ~/ 2,
    );
    expect(first.current.reportedPausedMetrics, isNull);
  });

  for (final desktop in [false, true]) {
    test(
      'cold paused manager ${desktop ? 'revokes report when physical proof rejects' : 'preserves display hint when physical proof is unsupported'}',
      () async {
        final oldPlatform = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = desktop
            ? (Platform.isMacOS
                  ? TargetPlatform.macOS
                  : Platform.isWindows
                  ? TargetPlatform.windows
                  : TargetPlatform.linux)
            : TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = oldPlatform);

        final label = desktop ? 'manager-desktop' : 'manager-unsupported';
        final task = _task(label);
        await f.save(task);
        final logical = InMemoryLogicalDownloadStoreV2();
        final id = _logical(label);
        await logical.put(
          LogicalDownloadRecordV2(
            schemaVersion: kLogicalDownloadSchemaVersionV2,
            logicalId: id,
            mediaId: label,
            unitKey: '1',
            variantKey: '720p',
            generation: 1,
            taskId: task.taskId,
            intent: DownloadUserIntent.paused,
            destinationPath: '${f.root.path}/${task.filename}',
            sourceDescriptor: const {},
            updatedAtMillis: 1,
            parallelChunks: 4,
          ),
        );
        final gateway = f.openGateway();
        final owner = (await gateway.attach(task.taskId))!;
        expect(owner.current.reportedPausedMetrics, _reported);
        final manager = DownloadManagerV2(
          store: logical,
          gateway: gateway,
          sourceResolver: StaticSourceResolverV2(),
        );
        addTearDown(manager.dispose);
        await manager.initialize();
        final snapshot = manager.snapshotFor(id)!;
        expect(snapshot.status, DownloadTransportStatus.paused);
        expect(snapshot.transferredBytes, isNull);
        expect(snapshot.totalBytes, isNull);
        expect(snapshot.reportedPausedMetrics, desktop ? isNull : _reported);
        expect(
          owner.current.reportedPausedMetrics,
          desktop ? isNull : _reported,
        );
        // The exact paused record remains; no physical byte count was invented
        // and no replacement transfer was launched by presentation.
        expect(
          (await f.pkg.database.recordForId(task.taskId))?.status,
          TaskStatus.paused,
        );
        expect(await File('${f.root.path}/${task.filename}').exists(), false);
      },
    );
  }
}
