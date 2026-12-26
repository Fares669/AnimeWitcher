import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/services/persistent_parallel_download.dart';
import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(
    'com.animewitcher.app/download_continued_processing',
  );
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory dir;
  late ParallelDownloadTask parent;
  late PersistentParallelDownload coordinator;
  late List<DownloadTask> starts;
  late Set<String> native;
  late List<String> pauses, events;
  late List<TaskStatusUpdate> parentPauses;
  late Map<String, TaskRecord> records;
  late List<Map<String, Object?>> requests;
  late Completer<Object?> blockedReply, blockedStartReply;
  late PersistentParallelDownload Function(Duration) createCoordinator;
  var timeoutNextStart = false;
  var failInventory = false;
  int? resolvedStatus;
  String? startControlChild;
  var backgrounded = false, block = false, returnRetryAfter = false;
  var failNextManifest = false;
  String? uncertainChild;
  Map<String, Object?>? firstUncertainRequest;
  const wait = Duration(milliseconds: 25);

  Future<void> until(
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 9),
  }) async {
    final watch = Stopwatch()..start();
    while (!predicate()) {
      if (watch.elapsed > timeout) {
        fail(
          'Timed out waiting for exact fixture state: events=$events, startControlChild=$startControlChild, uncertainChild=$uncertainChild',
        );
      }
      await Future<void>.delayed(wait);
    }
  }

  Map<String, Object?> manifestPart(String id) {
    final decoded = jsonDecode(
      File('${dir.path}/test.mp4.parts/manifest.json').readAsStringSync(),
    ) as Object?;
    if (decoded is! Map<String, Object?>) fail('Invalid manifest object');
    final parts = decoded['parts'];
    if (parts is! List<Object?>) fail('Invalid manifest ranges');
    return parts.whereType<Map<String, Object?>>().singleWhere((row) {
      final task = row['task'];
      return task is Map<String, Object?> && task['taskId'] == id;
    });
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('aw-metadata-bg-');
    parent = ParallelDownloadTask(
      taskId: 'aw_v2_bg_fixture_g1',
      url: 'https://example.test/file',
      filename: 'test.mp4',
      directory: dir.path,
      baseDirectory: BaseDirectory.root,
      chunks: 4,
      allowPause: true,
    );
    starts = [];
    native = {};
    pauses = [];
    events = [];
    records = {};
    requests = [];
    parentPauses = [];
    backgrounded = false;
    failNextManifest = false;
    block = false;
    returnRetryAfter = false;
    uncertainChild = null;
    firstUncertainRequest = null;
    blockedReply = Completer<Object?>();
    blockedStartReply = Completer<Object?>();
    timeoutNextStart = false;
    failInventory = false;
    resolvedStatus = null;
    startControlChild = null;
    messenger.setMockMethodCallHandler(channel, (method) async {
      if (method.method == 'claimRangeForDart') {
        return blockedStartReply.future;
      }
      expect(method.method, 'retryMetadataForRange');
      final rawArgs = method.arguments as Object?;
      if (rawArgs is! Map<Object?, Object?>) {
        fail('Invalid native lookup arguments');
      }
      final args = Map<String, Object?>.from(rawArgs);
      requests.add(args);
      if (block &&
          (startControlChild == null || args['taskId'] == startControlChild)) {
        firstUncertainRequest ??= args;
        uncertainChild ??= args['taskId'] as String;
        if (args['taskId'] == uncertainChild) return blockedReply.future;
      }
      if ((returnRetryAfter || resolvedStatus != null) &&
          args['taskId'] == uncertainChild) {
        expect(
          args['attemptGeneration'],
          firstUncertainRequest!['attemptGeneration'],
        );
        return <String, Object?>{
          ...args,
          'httpStatus': resolvedStatus ?? 429,
          if (returnRetryAfter) 'retryAfter': '120',
        };
      }
      return null;
    });
    createCoordinator = (leaseDelay) => PersistentParallelDownload(
      nativeAssemblyBackgrounded: () => backgrounded,
      manifestFileResolver: (_) async {
        if (failNextManifest) {
          failNextManifest = false;
          throw const FileSystemException(
            'Checkpoint write failed',
            null,
            OSError('No space', 28),
          );
        }
        return File('${dir.path}/test.mp4.parts/manifest.json');
      },
      failureMetadataResolver: (update) =>
          resolveNativeRangeFailureV2(update, forceAvailableForTesting: true),
      diagnosticEvent: (e, _) => events.add(e),
      startPart: (task, _, _) async {
        if (timeoutNextStart) {
          timeoutNextStart = false;
          startControlChild = task.taskId;
          block = true;
          // Exercise the same actual native claim/control ACK timeout as the
          // production adapter before it can call the transport enqueue.
          return claimNativeRangeForDartV2(
            task,
            observedAtMillis: DateTime.now().millisecondsSinceEpoch,
            forceAvailableForTesting: true,
          );
        }
        starts.add(task);
        native.add(task.taskId);
        return true;
      },
      pausePart: (task) async {
        pauses.add(task.taskId);
        native.remove(task.taskId);
      },
      cancelParts: (ids) async => native.removeAll(ids),
      livePartIds: () async {
        if (failInventory) {
          throw TimeoutException('Native inventory unavailable');
        }
        return native.toSet();
      },
      saveRecord: (record) async {
        records[record.task.taskId] = record;
      },
      recordForId: (id) async => records[id],
      onUpdate: (update) {
        if (update is TaskStatusUpdate && update.status == TaskStatus.paused) {
          parentPauses.add(update);
        }
      },
      onPartProgress: (_, _, _) {},
      pendingStartLeaseDelay: leaseDelay,
      diskProgressPollInterval: const Duration(seconds: 30),
    );
    coordinator = createCoordinator(const Duration(seconds: 30));
  });
  tearDown(() async {
    if (!blockedReply.isCompleted) blockedReply.complete(null);
    if (!blockedStartReply.isCompleted) blockedStartReply.complete(false);
    await coordinator.dispose();
    messenger.setMockMethodCallHandler(channel, null);
    await dir.delete(recursive: true);
  });
  Future<void> startAndStall({bool background = true}) async {
    expect(await coordinator.start(parent, 4 * 1024 * 1024), isTrue);
    expect(starts, hasLength(1));
    block = true;
    backgrounded = background;
    coordinator.handleUpdate(
      TaskStatusUpdate(starts.first, TaskStatus.running),
    );
    await until(() => uncertainChild != null);
    if (background) {
      expect(
        coordinator
            .nativeBackgroundPlans()
            .expand((p) => p.candidates)
            .map((p) => p.task.taskId),
        isNot(contains(uncertainChild)),
        reason: 'In-flight read-only lookup must fence a new native offer',
      );
    }
    await until(
      () =>
          events.contains('parallel.retryMetadataPreflightDeferred') ||
          events.contains('parallel.retryMetadataUnavailable'),
    );
    await until(
      () =>
          parentPauses.isNotEmpty ||
          (background &&
              manifestPart(uncertainChild!)['pendingRetryMetadataGeneration'] !=
                  null),
    );
  }

  Future<void> beginStartControl({
    bool background = true,
    int connections = 2,
    int bytes = 1024 * 1024,
  }) async {
    await coordinator.dispose();
    coordinator = createCoordinator(const Duration(milliseconds: 200));
    parent = ParallelDownloadTask(
      taskId: parent.taskId,
      url: parent.url,
      filename: parent.filename,
      directory: parent.directory,
      baseDirectory: parent.baseDirectory,
      chunks: connections,
      allowPause: true,
    );
    expect(await coordinator.start(parent, bytes), isTrue);
    expect(starts, hasLength(1));
    timeoutNextStart = true;
    backgrounded = background;
    coordinator.handleUpdate(
      TaskStatusUpdate(starts.first, TaskStatus.running),
    );
    await until(() => startControlChild != null);
    await until(() => uncertainChild == startControlChild);
  }

  Future<void> startControlAndStall({
    bool background = true,
    int connections = 2,
    int bytes = 1024 * 1024,
  }) async {
    await beginStartControl(
      background: background,
      connections: connections,
      bytes: bytes,
    );
    await until(
      () =>
          events.contains('parallel.retryMetadataStartRecoveryDeferred') ||
          events.contains('parallel.retryMetadataUnavailable'),
    );
    await until(
      () =>
          parentPauses.isNotEmpty ||
          (background &&
              manifestPart(
                    startControlChild!,
                  )['pendingRetryMetadataGeneration'] !=
                  null),
    );
  }

  test('ambiguous start reservation cannot inflate exported proven native refill width', () async {
    await startControlAndStall(connections: 4, bytes: 4 * 1024 * 1024);
    expect(parentPauses, isEmpty);
    final child = startControlChild!;
    expect(native, isNot(contains(child)));
    final plan = coordinator.nativeBackgroundPlans().single;
    expect(plan.candidates, isNotEmpty);
    expect(plan.candidates.map((p) => p.task.taskId), isNot(contains(child)));
    expect(
      plan.maxConcurrent,
      lessThanOrEqualTo(native.length),
      reason:
          'An unresolved control ACK is a reserved slot, not a proven worker',
    );
  });

  test('background start and recovery metadata ACK time out without pausing a healthy sibling', () async {
    await startControlAndStall();
    expect(
      parentPauses,
      isEmpty,
      reason: 'A read-only recovery timeout paused the parent',
    );
    expect(pauses, isEmpty);
    expect(coordinator.isActive(parent.taskId), isTrue);
    expect(native, contains(starts.first.taskId));
    final child = startControlChild!;
    final generation = firstUncertainRequest!['attemptGeneration'] as int;
    expect(manifestPart(child)['pendingRetryMetadataGeneration'], generation);
    expect(manifestPart(child)['attemptGeneration'], generation);
    expect(starts.map((task) => task.taskId), isNot(contains(child)));
    expect(
      coordinator
          .nativeBackgroundPlans()
          .expand((p) => p.candidates)
          .map((p) => p.task.taskId),
      isNot(contains(child)),
    );
    block = false;
    returnRetryAfter = true;
    backgrounded = false;
    final earliest = DateTime.now()
        .add(const Duration(seconds: 119))
        .millisecondsSinceEpoch;
    await coordinator.reconcile(
      () async => native.toSet(),
      foregroundTransition: true,
    );
    await until(() => manifestPart(child)['retryNotBefore'] != null);
    expect(manifestPart(child)['retryNotBefore'], greaterThan(earliest));
    expect(manifestPart(child)['attemptGeneration'], generation + 1);
    expect(starts.map((task) => task.taskId), isNot(contains(child)));
    expect(parentPauses, isEmpty);
    expect(pauses, isEmpty);
  });

  test('late native owner of timed-out start keeps exact original attempt', () async {
    await startControlAndStall();
    expect(parentPauses, isEmpty);
    final child = startControlChild!;
    final generation = firstUncertainRequest!['attemptGeneration'] as int;
    // The native queue committed independently while the control ACK was lost.
    native.add(child);
    block = false;
    backgrounded = false;
    await coordinator.reconcile(
      () async => native.toSet(),
      foregroundTransition: true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(manifestPart(child)['attemptGeneration'], generation);
    expect(manifestPart(child)['retryNotBefore'], isNull);
    expect(native, containsAll([starts.first.taskId, child]));
    expect(starts.map((task) => task.taskId), isNot(contains(child)));
    expect(pauses, isEmpty);
    expect(parentPauses, isEmpty);
  });

  test(
    'native owner appearing during recovery metadata read is not superseded',
    () async {
      await beginStartControl();
      final child = startControlChild!;
      final generation = firstUncertainRequest!['attemptGeneration'] as int;
      native.add(child);
      block = false;
      blockedReply.complete(null);
      await coordinator.flushPendingUpdates();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(manifestPart(child)['attemptGeneration'], generation);
      expect(manifestPart(child)['retryNotBefore'], isNull);
      expect(starts.map((task) => task.taskId), isNot(contains(child)));
      expect(native, contains(child));
      expect(pauses, isEmpty);
    },
  );

  test(
    'unknown inventory after metadata read retains exact start ownership fence',
    () async {
      await beginStartControl();
      final child = startControlChild!;
      final generation = firstUncertainRequest!['attemptGeneration'] as int;
      failInventory = true;
      block = false;
      blockedReply.complete(null);
      await coordinator.flushPendingUpdates();
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(manifestPart(child)['attemptGeneration'], generation);
      expect(manifestPart(child)['pendingRetryMetadataGeneration'], generation);
      expect(starts.map((task) => task.taskId), isNot(contains(child)));
      expect(pauses, isEmpty);
      failInventory = false;
      backgrounded = false;
      await coordinator.reconcile(
        () async => native.toSet(),
        foregroundTransition: true,
      );
      await until(() => starts.any((task) => task.taskId == child));
      final metadata = jsonDecode(
        starts.where((t) => t.taskId == child).single.metaData,
      ) as Map<String, Object?>;
      expect(metadata['attemptGeneration'], generation + 1);
    },
  );

  test('confirmed absent start retries with a fresh attempt only after metadata returns', () async {
    await startControlAndStall();
    expect(parentPauses, isEmpty);
    final child = startControlChild!;
    final generation = firstUncertainRequest!['attemptGeneration'] as int;
    block = false;
    backgrounded = false;
    await coordinator.reconcile(
      () async => native.toSet(),
      foregroundTransition: true,
    );
    await until(() => starts.any((task) => task.taskId == child));
    final restarted = starts.where((task) => task.taskId == child).single;
    final metadata = jsonDecode(restarted.metaData) as Map<String, Object?>;
    expect(metadata['attemptGeneration'], generation + 1);
    expect(pauses, isEmpty);
  });

  test('actual terminal metadata after start timeout still parks', () async {
    await beginStartControl();
    final child = startControlChild!;
    block = false;
    resolvedStatus = 401;
    blockedReply.complete(<String, Object?>{
      ...firstUncertainRequest!,
      'httpStatus': 401,
    });
    await until(() => parentPauses.isNotEmpty);
    expect(coordinator.isActive(parent.taskId), isFalse);
    expect(pauses, contains(starts.first.taskId));
    expect(starts.map((task) => task.taskId), isNot(contains(child)));
  });

  test('manual pause during successful metadata lookup preserves observed Retry-After', () async {
    await beginStartControl();
    final child = startControlChild!;
    final intent = Completer<void>();
    final pause = coordinator.pause(
      parent,
      beforePause: () async {
        intent.complete();
      },
    );
    await intent.future;
    final earliest = DateTime.now()
        .add(const Duration(seconds: 119))
        .millisecondsSinceEpoch;
    block = false;
    returnRetryAfter = true;
    blockedReply.complete(<String, Object?>{
      ...firstUncertainRequest!,
      'httpStatus': 429,
      'retryAfter': '120',
    });
    expect(await pause, isTrue);
    expect(manifestPart(child)['retryNotBefore'], greaterThan(earliest));
    expect(coordinator.isActive(parent.taskId), isFalse);
    expect(starts.map((task) => task.taskId), isNot(contains(child)));
  });

  test(
    'checkpoint failure during timed-out start recovery still parks',
    () async {
      await beginStartControl();
      failNextManifest = true;
      await until(() => parentPauses.isNotEmpty);
      expect(coordinator.isActive(parent.taskId), isFalse);
      expect(pauses, contains(starts.first.taskId));
      expect(
        starts.map((task) => task.taskId),
        isNot(contains(startControlChild)),
      );
    },
  );

  test('manual pause stops a deferred start recovery and retains the old lookup token', () async {
    await startControlAndStall();
    expect(parentPauses, isEmpty);
    expect(await coordinator.pause(parent), isTrue);
    final count = requests.length;
    final child = startControlChild!;
    expect(pauses, contains(starts.first.taskId));
    expect(coordinator.isActive(parent.taskId), isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(requests, hasLength(count));
    expect(starts.map((task) => task.taskId), isNot(contains(child)));
    expect(
      manifestPart(child)['pendingRetryMetadataGeneration'],
      firstUncertainRequest!['attemptGeneration'],
    );
    expect(coordinator.nativeBackgroundPlans(), isEmpty);
  });

  test(
    'foreground start and recovery metadata timeout remains fail-closed',
    () async {
      await startControlAndStall(background: false);
      expect(parentPauses, isNotEmpty);
      expect(pauses, contains(starts.first.taskId));
      expect(coordinator.isActive(parent.taskId), isFalse);
      expect(
        starts.map((task) => task.taskId),
        isNot(contains(startControlChild)),
      );
    },
  );

  test('background metadata ACK must not pause healthy sibling or start unresolved range', () async {
    await startAndStall();
    expect(
      parentPauses,
      isEmpty,
      reason: 'Read-only background metadata ACK delay parked the whole parent',
    );
    expect(pauses, isEmpty);
    expect(coordinator.isActive(parent.taskId), isTrue);
    expect(starts, hasLength(1));
    expect(
      manifestPart(uncertainChild!)['pendingRetryMetadataGeneration'],
      firstUncertainRequest!['attemptGeneration'],
    );
    expect(
      coordinator
          .nativeBackgroundPlans()
          .expand((p) => p.candidates)
          .map((p) => p.task.taskId),
      isNot(contains(uncertainChild)),
    );
    // Reenter before the one-second recovery timer; restore exact server wait.
    block = false;
    returnRetryAfter = true;
    backgrounded = false;
    final earliest = DateTime.now()
        .add(const Duration(seconds: 119))
        .millisecondsSinceEpoch;
    await coordinator.reconcile(
      () async => native.toSet(),
      foregroundTransition: true,
    );
    await until(() => manifestPart(uncertainChild!)['retryNotBefore'] != null);
    expect(
      manifestPart(uncertainChild!)['retryNotBefore'],
      greaterThan(earliest),
    );
    expect(starts.map((t) => t.taskId), isNot(contains(uncertainChild)));
    expect(pauses, isEmpty);
    expect(parentPauses, isEmpty);
    expect(native, contains(starts.first.taskId));
  });

  test(
    'one bounded background preflight retry; no busy loop or premature launch',
    () async {
      await startAndStall();
      final before = requests
          .where((q) => q['taskId'] == uncertainChild)
          .length;
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(
        requests.where((q) => q['taskId'] == uncertainChild),
        hasLength(before),
      );
      await until(
        () =>
            requests.where((q) => q['taskId'] == uncertainChild).length ==
            before + 1,
      );
      expect(starts, hasLength(1));
      expect(parentPauses, isEmpty);
      expect(pauses, isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(
        requests.where((q) => q['taskId'] == uncertainChild),
        hasLength(before + 1),
      );
    },
  );

  test('explicit pause cancels deferred metadata retry and preserves pending generation', () async {
    await startAndStall();
    expect(await coordinator.pause(parent), isTrue);
    final count = requests.length;
    expect(coordinator.isActive(parent.taskId), isFalse);
    expect(pauses, contains(starts.first.taskId));
    await Future<void>.delayed(const Duration(milliseconds: 1250));
    expect(requests, hasLength(count));
    expect(starts, hasLength(1));
    expect(
      manifestPart(uncertainChild!)['pendingRetryMetadataGeneration'],
      firstUncertainRequest!['attemptGeneration'],
    );
  });

  test(
    'actual checkpoint write error still follows fail-closed pause',
    () async {
      expect(await coordinator.start(parent, 4 * 1024 * 1024), isTrue);
      expect(starts, hasLength(1));
      block = true;
      backgrounded = true;
      coordinator.handleUpdate(
        TaskStatusUpdate(starts.first, TaskStatus.running),
      );
      await until(() => uncertainChild != null);
      failNextManifest = true;
      await until(() => parentPauses.isNotEmpty);
      expect(coordinator.isActive(parent.taskId), isFalse);
      expect(pauses, contains(starts.first.taskId));
      expect(starts, hasLength(1));
      final count = requests.length;
      await Future<void>.delayed(const Duration(milliseconds: 1250));
      expect(requests, hasLength(count));
      expect(
        manifestPart(uncertainChild!)['pendingRetryMetadataGeneration'],
        firstUncertainRequest!['attemptGeneration'],
      );
    },
  );

  test(
    'foreground preflight timeout still parks; not treated as OS suspension',
    () async {
      await startAndStall(background: false);
      expect(parentPauses, isNotEmpty);
      expect(pauses, contains(starts.first.taskId));
      expect(coordinator.isActive(parent.taskId), isFalse);
      expect(coordinator.nativeBackgroundPlans(), isEmpty);
    },
  );
}
