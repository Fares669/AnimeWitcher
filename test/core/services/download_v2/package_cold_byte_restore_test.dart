import 'dart:io';
import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_persistent_storage_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/storage/download_persistence_worker.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

final class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override Future<String?> getTemporaryPath() async => root;
  @override Future<String?> getApplicationDocumentsPath() async => root;
  @override Future<String?> getApplicationSupportPath() async => root;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('cold package records restore exact paused byte metrics before any network update', () async {
    final dir = await Directory.systemTemp.createTemp('aw-cold-bytes-');
    final old = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(dir.path);
    final worker = DownloadPersistenceWorker.forDirectory('${dir.path}/store', documentsDirectory: dir.path);
    final store = DownloadPersistentStorageV2(worker: worker);
    final pkg = FileDownloader(persistentStorage: store);
    try {
      await pkg.ready;
      await pkg.trackTasks();
      final task = ParallelDownloadTask(taskId: 'aw_v2_cold_byte_metric_g1', url: 'https://example.invalid/file', filename: 'f', chunks: 4, group: kDownloadV2PackageGroup);
      // Real package database content present before creation of the cold V2 gateway.
      await store.storeTaskRecord(TaskRecord(task, TaskStatus.paused, 0.375, 16 * 1024 * 1024));
      final gateway = PackageBackgroundDownloaderGateway(downloader: pkg, isIOS: () => false, initializePackage: () async {});
      final handle = (await gateway.rehydrate()).singleWhere((h) => h.taskId == task.taskId);
      expect(handle.current.status, DownloadTransportStatus.paused);
      expect(handle.current.transferredBytes, 6 * 1024 * 1024);
      expect(handle.current.totalBytes, 16 * 1024 * 1024);
      expect((await gateway.attach(task.taskId))?.current.transferredBytes, 6 * 1024 * 1024);
    } finally {
      await pkg.trackTasksInGroup(kDownloadV2PackageGroup);
      pkg.destroy(); pkg.database.destroy(); await worker.close();
      PathProviderPlatform.instance = old; await dir.delete(recursive: true);
    }
  });
}
