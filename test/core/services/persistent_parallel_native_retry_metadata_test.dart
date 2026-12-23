import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/services/persistent_parallel_download.dart';
import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:flutter/services.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late ParallelDownloadTask parent;
  late PersistentParallelDownload coordinator;
  late List<DownloadTask> starts;
  late Map<String, TaskRecord> records;
  Future<TaskStatusUpdate> Function(TaskStatusUpdate)? resolver;
  var inventoryAvailable = true;
  var recordReads = 0;
  var recoveryDelay = const Duration(milliseconds: 5);
  PersistentParallelDownload create() => PersistentParallelDownload(
    startPart: (task, _, _) async {
      starts.add(task);
      return true;
    },
    pausePart: (_) async {},
    cancelParts: (_) async {},
    saveRecord: (record) async {
      records[record.task.taskId] = record;
    },
    recordForId: (id) async {
      recordReads++;
      return records[id];
    },
    livePartIds: () async {
      if (!inventoryAvailable) throw StateError('inventory unavailable');
      return <String>{};
    },
    failureMetadataResolver: (update) async =>
        await resolver?.call(update) ?? update,
    onUpdate: (_) {},
    onPartProgress: (_, _, _) {},
    recoveryDelay: recoveryDelay,
    pendingStartLeaseDelay: const Duration(seconds: 30),
    diskProgressPollInterval: const Duration(seconds: 30),
  );
  File manifest() => File('${directory.path}/video.mp4.parts/manifest.json');
  Map<String, dynamic> part() => Map<String, dynamic>.from(
    ((jsonDecode(manifest().readAsStringSync()) as Map)['parts'] as List).single
        as Map,
  );
  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 400; i++) {
      if (done()) return;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    fail('Timed out waiting for native retry metadata');
  }

  TaskStatusUpdate delayed(TaskStatusUpdate update) => update.copyWith(
    responseStatusCode: 429,
    responseHeaders: {'retry-after': '120'},
  );
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('parallel-native-retry-');
    parent = ParallelDownloadTask(
      taskId: 'aw_v2_retry_g1',
      url: 'https://example.test/video',
      filename: 'video.mp4',
      directory: directory.path,
      baseDirectory: BaseDirectory.root,
      chunks: 1,
      allowPause: true,
    );
    starts = [];
    records = {};
    resolver = null;
    inventoryAvailable = true;
    recordReads = 0;
    recoveryDelay = const Duration(milliseconds: 5);
    coordinator = create();
  });
  tearDown(() async {
    await coordinator.dispose();
    await directory.delete(recursive: true);
  });

  test(
    'failed callback waits for native headers before choosing a retry',
    () async {
      expect(await coordinator.start(parent, 20), isTrue);
      final child = starts.single;
      final ack = Completer<TaskStatusUpdate>();
      var queried = false;
      resolver = (update) {
        queried = true;
        expect(update.task, child);
        return ack.future;
      };
      coordinator.handleUpdate(
        TaskStatusUpdate(
          child,
          TaskStatus.failed,
          TaskHttpException('busy', 429),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 60));
      final queriedBeforeReply = queried;
      final startsBeforeReply = starts.length;
      ack.complete(delayed(TaskStatusUpdate(child, TaskStatus.failed)));
      expect(queriedBeforeReply, isTrue);
      expect(startsBeforeReply, 1);
      await until(() => part()['retryNotBefore'] != null);
      expect(
        part()['retryNotBefore'],
        greaterThan(
          DateTime.now()
              .add(const Duration(seconds: 119))
              .millisecondsSinceEpoch,
        ),
      );
      expect(coordinator.activeConnectionCount, 0);
    },
  );

  test(
    'reconciliation honors cached headers when the failure callback was lost',
    () async {
      expect(await coordinator.start(parent, 20), isTrue);
      resolver = (update) async => delayed(update);
      await coordinator.reconcile(() async => <String>{});
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(starts, hasLength(1));
      expect(
        part()['retryNotBefore'],
        greaterThan(
          DateTime.now()
              .add(const Duration(seconds: 119))
              .millisecondsSinceEpoch,
        ),
      );
    },
  );

  test(
    'cold restart resolves the persisted attempt before a replacement launch',
    () async {
      expect(await coordinator.start(parent, 20), isTrue);
      final oldGeneration = jsonDecode(
        starts.single.metaData,
      )['attemptGeneration'];
      await coordinator.dispose();
      starts.clear();
      resolver = (update) async =>
          jsonDecode(update.task.metaData)['attemptGeneration'] == oldGeneration
          ? delayed(update)
          : update;
      coordinator = create();
      expect(await coordinator.start(parent, 20), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(starts, isEmpty);
      expect(
        part()['retryNotBefore'],
        greaterThan(
          DateTime.now()
              .add(const Duration(seconds: 119))
              .millisecondsSinceEpoch,
        ),
      );
    },
  );

  test(
    'unavailable native metadata parks without losing saved range bytes',
    () async {
      expect(await coordinator.start(parent, 20), isTrue);
      final child = starts.single;
      final file = File(await child.filePath());
      await file.writeAsBytes([1, 2, 3, 4, 5]);
      resolver = (_) async => throw TimeoutException('native lookup');
      coordinator.handleUpdate(
        TaskStatusUpdate(
          child,
          TaskStatus.failed,
          TaskHttpException('busy', 429),
        ),
      );
      await until(() => !coordinator.isActive(parent.taskId));
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(starts, hasLength(1));
      expect(await file.readAsBytes(), [1, 2, 3, 4, 5]);
      expect(part()['retryNotBefore'], isNull);
    },
  );

  test(
    'disk-full child failure parks instead of retrying an unfixable write',
    () async {
      expect(await coordinator.start(parent, 20), isTrue);
      coordinator.handleUpdate(
        TaskStatusUpdate(
          starts.single,
          TaskStatus.failed,
          TaskFileSystemException(
            'Insufficient space to store the file to be downloaded for taskId ...',
          ),
        ),
      );
      await until(() => !coordinator.isActive(parent.taskId));
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(starts, hasLength(1));
      expect(part()['retryNotBefore'], isNull);
    },
  );
  test(
    'lookup timeout keeps the failed generation across pause and recreation',
    () async {
      expect(await coordinator.start(parent, 20), isTrue);
      final child = starts.single;
      final oldGeneration = jsonDecode(child.metaData)['attemptGeneration'];
      resolver = (_) async => throw TimeoutException('native lookup');
      coordinator.handleUpdate(
        TaskStatusUpdate(
          child,
          TaskStatus.failed,
          TaskHttpException('busy', 429),
        ),
      );
      await until(() => !coordinator.isActive(parent.taskId));
      await coordinator.dispose();
      starts.clear();
      resolver = (update) async =>
          jsonDecode(update.task.metaData)['attemptGeneration'] == oldGeneration
          ? delayed(update)
          : update;
      coordinator = create();
      expect(await coordinator.start(parent, 20), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(starts, isEmpty);
      expect(
        part()['retryNotBefore'],
        greaterThan(
          DateTime.now()
              .add(const Duration(seconds: 119))
              .millisecondsSinceEpoch,
        ),
      );
    },
  );

  test('pause during native lookup saves the resolved deadline before invalidating', () async {
    expect(await coordinator.start(parent, 20), isTrue);
    final child = starts.single;
    final oldGeneration = jsonDecode(child.metaData)['attemptGeneration'];
    final ack = Completer<TaskStatusUpdate>();
    var queried = false;
    resolver = (update) {
      queried = true;
      return ack.future;
    };
    coordinator.handleUpdate(
      TaskStatusUpdate(
        child,
        TaskStatus.failed,
        TaskHttpException('busy', 429),
      ),
    );
    await until(() => queried);
    final paused = coordinator.pause(parent);
    ack.complete(delayed(TaskStatusUpdate(child, TaskStatus.failed)));
    expect(await paused, isTrue);
    await coordinator.dispose();
    starts.clear();
    resolver = (update) async =>
        jsonDecode(update.task.metaData)['attemptGeneration'] == oldGeneration
        ? delayed(update)
        : update;
    coordinator = create();
    expect(await coordinator.start(parent, 20), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(starts, isEmpty);
    expect(
      part()['retryNotBefore'],
      greaterThan(
        DateTime.now().add(const Duration(seconds: 119)).millisecondsSinceEpoch,
      ),
    );
  });

  test(
    'pause before a lost failure callback preserves its lookup identity',
    () async {
      expect(await coordinator.start(parent, 20), isTrue);
      final oldGeneration = jsonDecode(
        starts.single.metaData,
      )['attemptGeneration'];
      expect(await coordinator.pause(parent), isTrue);
      await coordinator.dispose();
      starts.clear();
      resolver = (update) async =>
          jsonDecode(update.task.metaData)['attemptGeneration'] == oldGeneration
          ? delayed(update)
          : update;
      coordinator = create();
      expect(await coordinator.start(parent, 20), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(starts, isEmpty);
      expect(part()['retryNotBefore'], isNotNull);
    },
  );

  test(
    'pause during a resumed old-token lookup still persists its server wait',
    () async {
      expect(await coordinator.start(parent, 20), isTrue);
      final child = starts.single;
      final oldGeneration = jsonDecode(child.metaData)['attemptGeneration'];
      expect(await coordinator.pause(parent), isTrue);
      starts.clear();
      final ack = Completer<TaskStatusUpdate>();
      var queried = false;
      resolver = (update) {
        queried = true;
        return ack.future;
      };
      final resumed = coordinator.start(parent, 20);
      await until(() => queried);
      final pausedAgain = coordinator.pause(parent);
      ack.complete(delayed(TaskStatusUpdate(child, TaskStatus.failed)));
      await resumed;
      expect(await pausedAgain, isTrue);
      await coordinator.dispose();
      resolver = (update) async =>
          jsonDecode(update.task.metaData)['attemptGeneration'] == oldGeneration
          ? delayed(update)
          : update;
      coordinator = create();
      expect(await coordinator.start(parent, 20), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(starts, isEmpty);
      expect(part()['retryNotBefore'], isNotNull);
    },
  );

  test(
    'resolved expired-source metadata cannot poison the refreshed URL attempt',
    () async {
      expect(await coordinator.start(parent, 20), isTrue);
      final child = starts.single;
      final oldGeneration = jsonDecode(child.metaData)['attemptGeneration'];
      resolver = (update) async =>
          jsonDecode(update.task.metaData)['attemptGeneration'] == oldGeneration
          ? update.copyWith(responseStatusCode: 403)
          : update;
      coordinator.handleUpdate(
        TaskStatusUpdate(
          child,
          TaskStatus.failed,
          TaskHttpException('expired', 403),
        ),
      );
      await until(() => !coordinator.isActive(parent.taskId));
      final fresh = await coordinator.replaceSource(
        parent,
        url: 'https://example.test/fresh',
        headers: {},
      );
      expect(fresh, isNotNull);
      expect(await coordinator.start(fresh!, 20), isTrue);
      await until(() => starts.length == 2);
      expect(starts.last.url, 'https://example.test/fresh');
    },
  );

  test('uncommitted retry checkpoints fence replacement writers until storage recovers', () async {
    await coordinator.dispose();
    recoveryDelay = const Duration(milliseconds: 40);
    coordinator = create();
    expect(await coordinator.start(parent, 20), isTrue);
    final readsBeforeFailure = recordReads;
    final obstruction = await Directory('${manifest().path}.tmp').create();
    coordinator.handleUpdate(
      TaskStatusUpdate(
        starts.single,
        TaskStatus.failed,
        TaskHttpException('busy', 429),
        null,
        {'Retry-After': '0'},
        429,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 150));
    final startsWhileUnwritable = starts.length;
    final readsWhileUnwritable = recordReads - readsBeforeFailure;
    await obstruction.delete();
    expect(startsWhileUnwritable, 1);
    expect(
      readsWhileUnwritable,
      lessThanOrEqualTo(8),
      reason: 'failed checkpoint writes must use bounded coordinator recovery',
    );
    await until(() => starts.length == 2);
    expect(
      part()['attemptGeneration'],
      jsonDecode(starts.last.metaData)['attemptGeneration'],
    );
  });

  test('metadata and ownership outages hold admission without a microtask retry loop', () async {
    expect(await coordinator.start(parent, 20), isTrue);
    final child = starts.single;
    final oldGeneration = jsonDecode(child.metaData)['attemptGeneration'];
    var lookups = 0;
    resolver = (_) async {
      lookups++;
      throw TimeoutException('native lookup');
    };
    inventoryAvailable = false;
    coordinator.handleUpdate(
      TaskStatusUpdate(
        child,
        TaskStatus.failed,
        TaskHttpException('busy', 429),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final lookupCountWhileUnavailable = lookups;
    inventoryAvailable = true;
    resolver = (update) async =>
        jsonDecode(update.task.metaData)['attemptGeneration'] == oldGeneration
        ? delayed(update)
        : update;
    expect(lookupCountWhileUnavailable, lessThanOrEqualTo(2));
    expect(starts, hasLength(1));
    expect(await coordinator.pause(parent), isTrue);
    expect(await coordinator.start(parent, 20), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(starts, hasLength(1));
    expect(part()['retryNotBefore'], isNotNull);
  });
  test('real native HTTP metadata schedules both waits and survives control/relaunch', () async {
    // The portable Swift extraction can export the actual native record from
    // didFinishDownloadingTo -> supported status callback. The default fixture
    // is exactly that minimal schema, so normal Dart CI needs no Swift runtime.
    final fixturePath = Platform.environment['AW_RETRY_HANDOFF_FIXTURE'];
    final rows = fixturePath != null
        ? (jsonDecode(await File(fixturePath).readAsString())
                  as Map<String, Object?>)
              .map((key, value) => MapEntry(key, value as Map<String, Object?>))
        : <String, Map<String, Object?>>{
            for (final (code, generation, seconds) in [
              (429, 1, 3),
              (503, 2, 4),
            ])
              '$code': {
                'taskId': 'aw_v2_retry_g1.part.0',
                'parentTaskId': 'aw_v2_retry_g1',
                'attemptGeneration': generation,
                'httpStatus': code,
                'retryAfter': '$seconds',
                'responseDate': 'Tue, 22 Dec 2026 08:03:00 GMT',
              },
          };
    const channel = MethodChannel(
      'com.animewitcher.app/download_continued_processing',
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <Map<String, Object?>>[];
    final availableRows = <Map<String, Object?>>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'retryMetadataForRange');
      final args = Map<String, Object?>.from(
        call.arguments as Map<Object?, Object?>,
      );
      expect(args.keys.toSet(), {
        'taskId',
        'parentTaskId',
        'attemptGeneration',
      });
      calls.add(args);
      for (final record in availableRows) {
        if (args.entries.every((e) => record[e.key] == e.value)) return record;
      }
      return null; // absence is not authoritative retry metadata
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    resolver = (update) =>
        resolveNativeRangeFailureV2(update, forceAvailableForTesting: true);
    recoveryDelay = const Duration(milliseconds: 600);
    await coordinator.dispose();
    coordinator = create();
    Future<void> awaitLong(bool Function() done) async {
      final elapsed = Stopwatch()..start();
      while (!done() && elapsed.elapsed < const Duration(seconds: 8)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(
        done(),
        isTrue,
        reason: 'Real retry checkpoint did not release a worker',
      );
    }

    Future<int> failAndRequireDeadline(int code, int seconds) async {
      final child = starts.last;
      final generation =
          (jsonDecode(child.metaData)
                  as Map<String, Object?>)['attemptGeneration']
              as int;
      final matching = rows['$code']!;
      expect(child.taskId, matching['taskId']);
      expect(generation, matching['attemptGeneration']);
      // Native metadata is written synchronously when the corresponding HTTP
      // failure occurs, not before the coordinator initially starts its range.
      availableRows.add(matching);
      final before = DateTime.now().millisecondsSinceEpoch;
      // Flutter's failed status wire message does not include response headers.
      coordinator.handleUpdate(
        TaskStatusUpdate(
          child,
          TaskStatus.failed,
          TaskHttpException('busy', code),
        ),
      );
      // The prior expired deadline may still be on disk when the replacement
      // starts. Await the new attempt's durable failure transaction.
      await until(() {
        final row = part();
        final retryNotBefore = row['retryNotBefore'];
        final attemptGeneration = row['attemptGeneration'];
        return retryNotBefore is int &&
            retryNotBefore > before &&
            attemptGeneration is int &&
            attemptGeneration > generation;
      });
      final deadline = part()['retryNotBefore'] as int;
      expect(
        deadline,
        greaterThanOrEqualTo(before + seconds * 1000),
        reason:
            'Native HTTP $code metadata did not preserve server Retry-After',
      );
      expect(part()['attemptGeneration'], greaterThan(generation));
      expect(
        coordinator.nativeBackgroundPlans(),
        isEmpty,
        reason: 'Native work cannot leap over the same durable retry deadline',
      );
      return deadline;
    }

    expect(await coordinator.start(parent, 20), isTrue);
    await until(() => starts.isNotEmpty);
    final initial = await failAndRequireDeadline(429, 3);
    final count = starts.length;
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(starts, hasLength(count));
    await awaitLong(() => starts.length == 2);
    expect(
      DateTime.now().millisecondsSinceEpoch,
      greaterThanOrEqualTo(initial),
    );
    expect(starts.last.taskId, starts.first.taskId);
    final second = await failAndRequireDeadline(503, 4);
    expect(
      calls.map((c) => c['attemptGeneration']),
      containsAllInOrder([1, 2]),
    );
    expect(await coordinator.pause(parent), isTrue);
    expect(starts, hasLength(2));
    await coordinator.dispose();
    starts.clear();
    coordinator = create();
    // Explicit user resume after recreation must preserve the server's wait.
    expect(await coordinator.start(parent, 20), isTrue);
    expect(part()['retryNotBefore'], second);
    expect(starts, isEmpty);
    expect(coordinator.nativeBackgroundPlans(), isEmpty);
    await coordinator.cancel(parent);
    final remaining = second - DateTime.now().millisecondsSinceEpoch;
    if (remaining > 0) {
      await Future<void>.delayed(Duration(milliseconds: remaining + 120));
    }
    expect(
      starts,
      isEmpty,
      reason: 'Cancel must not permit a delayed retry to resurrect',
    );
  }, timeout: const Timeout(Duration(seconds: 35)));
}
