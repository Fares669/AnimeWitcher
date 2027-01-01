import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/services/download_v2/download_transport_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/services/download_v2/manga_chapter_transport_v2.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
// The path_provider platform facade is how this fixture keeps file operations
// confined to a temporary fixture on every platform.
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'download_v2_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'opening Downloads visits each recovered task once, not once per row',
    () async {
      final root = await _usePrivatePaths();
      final store = InMemoryLogicalDownloadStoreV2();
      final gateway = _RecoveryGateway();
      const recordCount = 48;
      const recoveredCount = 96;
      for (var i = 0; i < recordCount; ++i) {
        final id = _videoId(i);
        await store.put(_row(root, id, i));
      }
      for (var i = 0; i < recoveredCount; ++i) {
        gateway.add(
          taskIdForGeneration(_videoId(recordCount + i), 1),
          DownloadTransportStatus.complete,
        );
      }
      final resolver = StaticSourceResolverV2();
      final manager = DownloadManagerV2(
        store: store,
        gateway: gateway,
        sourceResolver: resolver,
      );
      addTearDown(manager.dispose);

      final rows = await manager.records.first;
      await manager.initialize();
      expect(rows, hasLength(recordCount));
      expect(
        rows.every((row) => row.intent == DownloadUserIntent.canceled),
        isTrue,
      );
      expect(gateway.recoveredIdReads, recoveredCount);
      expect(gateway.lookupIds, isEmpty);
      expect(gateway.removedIds, isEmpty);
      expect(resolver.calls, 0);
    },
  );

  test(
    'obsolete chapter generations keep ascending, exact parent ownership',
    () async {
      final root = await _usePrivatePaths();
      final store = InMemoryLogicalDownloadStoreV2();
      final gateway = _RecoveryGateway();
      final id = logicalDownloadIdForMangaChapter(
        mangaId: 'fixture-title',
        chapterId: 'fixture-chapter',
      );
      final unrelatedId = logicalDownloadIdForMangaChapter(
        mangaId: 'unrelated-title',
        chapterId: 'unrelated-chapter',
      );
      const current = 4;
      String parent(int generation) => taskIdForGeneration(id, generation);
      final delayed = gateway.add(
        parent(2),
        DownloadTransportStatus.running,
        rehydrated: false,
      );
      final observed = gateway.add(parent(3), DownloadTransportStatus.running);
      final firstChild = gateway.add(
        '${parent(2)}_p0001',
        DownloadTransportStatus.running,
      );
      final secondChild = gateway.add(
        '${parent(2)}_p0002',
        DownloadTransportStatus.running,
      );
      final sameGeneration = gateway.add(
        '${parent(current)}_p0001',
        DownloadTransportStatus.complete,
      );
      final future = gateway.add(
        parent(current + 1),
        DownloadTransportStatus.complete,
      );
      final invalid = gateway.add(
        '${parent(1)}_p0000',
        DownloadTransportStatus.complete,
      );
      final unrelated = gateway.add(
        taskIdForGeneration(unrelatedId, 1),
        DownloadTransportStatus.complete,
      );
      await store.put(_row(root, id, 0, generation: current, chapter: true));

      final resolver = StaticSourceResolverV2();
      final manager = DownloadManagerV2(
        store: store,
        gateway: gateway,
        sourceResolver: resolver,
      );
      addTearDown(manager.dispose);
      await manager.initialize();

      expect(gateway.lookupIds, [parent(2), parent(current)]);
      expect(gateway.removedIds, [parent(2), parent(3)]);
      expect(delayed.cancelCalls, 1);
      expect(observed.cancelCalls, 1);
      for (final handle in [
        firstChild,
        secondChild,
        sameGeneration,
        future,
        invalid,
        unrelated,
      ]) {
        expect(handle.cancelCalls, 0);
      }
      final saved = await store.get(id);
      expect(saved?.taskId, parent(current));
      expect(saved?.generation, current);
      expect(saved?.intent, DownloadUserIntent.canceled);
      expect(manager.snapshotFor(id)?.status, DownloadTransportStatus.canceled);
      expect(resolver.calls, 0);
    },
  );

  test(
    'C73 real chapter tracker cleanup preserves exact recovery and control ownership',
    () async {
      const deadline = Duration(seconds: 15);
      final root = await _usePrivatePaths();
      final store = InMemoryLogicalDownloadStoreV2();
      final gateway = _C73Gateway();
      addTearDown(gateway.close);
      final videoResolver = StaticSourceResolverV2();
      final pageResolver = _C73PageResolver();
      var now = 10000;
      final manager = DownloadManagerV2(
        store: store,
        gateway: gateway,
        sourceResolver: videoResolver,
        mangaChapterPageResolver: pageResolver,
        nowMillis: () => now,
        maxConcurrentDownloads: () => 4,
        sourceAllowed: (source) => source['providerId'] != 'blocked',
      );
      addTearDown(manager.dispose);

      const chapterCount = 12;
      final currentIds = <String>[];
      final obsoleteParents = <String>[];
      final startupRetirements = <String>[];
      final chapterIds = <DownloadLogicalId>[];
      final protected = <_C73Handle>[];
      final oldParents = <_C73Handle>[];

      for (var i = 0; i < 300; i++) {
        protected.add(gateway.add(
          taskIdForGeneration(_videoId(1000 + i), 1),
          DownloadTransportStatus.complete,
        ));
        final archive = logicalDownloadIdForMangaChapter(
          mangaId: 'archive-title',
          chapterId: '$i',
        );
        protected.add(gateway.add(
          '${taskIdForGeneration(archive, 1)}_p0001',
          DownloadTransportStatus.complete,
        ));
      }

      // Every chapter has an obsolete live parent, four valid page IDs in
      // non-sorted insertion order, two legitimate other generations, and
      // five same-logical malformed IDs. The prefix is not an authority.
      List<String> addChapterGroup(DownloadLogicalId id) {
        final parent = taskIdForGeneration(id, 1);
        final children = [
          '${parent}_p12345',
          '${parent}_p0001',
          '${parent}_p00003',
          '${parent}_p0002',
        ];
        oldParents.add(gateway.add(parent, DownloadTransportStatus.running));
        for (final child in children) {
          gateway.add(child, DownloadTransportStatus.complete);
        }
        for (final child in [
          '${taskIdForGeneration(id, 2)}_p0001',
          '${taskIdForGeneration(id, 3)}_p0001',
          '${parent}_p0000',
          '${parent}_p001',
          '${parent}_p${'9' * 25}',
          '${parent}_p0001_extra',
          '${parent.replaceFirst('_g1', '_g01')}_p0001',
        ]) {
          protected.add(gateway.add(child, DownloadTransportStatus.complete));
        }
        return [parent, ...children];
      }

      for (var i = 0; i < chapterCount; i++) {
        final id = logicalDownloadIdForMangaChapter(
          mangaId: 'startup-title',
          chapterId: '$i',
        );
        chapterIds.add(id);
        final group = addChapterGroup(id);
        startupRetirements.addAll(group);
        obsoleteParents.add(group.first);
        currentIds.add(taskIdForGeneration(id, 2));
        await store.put(_row(root, id, i, generation: 2, chapter: true));
      }

      final liveId = logicalDownloadIdForMangaChapter(
        mangaId: 'retry-title',
        chapterId: 'retry',
      );
      final retryRetirements = addChapterGroup(liveId);
      final firstId = retryRetirements.first;
      final first = gateway.handles[firstId]!;
      final secondId = taskIdForGeneration(liveId, 2);
      final secondPage = '${secondId}_p0001';
      final liveRow = _row(root, liveId, chapterCount, chapter: true).copyWith(
        intent: DownloadUserIntent.failed,
        failureCategory: DownloadFailureCategory.transport,
        failureMessage: 'fixture writer still owned',
      );
      await store.put(liveRow);

      // Provider revocation, video and opaque legacy controls must keep
      // their original authorization and exact-parent-only cleanup.
      final deniedId = logicalDownloadIdForMangaChapter(
        mangaId: 'blocked-title',
        chapterId: 'blocked',
      );
      final deniedOld = taskIdForGeneration(deniedId, 1);
      final deniedCurrent = taskIdForGeneration(deniedId, 2);
      for (final id in [deniedOld, '${deniedOld}_p0001', deniedCurrent]) {
        protected.add(gateway.add(id, DownloadTransportStatus.complete));
      }
      await store.put(_row(root, deniedId, chapterCount + 1,
          generation: 2, chapter: true).copyWith(
        sourceDescriptor: const {'providerId': 'blocked'},
      ));

      final videoId = _videoId(999);
      final videoParent = taskIdForGeneration(videoId, 1);
      final video = gateway.add(videoParent, DownloadTransportStatus.running);
      protected.add(gateway.add('${videoParent}_p0001',
          DownloadTransportStatus.complete));
      await store.put(_row(root, videoId, chapterCount + 2).copyWith(
        intent: DownloadUserIntent.failed,
        failureCategory: DownloadFailureCategory.transport,
      ));

      final legacyId = logicalDownloadIdForMangaChapter(
        mangaId: 'legacy-title',
        chapterId: 'legacy',
      );
      const legacyParent = 'opaque-legacy-manga-fixture';
      final legacy = gateway.add(legacyParent, DownloadTransportStatus.running);
      protected.add(gateway.add('${legacyParent}_p0001',
          DownloadTransportStatus.complete));
      await store.put(_row(root, legacyId, chapterCount + 3, chapter: true)
          .copyWith(
        taskId: legacyParent,
        intent: DownloadUserIntent.failed,
        failureCategory: DownloadFailureCategory.transport,
      ));
      expect(gateway.recovered, hasLength(763));

      final wire = <Object?>[];
      List<Object?>? snapshotWire(DownloadTransportSnapshot? value) =>
          value == null ? null : [
        value.taskId, value.status.name, value.progress,
        value.completedPages, value.totalPages,
        value.transferredBytes, value.totalBytes,
        value.networkSpeedMBps, value.timeRemaining.inMicroseconds,
        value.configuredConnections, value.activeConnections,
        value.failureCategory?.name, value.failureMessage,
      ];
      Future<void> capture(String phase) async {
        final records = await store.all();
        wire.add([
          phase,
          for (final record in records)
            [
              // Keep every durable field; replace only the fixture's random
              // private root in the destination with a stable relative path.
              record.toJson()
                ..['destinationPath'] =
                    record.destinationPath.substring(root.path.length),
              snapshotWire(manager.snapshotFor(record.logicalId)),
            ],
        ]);
        wire.add([
          phase,
          for (final handle in gateway.allHandles)
            [
              handle.taskId, handle.current.status.name, handle.cancelCalls,
              handle.listenCalls, handle.cancelListenerCalls,
              handle.hasListener,
            ],
        ]);
        wire.add([phase, List<Object?>.of(gateway.trace)]);
      }

      await manager.initialize().timeout(deadline);
      await manager.reconcileAdmission().timeout(deadline);
      expect(gateway.lookupIds, currentIds);
      expect(gateway.ownershipLookupIds, currentIds);
      expect(gateway.removedIds, obsoleteParents);
      for (final parent in oldParents.take(chapterCount)) {
        expect(parent.cancelCalls, 1);
        expect(parent.current.status, DownloadTransportStatus.canceled);
      }
      for (var i = 0; i < chapterCount; i++) {
        final row = (await store.get(chapterIds[i]))!;
        expect(row.taskId, currentIds[i]);
        expect(row.generation, 2);
        expect(row.intent, DownloadUserIntent.canceled);
        expect(manager.snapshotFor(chapterIds[i])?.status,
            DownloadTransportStatus.canceled);
      }
      expect((await store.get(liveId))?.intent, DownloadUserIntent.failed);
      expect(manager.snapshotFor(liveId)?.status, DownloadTransportStatus.running);
      expect(first.hasListener, isTrue);
      expect(video.hasListener, isTrue);
      expect(legacy.hasListener, isTrue);
      expect(first.listenCalls, 1);
      expect(manager.snapshotFor(deniedId), isNull);
      expect(pageResolver.calls, 0);
      _c73Phase('startup', startupRetirements, 12, 8826, 144, 0, 0);
      await capture('startup');

      // A stale retry command never retires the current owner.
      final stale = await manager.retry(liveId, expectedTaskId: secondId)
          .timeout(deadline);
      expect(stale.taskId, firstId);
      expect(first.hasListener, isTrue);
      expect(first.cancelCalls, 0);
      _c73Phase('stale-retry', const [], 0, 0, 0, 0, 0);

      now = 20000;
      final retried = await manager.retry(liveId, expectedTaskId: firstId)
          .timeout(deadline);
      await manager.reconcileAdmission().timeout(deadline);
      expect(retried.taskId, secondId);
      expect(retried.status, DownloadTransportStatus.running);
      expect((await store.get(liveId))?.generation, 2);
      expect((await store.get(liveId))?.intent, DownloadUserIntent.active);
      expect(first.cancelCalls, 1);
      expect(first.hasListener, isFalse);
      expect(first.cancelListenerCalls, 1);
      expect(gateway.removedIds, [...obsoleteParents, firstId]);
      expect(gateway.startedIds, [secondId]);
      expect(pageResolver.calls, 1);
      expect(videoResolver.calls, 0);
      final second = gateway.handles[secondId]!;
      expect(second.hasListener, isTrue);
      expect(second.listenCalls, 1);
      _c73Phase('retry', retryRetirements, 1, 703, 12, 1, 1);
      await capture('retry');

      // Real late old-generation stream callback cannot change the current
      // logical owner; the new parent's real stream still updates progress.
      first.publishRunning(completedPages: 3);
      second.publishRunning(completedPages: 1);
      await Future<void>.delayed(Duration.zero);
      expect(manager.snapshotFor(liveId)?.taskId, secondId);
      expect(manager.snapshotFor(liveId)?.completedPages, 1);
      expect(manager.snapshotFor(liveId)?.progress, .25);
      _c73Phase('late-and-live', const [], 0, 0, 0, 0, 0);
      await capture('late-and-live');

      now = 21000;
      await manager.cancel(liveId).timeout(deadline);
      await manager.reconcileAdmission().timeout(deadline);
      expect((await store.get(liveId))?.intent, DownloadUserIntent.canceled);
      expect((await store.get(liveId))?.generation, 2);
      expect(manager.snapshotFor(liveId)?.status, DownloadTransportStatus.canceled);
      expect(second.cancelCalls, 1);
      expect(second.hasListener, isFalse);
      expect(second.cancelListenerCalls, 1);
      expect(gateway.removedIds, [...obsoleteParents, firstId, secondId]);
      _c73Phase('cancel', [secondId, secondPage], 1, 699, 8, 1, 1);
      await capture('cancel');

      now = 22000;
      await manager.cancel(videoId).timeout(deadline);
      expect(video.cancelCalls, 1);
      expect(video.hasListener, isFalse);
      expect(video.cancelListenerCalls, 1);
      _c73Phase('video', [videoParent], 1, 0, 0, 1, 1);

      now = 23000;
      await manager.cancel(legacyId).timeout(deadline);
      await manager.reconcileAdmission().timeout(deadline);
      expect(legacy.cancelCalls, 1);
      expect(legacy.hasListener, isFalse);
      expect(legacy.cancelListenerCalls, 1);
      expect((await store.get(videoId))?.intent, DownloadUserIntent.canceled);
      expect((await store.get(legacyId))?.intent, DownloadUserIntent.canceled);
      expect((await store.get(legacyId))?.taskId, legacyParent);
      _c73Phase('legacy', [legacyParent], 1, 0, 0, 1, 1);

      await expectLater(
        manager.cancel(deniedId).timeout(deadline),
        throwsA(isA<StateError>()),
      );
      expect((await store.get(deniedId))?.taskId, deniedCurrent);
      expect((await store.get(deniedId))?.intent, DownloadUserIntent.canceled);
      expect(gateway.removedIds, [
        ...obsoleteParents, firstId, secondId, videoParent, legacyParent,
      ]);
      for (final handle in protected) {
        expect(handle.cancelCalls, 0);
        expect(handle.listenCalls, 0);
        expect(handle.current.status, DownloadTransportStatus.complete);
      }
      expect(gateway.lookupIds, currentIds);
      expect(gateway.ownershipLookupIds, currentIds);
      expect(pageResolver.calls, 1);
      expect(videoResolver.calls, 0);
      _c73Phase('denied', const [], 0, 0, 0, 0, 0);
      await capture('controls');
      // ignore: avoid_print
      print('C73_CLEANUP_WIRE ${sha256.convert(utf8.encode(jsonEncode(wire)))}');
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );
}

