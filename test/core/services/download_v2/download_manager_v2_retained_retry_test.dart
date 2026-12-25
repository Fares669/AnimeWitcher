import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'download_v2_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late _Gateway gateway;
  late InMemoryLogicalDownloadStoreV2 store;
  late StaticSourceResolverV2 source;
  late DownloadManagerV2 manager;

  DownloadManagerV2 newManager() => DownloadManagerV2(
    store: store,
    gateway: gateway,
    sourceResolver: source,
    maxConcurrentDownloads: () => 1,
  );
  DownloadStartRequestV2 request(String episode) => DownloadStartRequestV2(
    logicalId: logicalDownloadIdFor(
      animeId: 'fixture',
      episodeKey: episode,
      variantKey: 'v1',
    ),
    mediaId: 'fixture',
    unitKey: episode,
    variantKey: 'v1',
    destinationPath: '${root.path}/$episode.mp4',
    sourceDescriptor: const {},
    expectedBytes: 100,
    allowPause: true,
    parallelChunks: 4,
    retries: 0,
  );
  Future<void> until(FutureOr<bool> Function() condition) async {
    for (var i = 0; i < 200; i++) {
      if (await condition()) return;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    fail('State failed to settle');
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('aw-retained-retry-');
    gateway = _Gateway();
    store = InMemoryLogicalDownloadStoreV2();
    source = StaticSourceResolverV2(expectedBytes: 100);
    manager = newManager();
    await manager.initialize();
  });

  tearDown(() async {
    await manager.dispose();
    for (final wire in gateway.wires.values) {
      await wire.events.close();
    }
    await root.delete(recursive: true);
  });

  Future<_Wire> failed(String episode, {bool retained = true}) async {
    final req = request(episode);
    await manager.start(req);
    final handle = gateway.wires[taskIdForGeneration(req.logicalId, 1)]!;
    handle.emit(
      DownloadTransportStatus.failed,
      category: retained
          ? DownloadFailureCategory.retainedCheckpoint
          : DownloadFailureCategory.transport,
    );
    await until(
      () async =>
          (await store.get(req.logicalId))?.intent == DownloadUserIntent.failed,
    );
    return handle;
  }

  test(
    'explicit Retry keeps the physical prefix and exact id/generation',
    () async {
      final req = request('a');
      final old = await failed('a');
      final oldDigest = sha256.convert(await old.prefix.readAsBytes());
      final retry = await manager.retry(req.logicalId);
      expect(retry.taskId, old.taskId);
      expect(retry.status, DownloadTransportStatus.running);
      expect(gateway.starts, 1);
      expect(gateway.removals, 0);
      expect(old.cancels, 0);
      expect(old.resumes, 1);
      final after = await old.prefix.readAsBytes();
      expect(sha256.convert(after.take(40).toList()), oldDigest);
      expect(after.length, 50);
      final row = await store.get(req.logicalId);
      expect(row?.generation, 1);
      expect(row?.failureCategory, DownloadFailureCategory.retainedCheckpoint);
    },
  );

  test(
    'missing or invalid proof refuses without canceling or restarting',
    () async {
      final req = request('b');
      final old = await failed('b');
      old.proof = false;
      expect(
        (await manager.retry(req.logicalId)).status,
        DownloadTransportStatus.failed,
      );
      expect(old.resumes, 0);
      expect(gateway.starts, 1);
      await manager.dispose();
      gateway.wires.remove(old.taskId);
      manager = newManager();
      await manager.initialize();
      expect(
        (await manager.retry(req.logicalId)).status,
        DownloadTransportStatus.failed,
      );
      expect((await store.get(req.logicalId))?.taskId, old.taskId);
      expect(gateway.starts, 1);
      expect(await old.prefix.length(), 40);
      await old.events.close();
    },
  );

  test(
    'repeat invalid-source Retry parks the same generation, never loops',
    () async {
      final req = request('c');
      final old = await failed('c');
      old.invalidSource = true;
      final before = await old.prefix.readAsBytes();
      for (var i = 0; i < 3; i++) {
        await manager.retry(req.logicalId);
        await until(
          () async =>
              (await store.get(req.logicalId))?.intent ==
              DownloadUserIntent.failed,
        );
        expect(old.resumes, i + 1);
        expect(await old.prefix.readAsBytes(), before);
        expect((await store.get(req.logicalId))?.generation, 1);
        expect(
          (await store.get(req.logicalId))?.failureCategory,
          DownloadFailureCategory.retainedCheckpoint,
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(old.resumes, 3);
      expect(gateway.starts, 1);
      expect(old.cancels, 0);
      // Only the explicit distinct Restart can abandon this checkpoint.
      await manager.restart(req.logicalId);
      expect(gateway.starts, 2);
      expect((await store.get(req.logicalId))?.generation, 2);
    },
  );

  test('Retry respects admission and promotes old generation after another completes', () async {
    final req = request('d');
    final old = await failed('d');
    final other = request('other');
    await manager.start(other);
    final otherWire = gateway.wires[taskIdForGeneration(other.logicalId, 1)]!;
    expect(
      (await manager.retry(req.logicalId)).status,
      DownloadTransportStatus.queued,
    );
    expect((await store.get(req.logicalId))?.awaitingAdmission, true);
    expect(old.resumes, 0);
    await otherWire.complete();
    await until(() => old.resumes == 1);
    expect(gateway.starts, 2);
    expect((await store.get(req.logicalId))?.generation, 1);
    expect((await store.get(req.logicalId))?.awaitingAdmission, false);
  });

  test('queued retained Retry can still be paused before promotion', () async {
    final req = request('parked');
    final old = await failed('parked');
    final other = request('other');
    await manager.start(other);
    final otherWire = gateway.wires[taskIdForGeneration(other.logicalId, 1)]!;
    await manager.retry(req.logicalId);
    expect(
      (await manager.pause(req.logicalId))?.status,
      DownloadTransportStatus.paused,
    );
    await otherWire.complete();
    await until(
      () async => (await store.get(other.logicalId))?.completedAtMillis != null,
    );
    expect(old.resumes, 0);
    expect(await old.prefix.length(), 40);
    expect((await store.get(req.logicalId))?.intent, DownloadUserIntent.paused);
    await manager.resume(req.logicalId);
    expect(old.resumes, 1);
    expect((await store.get(req.logicalId))?.generation, 1);
  });

  test(
    'delete of queued exact Retry never resurrects saved ownership',
    () async {
      final req = request('e');
      final old = await failed('e');
      final other = request('other');
      await manager.start(other);
      final otherWire = gateway.wires[taskIdForGeneration(other.logicalId, 1)]!;
      await manager.retry(req.logicalId);
      await manager.delete(req.logicalId);
      await otherWire.complete();
      await until(
        () async =>
            (await store.get(other.logicalId))?.completedAtMillis != null,
      );
      expect(await store.get(req.logicalId), isNull);
      expect(old.resumes, 0);
      expect(gateway.starts, 2);
    },
  );

  test(
    'acknowledged Retry cannot reuse stale failed snapshot or submit duplicate',
    () async {
      final req = request('f');
      final old = await failed('f');
      old.deferStatus = true;
      expect(
        (await manager.retry(req.logicalId)).status,
        DownloadTransportStatus.held,
      );
      await manager.retry(req.logicalId);
      expect(old.resumes, 1);
      old.emit(
        DownloadTransportStatus.failed,
        category: DownloadFailureCategory.transport,
      );
      await until(
        () async =>
            (await store.get(req.logicalId))?.intent ==
            DownloadUserIntent.failed,
      );
      expect(
        (await store.get(req.logicalId))?.failureCategory,
        DownloadFailureCategory.retainedCheckpoint,
      );
      expect(old.cancels, 0);
    },
  );

  test('copied terminal getters and non-status replay cannot settle an accepted Retry', () async {
    final req = request('copied-terminal');
    final old = await failed('copied-terminal');
    old.copyOnRead = true;
    old.deferStatus = true;
    await manager.retry(req.logicalId);
    // A polling read produces a distinct object, and progress/hold replay
    // may emit it, but neither constitutes a fresh native status event.
    await Future<void>.delayed(const Duration(milliseconds: 20));
    old.events.add(old.current);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect((await store.get(req.logicalId))?.intent, DownloadUserIntent.active);
    expect(
      manager.snapshotFor(req.logicalId)?.status,
      DownloadTransportStatus.held,
    );
    await File(req.destinationPath)
        .writeAsBytes(List.filled(100, 9), flush: true);
    await manager.retry(req.logicalId);
    expect(old.resumes, 1);
    expect(
      (await store.get(req.logicalId))?.completedAtMillis,
      isNull,
      reason: 'file size alone cannot attest a new attempt completion',
    );
    await old.complete();
    await until(
      () async => (await store.get(req.logicalId))?.completedAtMillis != null,
    );
    expect(
      manager.snapshotFor(req.logicalId)?.status,
      DownloadTransportStatus.complete,
    );
  });

  test('completion-before-ACK is verified without accepting a stale terminal replay', () async {
    final req = request('before-ack');
    final old = await failed('before-ack');
    old.copyOnRead = true;
    old.deferStatus = true;
    final acknowledgement = Completer<bool>();
    old.acknowledgement = acknowledgement;
    final attempt = manager.retry(req.logicalId);
    await until(() => old.resumes == 1);
    old.events.add(old.current); // stale progress-only replay while ACK pending
    await old.complete(); // actual native completion precedes method response
    acknowledgement.complete(true);
    await attempt;
    await until(
      () async => (await store.get(req.logicalId))?.completedAtMillis != null,
    );
    expect((await store.get(req.logicalId))?.taskId, old.taskId);
    expect(old.resumes, 1);
    expect(
      manager.snapshotFor(req.logicalId)?.status,
      DownloadTransportStatus.complete,
    );
  });

  test('delayed ACK accepts only a genuine failed status, not a copied old failure', () async {
    final req = request('delayed-ack');
    final old = await failed('delayed-ack');
    old.copyOnRead = true;
    old.deferStatus = true;
    final ack = Completer<bool>();
    old.acknowledgement = ack;
    final attempt = manager.retry(req.logicalId);
    await until(() => old.resumes == 1);
    old.events.add(old.current);
    ack.complete(true);
    await attempt;
    old.events.add(old.current);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect((await store.get(req.logicalId))?.intent, DownloadUserIntent.active);
    expect(
      manager.snapshotFor(req.logicalId)?.status,
      DownloadTransportStatus.held,
    );
    old.emit(
      DownloadTransportStatus.failed,
      category: DownloadFailureCategory.retainedCheckpoint,
    );
    await until(
      () async =>
          (await store.get(req.logicalId))?.intent == DownloadUserIntent.failed,
    );
    expect((await store.get(req.logicalId))?.generation, 1);
  });

  test('active retained Retry after restart parks a failed owner without a fresh generation', () async {
    final req = request('g');
    final old = await failed('g');
    final row = (await store.get(req.logicalId))!;
    await store.put(row.copyWith(intent: DownloadUserIntent.active));
    await manager.dispose();
    manager = newManager();
    await manager.initialize();
    expect((await store.get(req.logicalId))?.intent, DownloadUserIntent.failed);
    expect((await store.get(req.logicalId))?.generation, 1);
    expect(gateway.starts, 1);
    expect(old.resumes, 0);
    expect(await old.prefix.length(), 40);
  });

  test(
    'ordinary unrelated failure with no resume requirement still retries fresh',
    () async {
      final req = request('h');
      final old = await failed('h', retained: false);
      final result = await manager.retry(req.logicalId);
      expect(result.taskId, isNot(old.taskId));
      expect(gateway.starts, 2);
      expect((await store.get(req.logicalId))?.generation, 2);
    },
  );
}

final class _Gateway implements BackgroundDownloaderGateway {
  final wires = <String, _Wire>{};
  int starts = 0;
  int removals = 0;
  @override
  Future<void> initialize() async {}
  @override
  Future<DownloadTransportHandle?> attach(String taskId) async => wires[taskId];
  @override
  Future<List<DownloadTransportHandle>> rehydrate() async =>
      wires.values.toList();
  @override
  Future<void> removeTracking(String taskId) async {
    removals++;
  }

  @override
  Future<DownloadTransportHandle> start(DownloadTaskSpecV2 spec) async {
    starts++;
    final wire = _Wire(spec);
    await wire.prefix.writeAsBytes(List.generate(40, (i) => i), flush: true);
    wires[spec.taskId] = wire;
    return wire;
  }
}

final class _Wire
    implements
        DownloadTransportHandle,
        RetainedCheckpointRetryTransportV2,
        RetainedRetryStatusClockV2 {
  _Wire(this.spec) {
    emit(DownloadTransportStatus.running);
  }
  final DownloadTaskSpecV2 spec;
  final events = StreamController<DownloadTransportSnapshot>.broadcast(
    sync: true,
  );
  File get prefix => File('${spec.destinationPath}.${spec.taskId}.prefix');
  bool proof = true,
      invalidSource = false,
      deferStatus = false,
      copyOnRead = false;
  Completer<bool>? acknowledgement;
  int _revision = 0;
  @override
  int get exactStatusRevision => _revision;
  int resumes = 0, cancels = 0;
  late DownloadTransportSnapshot state;
  @override
  String get taskId => spec.taskId;
  @override
  DownloadTransportSnapshot get current => !copyOnRead
      ? state
      : DownloadTransportSnapshot(
          taskId: state.taskId,
          status: state.status,
          progress: state.progress,
          transferredBytes: state.transferredBytes,
          totalBytes: state.totalBytes,
          failureCategory: state.failureCategory,
          failureMessage: state.failureMessage,
        );
  @override
  Stream<DownloadTransportSnapshot> get snapshots => events.stream;
  @override
  Future<bool> canRetryRetainedCheckpoint() async =>
      proof && await prefix.length() >= 40;
  @override
  Future<bool> resume() async {
    resumes++;
    if (deferStatus) return acknowledgement?.future ?? true;
    if (invalidSource) {
      emit(
        DownloadTransportStatus.failed,
        category: DownloadFailureCategory.transport,
      );
      return true;
    }
    await prefix.writeAsBytes(
      List.generate(10, (i) => 40 + i),
      mode: FileMode.append,
      flush: true,
    );
    emit(DownloadTransportStatus.running);
    return true;
  }

  @override
  Future<bool> pause() async {
    emit(DownloadTransportStatus.paused);
    return true;
  }

  @override
  Future<bool> cancel() async {
    cancels++;
    emit(DownloadTransportStatus.canceled);
    return true;
  }

  void emit(
    DownloadTransportStatus status, {
    DownloadFailureCategory? category,
  }) {
    _revision++;
    final length = prefix.existsSync() ? prefix.lengthSync() : 0;
    state = DownloadTransportSnapshot(
      taskId: taskId,
      status: status,
      progress: status == DownloadTransportStatus.complete ? 1 : length / 100,
      transferredBytes: status == DownloadTransportStatus.complete
          ? 100
          : length,
      totalBytes: 100,
      failureCategory: category,
    );
    events.add(state);
  }

  Future<void> complete() async {
    await File(spec.destinationPath)
        .writeAsBytes(List.generate(100, (i) => i), flush: true);
    emit(DownloadTransportStatus.complete);
  }
}
