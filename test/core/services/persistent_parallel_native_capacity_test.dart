import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/services/persistent_parallel_download.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/parallel_download_fixtures.dart';

typedef _Caps = ({int parentCapacity, int globalCapacity});

class _Fixture {
  _Fixture(this.directory, {this.global = 2});
  final Directory directory;
  final int global;
  final records = <String, TaskRecord>{};
  final claims = <DownloadTask>[];
  final live = <String>{};
  final caps = <_Caps>[];
  final statuses = <String, List<TaskStatus>>{};
  final pauses = <String>[];
  final events = <String>[];
  late Future<bool> Function(DownloadTask task) admit;

  late final PersistentParallelDownload manager = PersistentParallelDownload(
    maxActiveConnections: global,
    startPart: (task, _, _) async {
      claims.add(task);
      caps.add(manager.nativeRangeCapacityForPart(task.taskId)!);
      final accepted = await admit(task);
      if (accepted) live.add(task.taskId);
      return accepted;
    },
    livePartIds: () async => {...live},
    pausePart: (task) async {
      pauses.add(task.taskId);
      live.remove(task.taskId);
    },
    cancelParts: (ids) async {
      live.removeAll(ids);
    },
    verifyPartSource: verifiedSavedTestRange,
    promoteFile: publishCompletedTestFile,
    saveRecord: (record) async {
      records[record.taskId] = record;
    },
    recordForId: (id) async => records[id],
    onUpdate: (update) {
      if (update is TaskStatusUpdate) {
        (statuses[update.task.taskId] ??= []).add(update.status);
      }
    },
    onPartProgress: (_, _, _) {},
    diagnosticEvent: (event, _) => events.add(event),
    recoveryDelay: const Duration(milliseconds: 10),
    diskProgressPollInterval: const Duration(hours: 1),
    pendingStartLeaseDelay: const Duration(minutes: 1),
  );

  ParallelDownloadTask parent(String name, int chunks) => ParallelDownloadTask(
    taskId: name,
    url: 'https://fixture.invalid/$name',
    filename: '$name.mp4',
    directory: directory.path,
    baseDirectory: BaseDirectory.root,
    chunks: chunks,
    allowPause: true,
  );

  Future<Map<String, dynamic>> manifest(ParallelDownloadTask task) async =>
      jsonDecode(
        await File('${await task.filePath()}.parts/manifest.json')
            .readAsString(),
      ) as Map<String, dynamic>;

  Future<void> complete(DownloadTask task, int total) async {
    final range = task.headers['Range']!.substring(6);
    final bounds = range.split('-').map(int.parse).toList();
    final file = File(await task.filePath());
    await file.parent.create(recursive: true);
    await file.writeAsBytes(
      List<int>.generate(bounds[1] - bounds[0] + 1, (i) => i + 1),
      flush: true,
    );
    live.remove(task.taskId);
    manager.handleUpdate(
      TaskStatusUpdate(task, TaskStatus.complete).copyWith(
        responseStatusCode: 206,
        responseHeaders: {'content-range': 'bytes $range/$total'},
      ),
    );
    await manager.flushPendingUpdates();
  }
}

int _attempt(DownloadTask task) =>
    (jsonDecode(task.metaData) as Map<String, dynamic>)['attemptGeneration']
        as int;