void _c73Phase(
  String name,
  List<String> expectedRetirements,
  int expectedCalls,
  int expectedVisits,
  int expectedPrefixParses,
  int expectedSubscriptions,
  int expectedSpeeds,
) {
  // The paired probe compares these expected counts to the actual
  // _forgetHandle call sites and removed entries, not this fixture model.
  // ignore: avoid_print
  print('C73_FIXTURE_EXPECTED $name ${expectedRetirements.length} '
      '$expectedCalls $expectedVisits $expectedPrefixParses '
      '$expectedSubscriptions $expectedSpeeds');
}

/// Only the transport and page resolver boundaries are mocked. The real
/// DownloadManager startup, ownership index, retry/cancel, durable records,
/// settlement and subscriptions are exercised.
final class _C73Gateway
    implements BackgroundDownloaderGateway, MangaChapterGatewayV2 {
  final handles = <String, _C73Handle>{};
  final recovered = <_C73Handle>[];
  final allHandles = <_C73Handle>[];
  final lookupIds = <String>[];
  final ownershipLookupIds = <String>[];
  final removedIds = <String>[];
  final startedIds = <String>[];
  final trace = <Object?>[];

  _C73Handle add(String id, DownloadTransportStatus status,
      {bool recovering = true}) {
    if (handles.containsKey(id)) throw StateError('Duplicate fixture ID');
    final handle = _C73Handle(id, status, trace);
    handles[id] = handle;
    allHandles.add(handle);
    if (recovering) recovered.add(handle);
    return handle;
  }

  @override
  Future<void> initialize() async {
    trace.add(['initialize']);
  }

  @override
  Future<DownloadTransportHandle> start(DownloadTaskSpecV2 spec) async =>
      throw StateError('Unexpected video transport');

  @override
  Future<List<DownloadTransportHandle>> rehydrate() async {
    trace.add(['rehydrate', recovered.length]);
    return recovered;
  }

  @override
  Future<DownloadTransportHandle?> attach(String taskId) async {
    lookupIds.add(taskId);
    trace.add(['lookup', taskId]);
    return handles[taskId];
  }

  @override
  Future<MangaChapterTransportHandleV2?> attachMangaChapterOwnershipV2(
    String parentTaskId, {required int configuredConnections}
  ) async {
    ownershipLookupIds.add(parentTaskId);
    trace.add(['ownership-lookup', parentTaskId, configuredConnections]);
    return null;
  }

  @override
  Future<DownloadTransportHandle> startMangaChapter(
      MangaChapterTransportSpecV2 spec) async {
    startedIds.add(spec.taskId);
    trace.add(['start-manga', spec.taskId, spec.pages.length,
      spec.maxConcurrentPages, spec.retries]);
    return add(spec.taskId, DownloadTransportStatus.running, recovering: false);
  }

  @override
  Future<void> removeTracking(String taskId) async {
    removedIds.add(taskId);
    trace.add(['remove-tracking', taskId]);
    if (handles.remove(taskId) == null) throw StateError('Missing fixture parent');
  }

  Future<void> close() async {
    for (final handle in allHandles) {
      await handle.close();
    }
  }
}

