import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/download_persistence_worker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'download_v2_test_support.dart';

void require(bool value, String reason) {
  if (!value) throw StateError(reason);
}

class Wire implements DownloadTransportHandle {
  Wire(this.taskId, this.file);
  @override
  final String taskId;
  final File file;
  final events = StreamController<DownloadTransportSnapshot>.broadcast(
    sync: true,
  );
  DownloadTransportStatus status = DownloadTransportStatus.running;
  int transferred = 12;
  int resumeCalls = 0;
  @override
  DownloadTransportSnapshot get current => DownloadTransportSnapshot(
    taskId: taskId,
    status: status,
    progress: transferred / 60,
    transferredBytes: transferred,
    totalBytes: 60,
  );
  @override
  Stream<DownloadTransportSnapshot> get snapshots => events.stream;
  @override
  Future<bool> pause() async {
    status = DownloadTransportStatus.paused;
    events.add(current);
    return true;
  }

  @override
  Future<bool> resume() async {
    resumeCalls++;
    final existing = await file.readAsBytes();
    require(
      existing.length == transferred && existing.take(12).every((x) => x == 23),
      'invalid real checkpoint prefix',
    );
    await file.writeAsBytes(const [42], mode: FileMode.append, flush: true);
    transferred++;
    status = DownloadTransportStatus.running;
    events.add(current);
    return true;
  }

  @override
  Future<bool> cancel() async {
    status = DownloadTransportStatus.canceled;
    events.add(current);
    return true;
  }
}

class Gateway implements BackgroundDownloaderGateway {
  final wires = <String, Wire>{};
  int starts = 0;
  @override
  Future<void> initialize() async {}
  @override
  Future<DownloadTransportHandle?> attach(String id) async => wires[id];
  @override
  Future<List<DownloadTransportHandle>> rehydrate() async =>
      wires.values.toList();
  @override
  Future<void> removeTracking(String id) async {}
  @override
  Future<DownloadTransportHandle> start(DownloadTaskSpecV2 spec) async {
    starts++;
    final wire = Wire(spec.taskId, File(spec.destinationPath));
    await wire.file.writeAsBytes(
      List<int>.filled(wire.transferred, 23),
      flush: true,
    );
    wires[spec.taskId] = wire;
    return wire;
  }
}