Future<void> _until(bool Function() test) async {
  final watch = Stopwatch()..start();
  while (!test() && watch.elapsed < const Duration(seconds: 4)) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(test(), isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late _Fixture f;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('aw-capacity-');
    f = _Fixture(dir);
  });
  tearDown(() async {
    await f.manager.dispose();
    if (dir.existsSync()) await dir.delete(recursive: true);
  });

  test('native sibling wins while Dart claim is in flight; release restarts same range once', () async {
    final parent = f.parent('same', 4);
    final entered = Completer<void>(), release = Completer<void>();
    f.manager.seedHostCeilings({'https://fixture.invalid': 2});
    f.admit = (task) async {
      if (task.taskId == 'same.part.1' && !entered.isCompleted) {
        entered.complete();
        await release.future;
        throw const NativeRangeCapacityDeferred();
      }
      return true;
    };
    expect(await f.manager.start(parent, 16), isTrue);
    f.manager.handleUpdate(
      TaskStatusUpdate(f.claims.first, TaskStatus.running),
    );
    await entered.future.timeout(const Duration(seconds: 2));
    try {
      // Only the accepted first reservation can authorize background refill.
      final plan = f.manager.nativeBackgroundPlans().single;
      expect(
        (plan.maxConcurrent, plan.parentCapacity, plan.globalCapacity),
        (1, 2, 2),
      );
      final native = plan.candidates.firstWhere(
        (c) => c.task.taskId == 'same.part.2',
      );
      f.live.add(native.task.taskId);
      final adoption = f.manager.handleNativeChunkUpdate(
        parentTaskId: parent.taskId,
        chunkTaskId: native.task.taskId,
        attemptGeneration: native.generation,
        writtenBytes: 1,
      );
      release.complete();
      await adoption;
      f.manager.releaseNativeBackgroundOffers();
      final denied = f.claims[1];
      final before = await f.manifest(parent);
      final checkpoint =
          (before['parts'] as List<Object?>)[1] as Map<String, dynamic>;
      expect(
        (checkpoint['attemptGeneration'], checkpoint['recoveryAttempts']),
        (1, 0),
      );
      expect(f.manager.activeConnectionCount, 2);
      expect(f.manager.nativeRangeCapacityForPart(denied.taskId), isNull);
      expect(f.manager.isActive(parent.taskId), isTrue);
      expect(f.claims.length, 2);
      await f.complete(f.claims.first, 16);
      await _until(() => f.claims.length == 3);
      expect(f.claims.last.taskId, denied.taskId);
      expect(_attempt(f.claims.last), _attempt(denied));
      expect(f.manager.durableBytesFor(parent.taskId), 4);
      expect(f.caps.toSet(), {(parentCapacity: 2, globalCapacity: 2)});
      expect(f.live, {'same.part.1', 'same.part.2'});
      expect(f.statuses[parent.taskId], isNot(contains(TaskStatus.paused)));
      expect(f.events, isNot(contains('parallel.pendingStartLeaseExpired')));
    } finally {
      if (!release.isCompleted) release.complete();
    }
  });

  for (final lateDenial in [false, true]) {
    test(
      'independent parents: real release ${lateDenial ? 'before' : 'after'} denial wakes only eligible work',
      () async {
        final a = f.parent('a', 1), b = f.parent('b', 1);
        final enterA = Completer<void>(), enterB = Completer<void>();
        final grant = Completer<void>(), deny = Completer<void>();
        var denied = false;
        f.admit = (task) async {
          if (task.taskId == 'a.part.0') {
            enterA.complete();
            await grant.future;
          } else if (!denied) {
            denied = true;
            enterB.complete();
            await deny.future;
            throw const NativeRangeCapacityDeferred();
          }
          return true;
        };
        final startingA = f.manager.start(a, 4),
            startingB = f.manager.start(b, 4);
        try {
          await Future.wait([enterA.future, enterB.future])
              .timeout(const Duration(seconds: 2));
          grant.complete();
          expect(await startingA, isTrue);
          final first = f.claims.singleWhere((t) => t.taskId == 'a.part.0');
          if (lateDenial) {
            // flushPendingUpdates includes B, whose reply must remain blocked.
            unawaited(f.complete(first, 4));
            await _until(
              () => f.statuses['a']?.contains(TaskStatus.complete) == true,
            );
          }
          deny.complete();
          expect(await startingB, isTrue);
          if (!lateDenial) {
            expect(f.manager.activeConnectionCountFor('b'), 0);
            final cp =
                (await f.manifest(b))['parts'][0] as Map<String, dynamic>;
            expect(
              (
                cp['attemptGeneration'],
                cp['recoveryAttempts'],
                cp['durableBytes'],
              ),
              (1, 0, 0),
            );
            await Future<void>.delayed(const Duration(milliseconds: 60));
            expect(f.claims.where((t) => t.taskId == 'b.part.0'), hasLength(1));
            await f.complete(first, 4);
          }
          await _until(() => f.live.contains('b.part.0'));
          expect(f.claims.where((t) => t.taskId == 'b.part.0').map(_attempt), [
            1,
            1,
          ]);
          expect(f.caps.toSet(), {(parentCapacity: 1, globalCapacity: 2)});
          await f.complete(
            f.claims.lastWhere((t) => t.taskId == 'b.part.0'),
            4,
          );
          expect(f.statuses['b'], contains(TaskStatus.complete));
          expect(f.statuses['b'], isNot(contains(TaskStatus.paused)));
        } finally {
          if (!grant.isCompleted) grant.complete();
          if (!deny.isCompleted) deny.complete();
        }
      },
    );
  }

  for (final cancel in [false, true]) {
    test(
      '${cancel ? "delete" : "pause"} while capacity ACK is pending cannot resurrect a writer',
      () async {
        final task = f.parent('stop', 2);
        final entered = Completer<void>(), deny = Completer<void>();
        f.admit = (_) async {
          entered.complete();
          await deny.future;
          throw const NativeRangeCapacityDeferred();
        };
        final started = f.manager.start(task, 8);
        await entered.future.timeout(const Duration(seconds: 2));
        try {
          final stop = cancel ? f.manager.cancel(task) : f.manager.pause(task);
          await _until(() => !f.manager.canStartPart('stop.part.0'));
          expect(f.manager.nativeRangeCapacityForPart('stop.part.0'), isNull);
          deny.complete();
          await started;
          await stop;
          await f.manager.reconcile(() async => {}, foregroundTransition: true);
          expect(f.manager.activeConnectionCount, 0);
          expect(f.manager.isActive('stop'), isFalse);
          expect(f.live, isEmpty);
          expect(f.claims, hasLength(1));
          expect(f.pauses, isEmpty);
        } finally {
          if (!deny.isCompleted) deny.complete();
        }
      },
    );
  }

  test('native-only release without any Dart callback rechecks admission without burning retries', () async {
    final parent = f.parent('external', 2);
    var allowed = false;
    f.admit = (_) async {
      if (!allowed) throw const NativeRangeCapacityDeferred();
      return true;
    };
    expect(await f.manager.start(parent, 8), isTrue);
    expect(f.manager.activeConnectionCount, 0);
    await Future<void>.delayed(const Duration(milliseconds: 180));
    expect(f.claims, hasLength(1));
    allowed = true;
    await _until(() => f.live.length == 1);
    expect(f.claims.map(_attempt).toList(), [1, 1]);
  });

  test(
    'capacity wait is not durable ownership; cold start reuses exact attempt',
    () async {
      final parent = f.parent('cold', 2);
      f.admit = (_) async => throw const NativeRangeCapacityDeferred();
      expect(await f.manager.start(parent, 8), isTrue);
      final prior = f.claims.single;
      await f.manager.dispose();
      f = _Fixture(dir);
      f.admit = (_) async => true;
      expect(await f.manager.start(parent, 8), isTrue);
      expect(f.claims.single.taskId, prior.taskId);
      expect(_attempt(f.claims.single), _attempt(prior));
      expect(f.manager.activeConnectionCount, 1);
    },
  );

  for (final global in [1, 3]) {
    test(
      'adopting old excess owners cannot inflate native refill maximum (global $global)',
      () async {
        f = _Fixture(dir, global: global);
        final parent = f.parent('over', 5);
        f.manager.seedHostCeilings({'https://fixture.invalid': 2});
        f.admit = (_) async => true;
        expect(await f.manager.start(parent, 25), isTrue);
        final plan = f.manager.nativeBackgroundPlans().single;
        for (final old in plan.candidates.take(2)) {
          await f.manager.handleNativeChunkUpdate(
            parentTaskId: 'over',
            chunkTaskId: old.task.taskId,
            writtenBytes: 1,
            attemptGeneration: old.generation,
          );
        }
        expect(
          f.manager.activeConnectionCount,
          3,
          reason: 'must not hide pre-existing ownership',
        );
        final constrained = f.manager.nativeBackgroundPlans().single;
        final expected = global < 2 ? global : 2;
        expect(f.caps.single, (
          parentCapacity: expected,
          globalCapacity: global,
        ));
        expect(
          (
            constrained.maxConcurrent,
            constrained.parentCapacity,
            constrained.globalCapacity,
          ),
          (expected, expected, global),
        );
      },
    );
  }
}