final class _C73Handle
    implements DownloadTransportHandle, CompletingDownloadTransportHandleV2 {
  _C73Handle(this.taskId, DownloadTransportStatus status, this.trace)
      : current = DownloadTransportSnapshot(
          taskId: taskId, status: status,
          progress: status == DownloadTransportStatus.complete ? 1 : 0,
          networkSpeedMBps:
              status == DownloadTransportStatus.running ? 2.0 : 0.0,
          activeConnections: status == DownloadTransportStatus.running ? 1 : 0,
        ) {
    if (current.isFinal) _completion.complete();
    _controller = StreamController<DownloadTransportSnapshot>.broadcast(
      onListen: () {
        listenCalls++;
        trace.add(['listen', taskId]);
      },
      onCancel: () {
        cancelListenerCalls++;
        trace.add(['unsubscribe', taskId]);
      },
    );
  }

  @override
  final String taskId;
  @override
  DownloadTransportSnapshot current;
  final List<Object?> trace;
  final _completion = Completer<void>();
  late final StreamController<DownloadTransportSnapshot> _controller;
  int cancelCalls = 0;
  int listenCalls = 0;
  int cancelListenerCalls = 0;

  bool get hasListener => _controller.hasListener;
  @override
  Stream<DownloadTransportSnapshot> get snapshots => _controller.stream;
  @override
  Future<void> get completion => _completion.future;

  @override
  Future<bool> cancel() async {
    cancelCalls++;
    trace.add(['cancel', taskId]);
    // The exact current snapshot/completion acknowledge settlement while the
    // native progress stream may still have a delayed callback. This leaves
    // the actual manager subscription for _forgetHandle to retire.
    current = DownloadTransportSnapshot(
      taskId: taskId, status: DownloadTransportStatus.canceled, progress: 0,
      activeConnections: 0,
    );
    if (!_completion.isCompleted) _completion.complete();
    return true;
  }

  void publishRunning({required int completedPages}) {
    trace.add(['progress', taskId, completedPages]);
    current = DownloadTransportSnapshot(
      taskId: taskId, status: DownloadTransportStatus.running, progress: 0,
      completedPages: completedPages, totalPages: 4,
      networkSpeedMBps: 3.0, activeConnections: 1,
    );
    _controller.add(current);
  }

  @override
  Future<bool> pause() async => throw StateError('Unexpected pause');
  @override
  Future<bool> resume() async => throw StateError('Unexpected resume');

  Future<void> close() async {
    await _controller.close();
  }
}

