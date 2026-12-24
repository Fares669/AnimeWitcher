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
  late Completer<Object?> blockedReply;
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
        fail('Timed out waiting for exact fixture state');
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
    messenger.setMockMethodCallHandler(channel, (method) async {
      expect(method.method, 'retryMetadataForRange');
      final rawArgs = method.arguments as Object?;
      if (rawArgs is! Map<Object?, Object?>) {
        fail('Invalid native lookup arguments');
      }
      final args = Map<String, Object?>.from(rawArgs);
      requests.add(args);
      if (block) {
        firstUncertainRequest ??= args;
        uncertainChild ??= args['taskId'] as String;
        if (args['taskId'] == uncertainChild) return blockedReply.future;
      }
      if (returnRetryAfter && args['taskId'] == uncertainChild) {
        expect(
          args['attemptGeneration'],
          firstUncertainRequest!['attemptGeneration'],
        );
        return <String, Object?>{
          ...args,
          'httpStatus': 429,
          'retryAfter': '120',
        };
      }
      return null;
    });
    coordinator = PersistentParallelDownload(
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
        starts.add(task);
        native.add(task.taskId);
        return true;
      },
      pausePart: (task) async {
        pauses.add(task.taskId);
        native.remove(task.taskId);
      },
      cancelParts: (ids) async => native.removeAll(ids),
      livePartIds: () async => native.toSet(),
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
      pendingStartLeaseDelay: const Duration(seconds: 30),
      diskProgressPollInterval: const Duration(seconds: 30),
    );
  });
  tearDown(() async {
    if (!blockedReply.isCompleted) blockedReply.complete(null);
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
          manifestPart(uncertainChild!)['pendingRetryMetadataGeneration'] !=
              null,
    );
  }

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