Future<void> exercise(
  int siblings, {
  bool relativeTail = false,
  bool retarget = false,
}) async {
  final dir = await Directory.systemTemp.createTemp('aw-exact-desktop-resume-');
  final worker = DownloadPersistenceWorker.forDirectory('${dir.path}/hive');
  final store = HiveLogicalDownloadStoreV2(worker: worker);
  final gateway = Gateway();
  final resolver = StaticSourceResolverV2(expectedBytes: 60);
  final manager = DownloadManagerV2(
    store: store,
    gateway: gateway,
    sourceResolver: resolver,
    maxConcurrentDownloads: () => 4,
  );
  final id = logicalDownloadIdFor(
    animeId: 'save-fixture',
    episodeKey: 'primary',
    variantKey: 'v',
  );
  final path = '${dir.path}/primary.mp4';
  final task = taskIdForGeneration(id, 1);
  try {
    await manager.initialize();
    await manager.start(
      DownloadStartRequestV2(
        logicalId: id,
        mediaId: 'save-fixture',
        unitKey: 'primary',
        variantKey: 'v',
        destinationPath: path,
        sourceDescriptor: const {},
        allowPause: true,
        retries: 1,
        parallelChunks: 1,
        expectedBytes: 60,
      ),
    );
    await manager.pause(id, expectedTaskId: task);
    final wire = gateway.wires[task]!;
    for (var i = 0; i < siblings; i++) {
      final otherId = logicalDownloadIdFor(
        animeId: 'save-fixture',
        episodeKey: 'neighbor-$i',
        variantKey: 'v',
      );
      await store.put(
        LogicalDownloadRecordV2(
          schemaVersion: kLogicalDownloadSchemaVersionV2,
          logicalId: otherId,
          mediaId: 'save-fixture',
          unitKey: 'neighbor-$i',
          variantKey: 'v',
          generation: 1,
          taskId: taskIdForGeneration(otherId, 1),
          intent: DownloadUserIntent.paused,
          destinationPath: relativeTail && i == siblings - 1
              ? p.relative('${dir.path}/relative-neighbor-$i.mp4')
              : '${dir.path}/neighbor-$i.mp4',
          sourceDescriptor: const {},
          expectedBytes: 60,
          awaitingAdmission: true,
          updatedAtMillis: i + 1,
          enqueuedAtMillis: i + 1,
        ),
      );
    }
    await manager.reconcileAdmission();
    final list = (await store.all()).where((r) => r.logicalId != id).toList();
    Link? alias;
    LogicalDownloadRecordV2? old;
    if (retarget) {
      old = list.last;
      alias = Link('${dir.path}/alias-tail.mp4');
      final harmless = await File('${dir.path}/harmless.mp4').writeAsBytes([1]);
      await alias.create(harmless.path);
      await store.put(old.copyWith(destinationPath: alias.path));
    }
    final result = await manager.resume(id, expectedTaskId: task);
    require(
      result.taskId == task && result.status == DownloadTransportStatus.running,
      'existing Resume did not acknowledge running',
    );
    require(wire.resumeCalls == 1, 'expected one accepted existing Resume');
    require(
      gateway.starts == 1 && resolver.calls == 1,
      'fresh source or new generation',
    );
    require(
      (await store.get(id))?.taskId == task &&
          (await store.get(id))?.generation == 1,
      'durable generation changed',
    );
    final after = await wire.file.readAsBytes();
    require(
      after.length == 13 &&
          after.last == 42 &&
          after.take(12).every((x) => x == 23),
      'checked bytes not continued at exact prefix',
    );
    if (alias != null && old != null) {
      await manager.pause(id, expectedTaskId: task);
      await manager.reconcileAdmission();
      await alias.delete();
      await alias.create(wire.file.path);
      Object? failure;
      try {
        await manager.resume(id, expectedTaskId: task);
      } catch (error) {
        failure = error;
      }
      require(
        failure is StateError &&
            failure.toString().contains(old.logicalId.value),
        'fresh second command must see retargeted later batch alias: $failure',
      );
      require(
        wire.resumeCalls == 1,
        'native Resume accepted a fresh retargeted conflict',
      );
      require(
        (await store.get(id))?.intent == DownloadUserIntent.paused,
        'rejected conflict changed paused intent',
      );
      require(
        (await wire.file.readAsBytes()).join(',') == after.join(','),
        'rejected conflict changed saved bytes',
      );
      await alias.delete();
      await alias.create('${dir.path}/missing-subtree/dangling.mp4');
      final collision = list.first;
      final earlier = Link('${dir.path}/earlier-conflict.mp4');
      await earlier.create(wire.file.path);
      await store.put(collision.copyWith(destinationPath: earlier.path));
      failure = null;
      try {
        await manager.resume(id, expectedTaskId: task);
      } catch (error) {
        failure = error;
      }
      require(
        failure is StateError &&
            failure.toString().contains(collision.logicalId.value),
        'earlier conflict lost before later batch error: $failure',
      );
      await earlier.delete();
      await earlier.create('${dir.path}/earlier-dangling.mp4');
      await alias.delete();
      await alias.create(wire.file.path);
      failure = null;
      try {
        await manager.resume(id, expectedTaskId: task);
      } catch (error) {
        failure = error;
      }
      require(
        failure is FileSystemException,
        'earlier real path error must win before later conflict: $failure',
      );
      require(
        wire.resumeCalls == 1 &&
            (await wire.file.readAsBytes()).join(',') == after.join(','),
        'rejected ordered path errors mutated writer or saved bytes',
      );
    }
  } finally {
    await manager.dispose();
    for (final wire in gateway.wires.values) {
      await wire.events.close();
    }
    await worker.close();
    await dir.delete(recursive: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'explicit Resume preserves its saved bytes around the batching bound',
    () async {
      await exercise(7);
      await exercise(8);
    },
  );
  test('mixed relative siblings preserve the exact active download', () async {
    await exercise(33, relativeTail: true);
  });
  test(
    'each explicit Resume rechecks its later batch and preserves first error order',
    () => exercise(33, retarget: true),
    skip: Platform.isWindows,
  );
}
