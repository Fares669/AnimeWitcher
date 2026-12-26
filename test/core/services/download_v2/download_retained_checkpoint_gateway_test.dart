import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_persistent_storage_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/storage/download_persistence_worker.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:background_downloader/src/chunk.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationDocumentsPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('actual package Retry checkpoint proof is bound to its exact files and plan', () async {
    final root = await Directory.systemTemp.createTemp(
      'aw-exact-retained-package-',
    );
    final original = PathProviderPlatform.instance;
    final platform = debugDefaultTargetPlatformOverride;
    PathProviderPlatform.instance = _Paths(root.path);
    debugDefaultTargetPlatformOverride = Platform.isMacOS
        ? TargetPlatform.macOS
        : Platform.isWindows
        ? TargetPlatform.windows
        : TargetPlatform.linux;
    final worker = DownloadPersistenceWorker.forDirectory(
      '${root.path}/state',
      documentsDirectory: root.path,
    );
    final storage = DownloadPersistentStorageV2(worker: worker);
    final pkg = FileDownloader(persistentStorage: storage);
    await pkg.ready;
    await pkg.trackTasks();
    final gateway = PackageBackgroundDownloaderGateway(
      downloader: pkg,
      isIOS: () => false,
      initializePackage: () async {},
    );
    final task = ParallelDownloadTask(
      taskId: 'aw_v2_retained_g1',
      url: 'http://127.0.0.1:1/fixture',
      filename: 'dest.mp4',
      chunks: 2,
      allowPause: true,
    );
    final first =
        Chunk(
            parentTask: task,
            url: task.url,
            filename: 'first.part',
            fromByte: 0,
            toByte: 49,
          )
          ..status = TaskStatus.complete
          ..progress = 1;
    final second =
        Chunk(
            parentTask: task,
            url: task.url,
            filename: 'second.part',
            fromByte: 50,
            toByte: 99,
          )
          ..status = TaskStatus.paused
          ..progress = .4;
    final firstFile = File(await first.task.filePath());
    final prefix = File('${root.path}/second-prefix');
    try {
      await firstFile.writeAsBytes(List.generate(50, (i) => i), flush: true);
      await prefix.writeAsBytes(List.generate(20, (i) => i + 50), flush: true);
      await storage.storeTaskRecord(
        TaskRecord(
          task,
          TaskStatus.failed,
          .7,
          100,
          TaskResumeException('fixture resume refusal'),
        ),
      );
      final saved = ResumeData(task, jsonEncode([first, second]));
      final child = ResumeData(second.task, prefix.path, 20, '"original"');
      await storage.storeResumeData(saved);
      await storage.storeResumeData(child);
      final attached = await gateway.attach(task.taskId);
      final proof = attached as RetainedCheckpointRetryTransportV2;
      expect(await proof.canRetryRetainedCheckpoint(), true);
      await storage.storeResumeData(
        ResumeData(
          second.task.copyWith(url: 'http://127.0.0.1:1/changed'),
          prefix.path,
          20,
          '"original"',
        ),
      );
      expect(await proof.canRetryRetainedCheckpoint(), false);
      await storage.storeResumeData(child);
      await storage.storeResumeData(
        ResumeData(
          Task.createFromJson({...task.toJson(), 'chunks': 4}),
          saved.data,
        ),
      );
      expect(await proof.canRetryRetainedCheckpoint(), false);
      await storage.storeResumeData(saved);
      await storage.storeResumeData(
        ResumeData(task, jsonEncode([first, first])),
      );
      expect(await proof.canRetryRetainedCheckpoint(), false);
      await storage.storeResumeData(saved);
      await firstFile.writeAsBytes([1], flush: true);
      expect(await proof.canRetryRetainedCheckpoint(), false);
      await firstFile.writeAsBytes(List.filled(50, 0), flush: true);
      await prefix.writeAsBytes([50], flush: true);
      expect(await proof.canRetryRetainedCheckpoint(), false);
      await prefix.writeAsBytes(List.filled(20, 8), flush: true);
      await storage.removeResumeData(second.task.taskId);
      expect(await proof.canRetryRetainedCheckpoint(), false);

      final transfer = Transfer(task);
      transfer.updateStatus(
        TaskStatusUpdate(
          task,
          TaskStatus.failed,
          TaskResumeException('no initial data'),
        ),
      );
      expect(
        packageTransportSnapshotForV2(transfer).failureCategory,
        DownloadFailureCategory.transport,
      );
      transfer.updateStatus(
        TaskStatusUpdate(
          task,
          TaskStatus.failed,
          TaskResumeException('Android range checkpoint: refused'),
        ),
      );
      expect(
        packageTransportSnapshotForV2(transfer).failureCategory,
        DownloadFailureCategory.retainedCheckpoint,
      );
      transfer.updateProgress(TaskProgressUpdate(task, .3, 100));
      transfer.updateStatus(
        TaskStatusUpdate(
          task,
          TaskStatus.failed,
          TaskResumeException('validator changed'),
        ),
      );
      expect(
        packageTransportSnapshotForV2(transfer).failureCategory,
        DownloadFailureCategory.retainedCheckpoint,
      );
      transfer.updateStatus(
        TaskStatusUpdate(
          task,
          TaskStatus.failed,
          TaskConnectionException('ordinary error'),
        ),
      );
      expect(
        packageTransportSnapshotForV2(transfer).failureCategory,
        DownloadFailureCategory.transport,
      );
    } finally {
      pkg.destroy();
      pkg.database.destroy();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await worker.close();
      PathProviderPlatform.instance = original;
      debugDefaultTargetPlatformOverride = platform;
      await root.delete(recursive: true);
    }
  }, skip: !(Platform.isLinux || Platform.isMacOS || Platform.isWindows));
}
