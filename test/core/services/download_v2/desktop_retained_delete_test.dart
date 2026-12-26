import 'dart:io';

import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_persistent_storage_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/download_persistence_worker.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:background_downloader/src/chunk.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'download_v2_test_support.dart';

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
  test('explicit Delete verifies orphaned exact range receipts after failure, never another generation', () async {
    final root = await Directory.systemTemp.createTemp('aw-retained-delete-');
    final priorPlatform = debugDefaultTargetPlatformOverride;
    final priorPaths = PathProviderPlatform.instance;
    debugDefaultTargetPlatformOverride = Platform.isMacOS
        ? TargetPlatform.macOS
        : Platform.isWindows
        ? TargetPlatform.windows
        : TargetPlatform.linux;
    PathProviderPlatform.instance = _Paths(root.path);
    final nativeRoot = await Directory('${root.path}/private-prefix').create();
    final foreignRoot = await Directory('${root.path}/unowned').create();
    final worker = DownloadPersistenceWorker.forDirectory(
      '${root.path}/store',
      documentsDirectory: root.path,
    );
    final storage = DownloadPersistentStorageV2(worker: worker);
    final pkg = FileDownloader(persistentStorage: storage);
    await pkg.ready;
    await pkg.configure(desktopConfig: (Config.tempFilePath, nativeRoot.path));
    await pkg.trackTasks();
    final logical = HiveLogicalDownloadStoreV2(worker: worker);
    final resolver = StaticSourceResolverV2(expectedBytes: 100);
    final gateway = PackageBackgroundDownloaderGateway(
      downloader: pkg,
      isIOS: () => false,
      initializePackage: () async {},
    );
    DownloadManagerV2 managerFactory() => DownloadManagerV2(
      store: logical,
      gateway: gateway,
      sourceResolver: resolver,
    );
    var manager = managerFactory();
    final id = logicalDownloadIdFor(
      animeId: 'retained',
      episodeKey: 'a',
      variantKey: 'v1',
    );
    final parent = ParallelDownloadTask(
      taskId: taskIdForGeneration(id, 2),
      url: 'http://127.0.0.1:1/fixture',
      filename: 'a.mp4',
      directory: root.path,
      baseDirectory: BaseDirectory.root,
      chunks: 2,
      allowPause: true,
    );
    final stale = parent.copyWith(taskId: taskIdForGeneration(id, 1));
    Chunk child(Task owner, int from, int to, String ch) => Chunk(
      parentTask: owner,
      url: owner.url,
      filename: 'chunk_${ch * 32}',
      fromByte: from,
      toByte: to,
    );
    final a = child(parent, 0, 49, 'a'),
        b = child(parent, 50, 99, 'b'),
        old = child(stale, 0, 49, 'c');
    final aPrefix = File(
      '${nativeRoot.path}/com.bbflight.background_downloader.${'a' * 32}',
    );
    final bPrefix = File(
      '${nativeRoot.path}/com.bbflight.background_downloader.${'b' * 32}',
    );
    final oldPrefix = File(
      '${nativeRoot.path}/com.bbflight.background_downloader.${'c' * 32}',
    );
    final foreign = File(
      '${foreignRoot.path}/com.bbflight.background_downloader.${'d' * 32}',
    );
    final decoy = File(
      '${nativeRoot.path}/com.bbflight.background_downloader.${'e' * 32}',
    );
    Future<ResumeData> receipt(Chunk chunk, File file) async {
      await file.writeAsBytes(
        List.generate(20, (i) => chunk.fromByte + i),
        flush: true,
      );
      return ResumeData(chunk.task, file.path, 20, '"original"');
    }

    try {
      final aRow = await receipt(a, aPrefix), bRow = await receipt(b, bPrefix);
      final oldRow = await receipt(old, oldPrefix);
      await decoy.writeAsBytes(List.filled(20, 255), flush: true);
      final unsafe = await receipt(b, foreign);
      await storage.storeTaskRecord(
        TaskRecord(
          parent,
          TaskStatus.failed,
          .4,
          100,
          TaskResumeException('Desktop range checkpoint: rejected suffix'),
        ),
      );
      await storage.storeResumeData(aRow);
      await storage.storeResumeData(unsafe);
      await storage.storeResumeData(oldRow);
      // No aggregate ResumeData survives (legacy failed parent behavior).
      expect(await storage.retrieveResumeData(parent.taskId), isNull);
      await logical.put(
        LogicalDownloadRecordV2(
          schemaVersion: kLogicalDownloadSchemaVersionV2,
          logicalId: id,
          mediaId: 'retained',
          unitKey: 'a',
          variantKey: 'v1',
          generation: 2,
          taskId: parent.taskId,
          intent: DownloadUserIntent.failed,
          destinationPath: await parent.filePath(),
          sourceDescriptor: const {},
          expectedBytes: 100,
          parallelChunks: 2,
          updatedAtMillis: 1,
          failureCategory: DownloadFailureCategory.retainedCheckpoint,
        ),
      );
      await manager.initialize();
      await expectLater(manager.delete(id), throwsStateError);
      expect((await logical.get(id))?.intent, DownloadUserIntent.canceled);
      expect(
        await aPrefix.exists(),
        true,
        reason: 'validate every candidate before deleting any',
      );
      expect(await foreign.exists(), true);
      expect(await oldPrefix.exists(), true);
      // A second owner claiming the same random prefix is also ambiguous.
      await storage.storeResumeData(bRow);
      await storage.storeResumeData(
        ResumeData(old.task, bPrefix.path, 20, '"original"'),
      );
      await expectLater(manager.delete(id), throwsStateError);
      expect(await bPrefix.exists(), true);
      if (!Platform.isWindows) {
        final alias = await Link('${root.path}/alias-prefix')
            .create(nativeRoot.path);
        await storage.storeResumeData(
          ResumeData(
            old.task,
            '${alias.path}/${bPrefix.path.split(Platform.pathSeparator).last}',
            20,
            '"original"',
          ),
        );
        await expectLater(manager.delete(id), throwsStateError);
        expect(await bPrefix.exists(), true);
      }
      await storage.storeResumeData(oldRow);
      // Re-create the logical manager from its disk-backed records.
      await manager.dispose();
      manager = managerFactory();
      await manager.initialize();
      await manager.delete(id);
      expect(await aPrefix.exists(), false);
      expect(await bPrefix.exists(), false);
      expect(await oldPrefix.exists(), true);
      expect(await decoy.exists(), true);
      expect(await foreign.exists(), true);
      expect(await storage.retrieveResumeData(a.task.taskId), isNull);
      expect(await storage.retrieveResumeData(b.task.taskId), isNull);
      expect(await storage.retrieveResumeData(old.task.taskId), isNotNull);
      expect(await logical.get(id), isNull);
      expect(
        resolver.calls,
        0,
        reason: 'Delete or startup must not create a replacement',
      );
    } finally {
      await manager.dispose();
      pkg.destroy();
      pkg.database.destroy();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await worker.close();
      PathProviderPlatform.instance = priorPaths;
      debugDefaultTargetPlatformOverride = priorPlatform;
      await root.delete(recursive: true);
    }
  }, skip: !(Platform.isLinux || Platform.isMacOS || Platform.isWindows));
}