final class _C73PageResolver implements MangaChapterPageResolverV2 {
  int calls = 0;

  @override
  Future<List<MangaPage>> resolve(Map<String, Object?> descriptor) async {
    calls++;
    return [
      for (var i = 0; i < 4; i++)
        MangaPage(index: i, imageUrl: 'https://fixture.invalid/$i.webp'),
    ];
  }
}

DownloadLogicalId _videoId(int episode) => logicalDownloadIdFor(
  animeId: 'fixture-series',
  episodeKey: '$episode',
  variantKey: 'normal',
);

LogicalDownloadRecordV2 _row(
  Directory root,
  DownloadLogicalId id,
  int index, {
  int generation = 1,
  bool chapter = false,
}) => LogicalDownloadRecordV2(
  schemaVersion: kLogicalDownloadSchemaVersionV2,
  logicalId: id,
  mediaKind: chapter
      ? DownloadMediaKind.mangaChapter
      : DownloadMediaKind.videoEpisode,
  mediaId: 'fixture-series',
  unitKey: '$index',
  variantKey: 'normal',
  generation: generation,
  taskId: taskIdForGeneration(id, generation),
  intent: DownloadUserIntent.canceled,
  destinationPath:
      '${root.path}${Platform.pathSeparator}artifacts${Platform.pathSeparator}${id.value}.mp4',
  sourceDescriptor: const {'providerId': 'fixture-native'},
  updatedAtMillis: index + 1,
);

Future<Directory> _usePrivatePaths() async {
  final root = await Directory.systemTemp.createTemp('aw-download-index-');
  final previous = PathProviderPlatform.instance;
  PathProviderPlatform.instance = _FixturePaths(root.path);
  addTearDown(() async {
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });
  return root;
}

final class _FixturePaths extends PathProviderPlatform {
  _FixturePaths(this.path);

  final String path;
  @override
  Future<String?> getDownloadsPath() async => path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}

final class _RecoveryGateway implements BackgroundDownloaderGateway {
  final handles = <String, _Handle>{};
  final recovered = <_Handle>[];
  final lookupIds = <String>[];
  final removedIds = <String>[];
  int recoveredIdReads = 0;

  _Handle add(
    String id,
    DownloadTransportStatus status, {
    bool rehydrated = true,
  }) {
    final handle = _Handle(
      DownloadTransportSnapshot(taskId: id, status: status, progress: 0),
      () {
        if (rehydrated) recoveredIdReads++;
      },
    );
    handles[id] = handle;
    if (rehydrated) recovered.add(handle);
    return handle;
  }

  @override
  Future<void> initialize() async {}

  @override
  Future<DownloadTransportHandle> start(DownloadTaskSpecV2 spec) async =>
      throw StateError('The startup fixture has no authorized transfer');

  @override
  Future<DownloadTransportHandle?> attach(String taskId) async {
    lookupIds.add(taskId);
    return handles[taskId];
  }

  @override
  Future<List<DownloadTransportHandle>> rehydrate() async => recovered;

  @override
  Future<void> removeTracking(String taskId) async {
    removedIds.add(taskId);
    handles.remove(taskId);
  }
}

final class _Handle implements DownloadTransportHandle {
  _Handle(this.current, this.onRead);

  @override
  DownloadTransportSnapshot current;
  final void Function() onRead;
  int cancelCalls = 0;

  @override
  String get taskId {
    onRead();
    return current.taskId;
  }

  @override
  Stream<DownloadTransportSnapshot> get snapshots => const Stream.empty();

  @override
  Future<bool> cancel() async {
    cancelCalls++;
    current = DownloadTransportSnapshot(
      taskId: current.taskId,
      status: DownloadTransportStatus.canceled,
      progress: 0,
    );
    return true;
  }

  @override
  Future<bool> pause() async => throw StateError('Unexpected pause');

  @override
  Future<bool> resume() async => throw StateError('Unexpected resume');
}
