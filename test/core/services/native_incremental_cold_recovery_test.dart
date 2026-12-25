import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/services/persistent_parallel_download.dart';
import 'package:animewitcher/core/services/download_parallel.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/parallel_download_fixtures.dart';
import '../../support/settled_sibling_test_writer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) {
    test(
      'POSIX per-slot restart',
      () {},
      skip: 'Production reclaim requires a directory fsync.',
    );
    return;
  }
  late _Cold f;
  setUp(
    () async =>
        f = _Cold(await Directory.systemTemp.createTemp('aw-native-cold-')),
  );
  tearDown(() => f.dispose());


  for (final failure in ['none', 'missing receipt', 'corrupt stage', 'timeout once']) {
    test('wide plan snapshot-only bounded work and no late fallback / $failure', () async {
      f.logicalSize = 27 * 1024 * 1024;
      f.largePlan = true;
      f.largeFailure = failure;
      final parts = await f.startAndRun(), child = parts.first;
      expect(_bounds(child), [0, 9 * 1024 * 1024 - 1]);
      expect(f.checkpoint()['nativeLargeSnapshotAssembly'], isTrue);
      final source = await f.prepareCtimeDrift(child, failure == 'missing receipt'
          ? 'missing receipt' : failure == 'corrupt stage' ? 'corrupt stage' : 'none');
      // Wide logical completion now occurs after the receipt. Tamper before
      // completion is offered so this still tests rejection while pending.
      final drift = f.afterAccepted;
      f.afterAccepted = null;
      await drift?.call();
      var dartHashStarts = 0;
      f.onNativeHashBegin = (_) => dartHashStarts++;
      f.complete(child);
      await f.waitFor(() => !source.existsSync() ||
          f.statuses.contains(TaskStatus.paused), 'snapshot proof or safe conflict');
      final requests = f.requests[child.taskId]!;
      expect(requests.every((r) => r['requireSnapshotReceipt'] == true &&
          r['requireCommittedReceipt'] == null && r['sourceDigest'] == null), isTrue);
      expect(dartHashStarts, 0, reason: 'no repeated giant pre-bridge Dart hash');
      expect(f.boundSeals, 0, reason: 'private historical proof cannot hand off pending/absent evidence');
      if (failure == 'none' || failure == 'timeout once') {
        expect(requests.length, greaterThanOrEqualTo(3));
        expect(f.slot(f.checkpoint(), child)['settledDigest'], f.historicalDigest);
        expect(f.statuses, isNot(contains(TaskStatus.paused)));
        expect(source.existsSync(), isFalse);
        expect(f.admissions.where((t) => t.taskId == child.taskId), hasLength(1));
      } else {
        expect(source.existsSync(), isTrue);
        expect(f.slot(f.checkpoint(), child)['settledDigest'], isNull);
        expect(f.statuses.last, TaskStatus.paused);
      }
    });
  }
  for (final result in ['accepted', 'missing', 'paused while pending']) {
    test('wide resumed suffix never earns credit before its native receipt: $result', () async {
      f.logicalSize = 27 * 1024 * 1024;
      f.largePlan = true;
      final parts = await f.startAndRun();
      // Exercise the next real Dart attempt rather than a suffix in the
      // original attempt. The native callback and stage are fixture inputs.
      expect(await f.coordinator.pause(f.parent), isTrue);
      f.admissions.clear();
      f.statuses.clear();
      expect(await f.coordinator.start(f.parent, f.total), isTrue);
      await f.waitFor(() => f.admissions.isNotEmpty, 'resumed attempt');
      final child = f.admissions.first;
      expect(child.taskId, parts.first.taskId);
      final attempt = (jsonDecode(child.metaData) as Map)['attemptGeneration'];
      expect(attempt, 2);
      const retainedPrefix = 256 * 1024;
      final entered = Completer<void>(), reply = Completer<void>();
      final exactEntered = Completer<void>(), releaseInitial = Completer<void>();
      // A legitimate exact-size poll may beat the package HTTP status. Hold
      // both scopes independently: only the authoritative bound replay may
      // earn credit, regardless of which asynchronous callback arrived first.
      f.driftTask = child.taskId;
      f.beforeWideRead = () async {
        final scope = f.requests[child.taskId]!.last;
        if (!entered.isCompleted) entered.complete();
        if (scope['expectedRetainedPrefix'] == null) {
          await releaseInitial.future;
        } else {
          if (!exactEntered.isCompleted) exactEntered.complete();
          await reply.future;
        }
      };
      final source = await f.prepareCtimeDrift(child,
          result == 'missing' ? 'missing receipt' : 'none');
      f.afterAccepted = null;
      try {
        f.complete(child, retainedPrefix: retainedPrefix);
        await entered.future.timeout(const Duration(seconds: 3));
        await f.coordinator.flushPendingUpdates();
        expect(f.records[child.taskId]?.status, isNot(TaskStatus.complete),
            reason: 'a suffix header plus a full-length file is not native proof');
        expect(f.coordinator.durableBytesFor(f.parent.taskId), 0);
        expect(f.target.existsSync(), isFalse);
        expect(f.slot(f.checkpoint(), child)['complete'], false);
        releaseInitial.complete();
        await exactEntered.future.timeout(const Duration(seconds: 5));
        await f.coordinator.flushPendingUpdates();
        expect(f.records[child.taskId]?.status, isNot(TaskStatus.complete));
        expect(f.coordinator.durableBytesFor(f.parent.taskId), 0);
        expect(f.requests[child.taskId]!.last['expectedRetainedPrefix'], retainedPrefix);
        expect(f.requests[child.taskId]!.last['attestWideTransportReceipt'], true);
        expect(f.slot(f.checkpoint(), child)['pendingWideNativeReceipt'],
            {'attempt': attempt, 'retainedPrefix': retainedPrefix});

        if (result == 'paused while pending') {
          expect(await f.coordinator.pause(f.parent), true);
        }
        reply.complete();
        if (result == 'accepted') {
          await f.waitFor(() => f.records[child.taskId]?.status == TaskStatus.complete,
              'positive historical receipt');
          final slot = f.slot(f.checkpoint(), child);
          expect(slot['settledDigest'], f.historicalDigest);
          expect(slot['complete'], true);
          expect(f.coordinator.durableBytesFor(f.parent.taskId), 9 * 1024 * 1024);
        } else {
          await f.waitFor(() => f.statuses.contains(TaskStatus.paused), 'uncredited pause');
          await f.coordinator.flushPendingUpdates();
          expect(f.slot(f.checkpoint(), child)['complete'], false);
          expect(f.coordinator.durableBytesFor(f.parent.taskId), 0);
          expect(source.existsSync(), isTrue);
          expect(f.admissions.where((p) => p.taskId == child.taskId), hasLength(1));
          expect(f.boundSeals, 0);
          if (result == 'paused while pending') {
            final paused = f.checkpoint();
            expect(paused['schemaVersion'], 11);
            expect(f.slot(paused, child)['attemptGeneration'], attempt);
            final pending = f.slot(paused, child)['pendingWideNativeReceipt'];
            expect(pending, {'attempt': attempt, 'retainedPrefix': retainedPrefix});
            await f.reopen();
            // A torn/mislabeled older header is not permission to ignore the
            // newer exact-attempt quarantine. Never fall through to fresh IO.
            await f.manifest.writeAsString(jsonEncode({...paused, 'schemaVersion': 10}));
            expect(await f.coordinator.restore(f.parent), false);
            expect(f.admissions, isEmpty);
            await f.manifest.writeAsString(jsonEncode(paused));
            // The quarantined original must not be relaunched even if the
            // numbered path disappears before a cold reopen.
            await source.rename('${source.path}.retained');
            await f.reopen();
            expect(await f.coordinator.start(f.parent, f.total), true);
            await f.waitFor(() => f.statuses.contains(TaskStatus.paused),
                'missing quarantined source');
            expect(f.admissions.where((p) => p.taskId == child.taskId), isEmpty);
            expect(f.coordinator.durableBytesFor(f.parent.taskId), 0);
          }
        }
      } finally {
        if (!releaseInitial.isCompleted) releaseInitial.complete();
        if (!reply.isCompleted) reply.complete();
      }
    });
  }

  for (final outcome in ['success', 'missing', 'contradiction', 'journal unavailable']) {
    test('wide native receipt status-scope race: $outcome', () async {
      f.logicalSize = 27 * 1024 * 1024;
      f.largePlan = true;
      f.largeFailure = 'immediate proof';
      f.diskPoll = const Duration(days: 1);
      final original = (await f.startAndRun()).first;
      expect(await f.coordinator.pause(f.parent), true);
      f.admissions.clear();
      f.statuses.clear();
      expect(await f.coordinator.start(f.parent, f.total), true);
      await f.waitFor(() => f.admissions.isNotEmpty, 'resumed attempt');
      final child = f.admissions.first;
      expect(child.taskId, original.taskId);
      final attempt = (jsonDecode(child.metaData) as Map)['attemptGeneration'] as int;
      expect(attempt, 2);

      const prefix = 256 * 1024;
      final oldEntered = Completer<void>(), releaseOld = Completer<void>();
      final exactEntered = Completer<void>(), releaseExact = Completer<void>();
      f.beforeWideRead = () async {
        final scope = f.requests[child.taskId]!.last;
        if (scope['expectedRetainedPrefix'] == null) {
          if (!oldEntered.isCompleted) oldEntered.complete();
          await releaseOld.future;
        } else {
          if (!exactEntered.isCompleted) exactEntered.complete();
          await releaseExact.future;
        }
      };
      final source = await f.prepareCtimeDrift(
        child, outcome == 'missing' ? 'missing receipt' : 'none',
      );
      f.afterAccepted = null;
      try {
        // The genuine bridge observer has exact attempt but no HTTP suffix.
        await f.coordinator.handleNativeChunkUpdate(
          parentTaskId: f.parent.taskId,
          chunkTaskId: child.taskId,
          attemptGeneration: attempt,
          completed: true,
        );
        await oldEntered.future.timeout(const Duration(seconds: 3));
        await f.coordinator.flushPendingUpdates();
        expect(f.requests[child.taskId]!.single['expectedRetainedPrefix'], isNull);
        expect(f.slot(f.checkpoint(), child)['pendingWideNativeReceipt'],
            {'attempt': attempt});

        // A stale writer's status is not a suffix constraint.
        f.complete(original, retainedPrefix: prefix + 4096);
        await f.coordinator.flushPendingUpdates();
        expect(f.slot(f.checkpoint(), child)['pendingWideNativeReceipt'],
            {'attempt': attempt});

        // The actual exact-attempt status MUST strengthen the pending scope.
        // If the journal's ACK is unavailable, there is no permission to
        // dispatch the strengthened request or complete with the old scope.
        f.blockCheckpoint = outcome == 'journal unavailable';
        f.complete(child, retainedPrefix: prefix);
        await f.coordinator.flushPendingUpdates();
        if (outcome == 'journal unavailable') {
          expect(f.rejected, greaterThan(0));
          expect(f.slot(f.checkpoint(), child)['pendingWideNativeReceipt'],
              {'attempt': attempt});
          releaseOld.complete();
          await Future<void>.delayed(const Duration(milliseconds: 250));
          await f.coordinator.flushPendingUpdates();
          expect(f.requests[child.taskId], hasLength(1));
          expect(f.records[child.taskId]?.status, isNot(TaskStatus.complete));
          expect(f.coordinator.durableBytesFor(f.parent.taskId), 0);
          expect(source.existsSync(), true);
          f.blockCheckpoint = false;
          await exactEntered.future.timeout(const Duration(seconds: 5));
        }
        expect(f.slot(f.checkpoint(), child)['pendingWideNativeReceipt'],
            {'attempt': attempt, 'retainedPrefix': prefix},
            reason: 'a status-less observation cannot shadow later exact suffix evidence');
        if (outcome == 'contradiction') {
          f.complete(child, retainedPrefix: prefix + 4096);
          await f.coordinator.flushPendingUpdates();
          final saved = f.slot(f.checkpoint(), child)['pendingWideNativeReceipt'] as Map;
          expect(saved['retainedPrefix'], isNot(anyOf(isNull, prefix, prefix + 4096)),
              reason: 'conflicting exact-attempt suffixes must quarantine both alternatives');
        }
        // A duplicate identical status cannot create a new scope or clear
        // an already conflicting one.
        f.complete(child, retainedPrefix: prefix);
        await f.coordinator.flushPendingUpdates();
        if (!releaseOld.isCompleted) releaseOld.complete();
        if (outcome == 'contradiction') {
          await f.waitFor(() => f.statuses.contains(TaskStatus.paused), 'conflict parked');
          expect(f.requests[child.taskId], hasLength(1));
          expect(exactEntered.isCompleted, false);
        } else {
          // The first held read returns a matching digest OR negative. Both
          // are stale after strengthening; neither may complete or park.
          await exactEntered.future.timeout(const Duration(seconds: 5));
          expect(f.statuses, isNot(contains(TaskStatus.paused)));
          expect(f.records[child.taskId]?.status, isNot(TaskStatus.complete));
          expect(f.coordinator.durableBytesFor(f.parent.taskId), 0);
          expect(f.requests[child.taskId], hasLength(2));
          expect(f.requests[child.taskId]!.last['expectedRetainedPrefix'], prefix);
          releaseExact.complete();
          if (outcome == 'success' || outcome == 'journal unavailable') {
            await f.waitFor(() => f.records[child.taskId]?.status == TaskStatus.complete,
                'exact replay credited');
            expect(f.slot(f.checkpoint(), child)['settledDigest'], f.historicalDigest);
            expect(f.coordinator.durableBytesFor(f.parent.taskId), 9 * 1024 * 1024);
          } else {
            await f.waitFor(() => f.statuses.contains(TaskStatus.paused), 'exact negative parked');
          }
        }
        if (outcome != 'success' && outcome != 'journal unavailable') {
          expect(f.slot(f.checkpoint(), child)['complete'], false);
          expect(f.coordinator.durableBytesFor(f.parent.taskId), 0);
          expect(source.existsSync(), true);
          expect(f.boundSeals, 0);
          expect(f.admissions.where((p) => p.taskId == child.taskId), hasLength(1));
          if (outcome == 'contradiction') {
            final saved = f.slot(f.checkpoint(), child)['pendingWideNativeReceipt'];
            await f.reopen();
            expect(await f.coordinator.restore(f.parent), true);
            expect(f.slot(f.checkpoint(), child)['pendingWideNativeReceipt'], saved);
            expect(await f.coordinator.start(f.parent, f.total), true);
            await f.waitFor(() => f.statuses.contains(TaskStatus.paused), 'cold conflict parked');
            expect(f.requests[child.taskId], hasLength(1));
            expect(f.admissions.where((p) => p.taskId == child.taskId), isEmpty);
            expect(source.existsSync(), true);
            expect(f.coordinator.durableBytesFor(f.parent.taskId), 0);
          }
        }
      } finally {
        f.blockCheckpoint = false;
        if (!releaseOld.isCompleted) releaseOld.complete();
        if (!releaseExact.isCompleted) releaseExact.complete();
      }
    });
  }

  test('v10 wide restart refuses old length-only credit without changing geometry', () async {
    f.logicalSize = 27 * 1024 * 1024;
    f.largePlan = true;
    f.largeFailure = 'missing receipt';
    final parts = await f.startAndRun(), child = parts.first;
    final source = await f.prepareCtimeDrift(child, 'missing receipt');
    f.afterAccepted = null;
    final legacy = f.checkpoint()..['schemaVersion'] = 10;
    final slot = f.slot(legacy, child)
      ..['complete'] = true
      ..['progress'] = 1
      ..['credibleProgress'] = 1
      ..['durableBytes'] = 9 * 1024 * 1024;
    final attempt = slot['attemptGeneration'];
    await f.reopen();
    await f.manifest.writeAsString(jsonEncode(legacy));
    expect(await f.coordinator.restore(f.parent), true);
    expect(f.coordinator.durableBytesFor(f.parent.taskId), 0);
    expect(await f.coordinator.start(f.parent, f.total), true);
    await f.waitFor(() => f.statuses.contains(TaskStatus.paused),
        'old wide length-only candidate safely quarantined');
    final saved = f.checkpoint();
    expect(saved['schemaVersion'], 11);
    expect((saved['parts'] as List).length, 3);
    expect(f.slot(saved, child)['pendingWideNativeReceipt'], {'attempt': attempt});
    expect(f.slot(saved, child)['complete'], false);
    expect(source.existsSync(), isTrue);
    expect(f.admissions.where((t) => t.taskId == child.taskId), isEmpty);
  });

  // The 1 GiB plan is real; only the out-of-order 8 MiB range is downloaded.
  // The transport boundary creates its independent stage and digest *before*
  // the validated 206 callback. Never derive historical authority on lookup.
  for (final failure in [
    'none', 'corrupt source', 'corrupt stage', 'missing receipt', 'timeout',
  ]) {
    test('strict ctime proof: real 8 MiB second range / $failure', () async {
      f.logicalSize = 1 << 30;
      f.backgrounded = failure != 'timeout';
      final parts = await f.startAndRun();
      final child = parts.singleWhere((t) => _bounds(t).first == 1 << 23);
      expect(_bounds(child), [8388608, 16777215]);
      final source = await f.prepareCtimeDrift(child, failure);
      f.complete(child);
      await f.waitFor(() => !source.existsSync() ||
          f.statuses.contains(TaskStatus.paused), 'settled receipt or explicit conflict');
      final slot = f.slot(f.checkpoint(), child);
      expect(f.requests[child.taskId], hasLength(1),
          reason: 'ctime alone needs verification against the historical receipt');
      final request = f.requests[child.taskId]!.single;
      expect(request['requireCommittedReceipt'], isTrue);
      expect(request['attemptGeneration'], 1);
      expect(request['from'], 8388608);
      expect(request['to'], 16777215);
      expect(request['sourceDigest'], failure == 'corrupt source'
          ? isNot(f.historicalDigest) : f.historicalDigest);
      expect(f.boundSeals, 0, reason: 'untrusted post-drift digest cannot authorize fallback');
      if (failure == 'none') {
        expect(slot['settledDigest'], f.historicalDigest);
        expect(source.existsSync(), isFalse);
        expect(f.statuses, isNot(contains(TaskStatus.paused)));
        expect(f.coordinator.activeConnectionCountFor(f.parent.taskId), greaterThan(0));
        expect(f.admissions.where((t) => t.taskId == child.taskId), hasLength(1));
      } else {
        expect(f.statuses.last, TaskStatus.paused);
        expect(source.existsSync(), isTrue);
        expect(slot['settledDigest'], isNull);
      }
      expect(f.target.existsSync(), isFalse);
    });
  }

  // Recreate the exact pre-bridge ctime-only race while the first accepted
  // hash sample is being opened. The diagnostic is just the real pre-hash
  // boundary: the files, SHA workers, coordinator, and checkpoint are real.
  // Native receipt authority is independently established before this callback.
  for (final outcome in [
    'same bytes',
    'source corrupt',
    'stage corrupt',
    'missing receipt',
    'mtime changed',
    'size changed',
    'inode replaced',
    'second sample changed',
    'continuous drift',
    'manual pause',
    'manual cancel',
  ]) {
    test('ctime change inside accepted hash sample / $outcome', () async {
      f.logicalSize = 1 << 30;
      final parts = await f.startAndRun(), child = parts.first;
      final bounds = _bounds(child);
      expect(bounds, [0, 8388607]);
      final source = await f.prepareCtimeDrift(
        child,
        outcome == 'missing receipt' ? 'missing receipt' : 'none',
      );
      // Don't alter the accepted FileStat until the production hash window.
      f.afterAccepted = () async {};
      final original = source.statSync();
      final inodeWitness = File(
        '${source.parent.path}/original-source.witness',
      );
      if (outcome == 'inode replaced') {
        expect(
          (await Process.run('ln', [source.path, inodeWitness.path])).exitCode,
          0,
        );
        f.beforeStrictRead = (_) async {
          if (!await FileSystemEntity.identical(
            source.path,
            inodeWitness.path,
          )) {
            throw const NativeAssemblyRangeConflict();
          }
        };
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final changes = <({int sample, bool strict})>[];
      var observed = 0;
      f.onNativeHashBegin = (fields) {
        if (fields['offset'] != 0) return;
        observed++;
        final change =
            outcome == 'continuous drift' ||
            (outcome == 'second sample changed'
                ? changes.length < 2
                : changes.isEmpty);
        if (!change) return;
        final before = source.statSync();
        changes.add((
          sample: fields['sample'] as int,
          strict: fields['requireCommitted'] as bool,
        ));
        switch (outcome) {
          case 'source corrupt':
            final input = source.openSync(mode: FileMode.append);
            try {
              input.setPositionSync(0);
              input.writeByteSync(255);
              input.flushSync();
            } finally {
              input.closeSync();
            }
            break;
          case 'stage corrupt':
            final stage = f.stage.openSync(mode: FileMode.append);
            try {
              stage.setPositionSync(0);
              stage.writeByteSync(255);
              stage.flushSync();
            } finally {
              stage.closeSync();
            }
            break;
          case 'mtime changed':
            source.setLastModifiedSync(
              original.modified.add(const Duration(seconds: 2)),
            );
            return;
          case 'size changed':
            final input = source.openSync(mode: FileMode.append);
            try {
              input.truncateSync(before.size - 1);
            } finally {
              input.closeSync();
            }
            return;
          case 'inode replaced':
            source.deleteSync();
            source.writeAsBytesSync(f.bytesFor(child), flush: true);
            break;
        }
        source.setLastModifiedSync(original.modified);
        final after = source.statSync();
        expect(after.type, before.type);
        expect(after.size, before.size);
        expect(after.modified, before.modified);
        expect(
          after.changed,
          isNot(before.changed),
          reason: 'real ctime-only race',
        );
      };
      final manual = outcome.startsWith('manual');
      if (manual) f.strictBarrier = Completer<void>();
      try {
        f.complete(child);
        if (manual) {
          await f.waitFor(
            () => f.strictStarted || f.statuses.contains(TaskStatus.paused),
            'strict proof started after source hash drift',
          );
          expect(f.strictStarted, isTrue);
          final intent = Completer<void>();
          final control = outcome == 'manual pause'
              ? f.coordinator.pause(
                  f.parent,
                  beforePause: () async {
                    intent.complete();
                  },
                )
              : f.coordinator.cancel(
                  f.parent,
                  beforeCancel: () async {
                    intent.complete();
                  },
                );
          if (outcome == 'manual pause') {
            await intent.future.timeout(const Duration(seconds: 3));
          } else {
            // cancel's beforeCancel runs on the serialized queue, after the
            // synchronous pause intent has fenced the in-flight receipt.
            await f.waitFor(
              () => !f.coordinator.canStartPart(child.taskId),
              'cancel fence',
            );
          }
          f.strictBarrier!.complete();
          await control;
          await f.coordinator.flushPendingUpdates();
          expect(f.target.existsSync(), isFalse);
          expect(f.coordinator.isActive(f.parent.taskId), isFalse);
          if (outcome == 'manual pause') {
            expect(source.existsSync(), isTrue);
            expect(f.slot(f.checkpoint(), child)['settledDigest'], isNull);
          }
          return;
        }
        if (outcome == 'second sample changed') {
          await f.waitFor(
            () =>
                f.sourceDeferrals.isNotEmpty ||
                f.statuses.contains(TaskStatus.paused),
            'bounded source proof delay',
          );
          expect(f.sourceDeferrals, [1]);
          expect(f.coordinator.isActive(f.parent.taskId), isTrue);
          expect(source.existsSync(), isTrue);
          expect(f.requests[child.taskId] ?? [], isEmpty);
          expect(f.slot(f.checkpoint(), child)['settledDigest'], isNull);
        }
        await f.waitFor(
          () => !source.existsSync() || f.statuses.contains(TaskStatus.paused),
          'source hash proof decision',
          limit: 1500,
        );
        expect(changes.first, (
          sample: 0,
          strict: false,
        ), reason: 'initial stat matched validated transport FileStat');
        final requests = f.requests[child.taskId] ?? [];
        expect(f.boundSeals, 0, reason: 'drift cannot authorize a Dart writer');
        final slot = f.slot(f.checkpoint(), child);
        final good =
            outcome == 'same bytes' || outcome == 'second sample changed';
        if (good) {
          expect(requests, hasLength(1));
          expect(requests.single['sourceDigest'], f.historicalDigest);
          expect(requests.single['requireCommittedReceipt'], true);
          expect(requests.single['attemptGeneration'], 1);
          expect(slot['settledDigest'], f.historicalDigest);
          expect(
            f.admissions.where((t) => t.taskId == child.taskId),
            hasLength(1),
          );
          expect(
            f.coordinator.activeConnectionCountFor(f.parent.taskId),
            greaterThan(0),
          );
          expect(f.statuses, isNot(contains(TaskStatus.paused)));
          expect(observed, greaterThanOrEqualTo(2));
          expect(source.existsSync(), isFalse);
        } else {
          expect(source.existsSync(), isTrue);
          expect(f.statuses.last, TaskStatus.paused);
          expect(slot['settledDigest'], isNull);
          if (outcome == 'mtime changed' ||
              outcome == 'size changed' ||
              outcome == 'continuous drift') {
            expect(requests, isEmpty);
            if (outcome == 'continuous drift') {
              expect(f.sourceDeferrals, [1, 2, 3]);
              expect(changes, hasLength(8));
            }
          } else {
            expect(requests, hasLength(1));
            expect(requests.single['requireCommittedReceipt'], true);
            expect(
              requests.single['sourceDigest'],
              outcome == 'source corrupt'
                  ? isNot(f.historicalDigest)
                  : f.historicalDigest,
            );
          }
        }
        expect(f.target.existsSync(), isFalse);
      } finally {
        if (manual && !f.strictBarrier!.isCompleted)
          f.strictBarrier!.complete();
      }
    });
  }

  // Keep the actual 8 MiB comparison and the worker isolate. Only the native
  // URLSession bridge is modeled. Its first successful read-only receipt starts
  // a disjoint writer to the same real stage; the second proves the same slot
  // again after the writer has closed. No injected verifier or fake clock.
  for (final outcome in [
    'quiet', 'ongoing writes', 'brief second timeout', 'wrong digest', 'source tampered',
    'stage tampered', 'stage replaced', 'source replaced', 'pause', 'cancel',
  ]) {
    test('strict duplicate overlap / $outcome', () async {
      f.logicalSize = 1 << 30;
      final parts = await f.startAndRun(), target = parts[1], sibling = parts[0];
      final bounds = _bounds(target), peer = _bounds(sibling);
      expect(bounds, [8388608, 16777215]);
      expect(peer, [0, 8388607]);
      expect(f.checkpoint()['parts'], hasLength(128));
      final source = await f.prepareCtimeDrift(target, 'none');
      final peerBytes = f.bytesFor(sibling);
      final writer = DisjointStageWriter(f.stage, peer.first, peerBytes);
      final secondReached = Completer<void>(), secondReply = Completer<void>();
      // A hard link pins the native stage inode for the replacement control.
      final originalStage = File('${f.root.path}/qa-native-stage-identity');
      if (outcome == 'stage replaced') {
        expect((await Process.run('ln', [f.stage.path, originalStage.path])).exitCode, 0);
      }
      try {
        f.beforeStrictRead = (call) async {
          if (call > 1) writer.stop();
          if (call != 2) return;
          if (outcome == 'brief second timeout') throw TimeoutException('strict proof timed out');
          if (outcome == 'stage replaced') {
            final clone = await f.stage.copy('${f.stage.path}.replacement');
            await clone.rename(f.stage.path);
            expect(await FileSystemEntity.identical(originalStage.path, f.stage.path), isFalse);
            // Mirror the native read-only receipt's inode ownership gate.
            throw const NativeAssemblyRangeConflict();
          }
        };
        f.afterStrictRead = (call, proof) async {
          if (outcome == 'ongoing writes' || call == 1) {
            writer.start();
            if (outcome == 'source tampered' || outcome == 'stage tampered') {
              final file = outcome == 'source tampered' ? source : f.stage;
              final raf = await file.open(mode: FileMode.append);
              try {
                await raf.setPosition(outcome == 'source tampered' ? 0 : bounds.first);
                await raf.writeByte(f.bytesFor(target).first ^ 255);
                await raf.flush();
              } finally {
                await raf.close();
              }
            }
          } else if (call == 2) {
            if (outcome == 'wrong digest') return '0' * 64;
            if (outcome == 'source replaced') {
              final old = await source.stat();
              final clone = await source.copy('${source.path}.replacement');
              await clone.setLastModified(old.modified);
              await clone.rename(source.path);
              final replacement = await source.stat();
              expect(replacement.size, old.size);
              expect(replacement.modified, old.modified);
              expect(replacement.changed, isNot(old.changed));
            }
            if (outcome == 'pause' || outcome == 'cancel') {
              secondReached.complete();
              await secondReply.future;
            }
          }
          return proof;
        };

        f.complete(target);
        if (outcome == 'pause' || outcome == 'cancel') {
          await f.waitFor(() => secondReached.isCompleted || f.statuses.contains(TaskStatus.paused),
              'second native receipt for overlapping stage write');
          expect(secondReached.isCompleted, isTrue);
          final accepted = Completer<void>();
          final control = outcome == 'pause'
              ? f.coordinator.pause(f.parent, beforePause: () async { accepted.complete(); })
              : f.coordinator.cancel(f.parent, beforeCancel: () async { accepted.complete(); });
          await accepted.future.timeout(const Duration(seconds: 5));
          secondReply.complete();
          await control;
          await f.coordinator.flushPendingUpdates();
        } else {
          await f.waitFor(() => !source.existsSync() || f.statuses.contains(TaskStatus.paused),
              'target receipt or safe conflict while sibling wrote',
              limit: outcome == 'ongoing writes' ? 5500 : 900);
        }
        writer.stop();

        final calls = f.requests[target.taskId]!;
        final tampered = outcome == 'source tampered' || outcome == 'stage tampered';
        expect(calls, hasLength(tampered ? 1 : outcome == 'ongoing writes' ? 8 :
            outcome == 'brief second timeout' ? 3 : 2),
            reason: 'only matching bytes on a concurrently changing stage may re-request a receipt');
        expect(calls.every((r) => r['requireCommittedReceipt'] == true &&
            r['attemptGeneration'] == 1 && r['from'] == bounds.first &&
            r['to'] == bounds.last && r['sourceDigest'] == f.historicalDigest), isTrue);
        expect(f.rechecks, tampered ? 0 : outcome == 'ongoing writes' ? 4 : 1);
        expect(f.deferrals, outcome == 'ongoing writes' ? [1, 2, 3] :
            outcome == 'brief second timeout' ? [1] : isEmpty);
        expect(f.boundSeals, 0, reason: 'a post-drift hash must never enable fallback');
        expect(f.admissions.where((p) => p.taskId == target.taskId), hasLength(1));
        expect(f.target.existsSync(), isFalse);
        if (outcome == 'cancel') {
          expect(f.manifest.existsSync(), isFalse);
          expect(f.statuses, isNot(contains(TaskStatus.complete)));
        } else {
          final slot = f.slot(f.checkpoint(), target);
          if (outcome == 'quiet' || outcome == 'brief second timeout') {
            expect(slot['settledDigest'], f.historicalDigest);
            expect(source.existsSync(), isFalse);
            expect(f.statuses, isNot(contains(TaskStatus.paused)));
            expect(f.coordinator.activeConnectionCountFor(f.parent.taskId), greaterThan(0));
            expect(writer.writes, greaterThan(1));
            // The sibling's partially written prefix is not modified by retry.
            final handle = await f.stage.open();
            try {
              await handle.setPosition(peer.first);
              final size = writer.writtenPrefix;
              expect(sha256.convert(await handle.read(size)),
                  sha256.convert(Uint8List.sublistView(peerBytes, 0, size)));
            } finally {
              await handle.close();
            }
          } else {
            expect(slot['settledDigest'], isNull);
            expect(source.existsSync(), isTrue);
            expect(f.statuses.last, TaskStatus.paused);
          }
        }
      } finally {
        writer.stop();
        if (!secondReply.isCompleted) secondReply.complete();
      }
    }, timeout: const Timeout(Duration(seconds: 90)));
  }

  test('strict ctime proof: publish with healthy siblings and no refetch', () async {
    final parts = await f.startAndRun(), child = parts[1];
    final source = await f.prepareCtimeDrift(child, 'none');
    f.complete(child);
    await f.waitFor(() => !source.existsSync() || f.statuses.contains(TaskStatus.paused),
        'verified out-of-order range');
    expect(f.slot(f.checkpoint(), child)['settledDigest'], f.historicalDigest);
    for (final other in parts.where((p) => p != child)) { await f.deliver(other); }
    await f.waitFor(() => f.statuses.contains(TaskStatus.complete), 'verified publication');
    expect(f.statuses, isNot(contains(TaskStatus.paused)));
    expect(f.admissions, hasLength(3));
    expect(f.target.readAsBytesSync(), orderedEquals(f.bytes));
  });

  test('strict ctime proof: background timeout retains original, retries only proof', () async {
    f.backgrounded = true;
    final parts = await f.startAndRun(), child = parts[1];
    final source = await f.prepareCtimeDrift(child, 'timeout');
    f.complete(child);
    await f.waitFor(() => f.deadlines != 0 || f.statuses.contains(TaskStatus.paused),
        'bounded historical-only verification deferred');
    expect(f.deadlines, greaterThan(0));
    expect(f.statuses, isNot(contains(TaskStatus.paused)));
    expect(f.boundSeals, 0);
    expect(f.coordinator.activeConnectionCountFor(f.parent.taskId), 2);
    expect(source.existsSync(), isTrue);
    f.driftMode = 'none';
    f.backgrounded = false;
    final peers = parts.where((peer) => peer != child).map((peer) => peer.taskId).toSet();
    await f.coordinator.reconcile(() async => peers);
    await f.waitFor(() => !source.existsSync(), 'qualified unchanged source reclaimed');
    expect(f.statuses, isNot(contains(TaskStatus.paused)));
    expect(f.requests[child.taskId]!.length, greaterThanOrEqualTo(2));
    expect(f.requests[child.taskId]!.every((r) =>
        r['requireCommittedReceipt'] == true && r['sourceDigest'] == f.historicalDigest), isTrue);
    expect(f.admissions, hasLength(3));
    expect(f.boundSeals, 0);
  });

  test('strict ctime proof: late receipt cannot undo manual pause', () async {
    final parts = await f.startAndRun(), child = parts[1];
    final source = await f.prepareCtimeDrift(child, 'none');
    final gate = f.strictBarrier = Completer<void>();
    try {
      f.complete(child);
      await f.waitFor(() => f.strictStarted || f.statuses.contains(TaskStatus.paused),
          'strict verification started');
      expect(f.strictStarted, isTrue);
      final intentAccepted = Completer<void>();
      final pause = f.coordinator.pause(f.parent, beforePause: () async {
        intentAccepted.complete();
      });
      await intentAccepted.future.timeout(const Duration(seconds: 5));
      gate.complete();
      expect(await pause, isTrue);
      await f.coordinator.flushPendingUpdates();
      expect(f.statuses.last, TaskStatus.paused);
      expect(source.existsSync(), isTrue);
      expect(f.slot(f.checkpoint(), child)['settledDigest'], isNull);
      expect(f.target.existsSync(), isFalse);
    } finally {
      if (!gate.isCompleted) gate.complete();
    }
  });

  test('a restarted coordinator resumes only missing ranges after native per-slot reclamation', () async {
    final parts = await f.startAndRun();
    final last = parts.last;
    final original = await f.deliver(last);
    await f.waitFor(
      () => !original.existsSync(),
      'original reclaimed before the slow siblings',
    );
    final before = f.checkpoint();
    final nonce = before['nativeAssemblyId'];
    expect(
      before['schemaVersion'],
      9,
      reason: 'older Dart writers must not open a native-owned store',
    );
    expect(nonce, isNotNull);
    expect(before['nativeIncrementalAssembly'], isTrue);
    expect(before['settledStoreId'], nonce);
    expect(f.slot(before, last)['settledDigest'], f.digest(last));
    expect(f.target.existsSync(), isFalse);

    // Reopen against the same actual journal & store, without an app pause,
    // a completion callback for the consumed range, or any native live owner.
    await f.reopen();
    expect(await f.coordinator.restore(f.parent), isTrue);
    expect(
      f.coordinator.durableBytesFor(f.parent.taskId),
      f.bytesFor(last).length,
    );
    expect(await f.coordinator.start(f.parent, f.bytes.length), isTrue);
    await f.finishRemaining(2, excluded: last);
    await f.waitFor(
      () => f.statuses.contains(TaskStatus.complete),
      'local verified publication',
    );
    expect(f.target.readAsBytesSync(), orderedEquals(f.bytes));
    expect(f.statuses.where((s) => s == TaskStatus.complete), hasLength(1));
    expect(f.admissions.map((p) => p.taskId), isNot(contains(last.taskId)));
    expect(f.v1Claims, 0);
  });

  test('corrupt consumed stage is never credited, republished or replaced on cold start', () async {
    final parts = await f.startAndRun();
    final last = parts.last;
    final numbered = await f.deliver(last);
    await f.waitFor(() => !numbered.existsSync(), 'first slot reclaimed');
    await f.reopen();
    final file = f.stage.openSync(mode: FileMode.append);
    try {
      file.setPositionSync(_bounds(last).first);
      file.writeByteSync(f.bytesFor(last).first ^ 0xff);
      file.flushSync();
    } finally {
      file.closeSync();
    }
    expect(await f.coordinator.start(f.parent, f.bytes.length), isFalse);
    expect(f.admissions, isEmpty);
    expect(f.target.existsSync(), isFalse);
    expect(f.manifest.existsSync(), isTrue);
    expect(
      f.coordinator.durableBytesFor(f.parent.taskId),
      isNot(f.bytesFor(last).length),
    );
  });

  test('a failed per-slot journal write retains the only numbered source across restart', () async {
    final parts = await f.startAndRun();
    final first = parts.first;
    f.rejectAfterReceipt = true;
    final numbered = await f.deliver(first);
    await f.waitFor(
      () => f.rejected > 0,
      'injected checkpoint persistence failure',
    );
    expect(numbered.readAsBytesSync(), orderedEquals(f.bytesFor(first)));
    expect(f.slot(f.checkpoint(), first)['settledDigest'], isNull);
    expect(f.target.existsSync(), isFalse);
    await f.reopen();
    f.rejectAfterReceipt = false;
    f.blockCheckpoint = false;
    expect(await f.coordinator.start(f.parent, f.bytes.length), isTrue);
    await f.finishRemaining(2, excluded: first);
    await f.waitFor(
      () => f.statuses.contains(TaskStatus.complete),
      'publish from retained originals',
    );
    final calls = f.requests[first.taskId]!;
    expect(
      calls,
      hasLength(2),
      reason: 'cold restore reuses exact native receipt without refetch',
    );
    expect(calls.first['sourceDigest'], f.digest(first));
    expect(calls.last['attemptGeneration'], calls.first['attemptGeneration']);
    expect(calls.last['sourceDigest'], anyOf(isNull, equals(f.digest(first))));
    expect(f.statuses, isNot(contains(TaskStatus.paused)));
    expect(f.target.readAsBytesSync(), orderedEquals(f.bytes));
  });

  test('cancel racing a completed native copy cannot consume a late receipt or publish', () async {
    final parts = await f.startAndRun();
    final first = parts.first;
    final gate = Completer<void>();
    f.commitBarrier = gate;
    final numbered = await f.deliver(first);
    try {
      await f.waitFor(() => f.receipts != 0, 'native copy flushed, reply held');
      expect(numbered.readAsBytesSync(), orderedEquals(f.bytesFor(first)));
      final canceled = f.coordinator.cancel(f.parent);
      await Future<void>.delayed(Duration.zero);
      gate.complete();
      await canceled;
      await f.coordinator.flushPendingUpdates();
      expect(f.statuses, isNot(contains(TaskStatus.complete)));
      expect(f.target.existsSync(), isFalse);
      expect(f.manifest.existsSync(), isFalse);
    } finally {
      if (!gate.isCompleted) gate.complete();
    }
  });

  test('cold host without a v2 bridge cannot take over or delete native-owned bytes', () async {
    final parts = await f.startAndRun();
    final consumed = parts.last;
    final original = await f.deliver(consumed);
    await f.waitFor(
      () => !original.existsSync(),
      'one native slot checkpointed',
    );
    final before = f.checkpoint();
    final stable = f.stage.readAsBytesSync();
    await f.reopen(noV2: true);
    expect(await f.coordinator.start(f.parent, f.bytes.length), isTrue);
    await f.finishRemaining(2, excluded: consumed);
    // A missing bridge supplies neither a receipt nor an affirmative writer
    // release. Do not copy into Swift's path or publish its unsealed holes.
    await f.waitFor(
      () => f.statuses.contains(TaskStatus.paused),
      'unconfirmed native ownership parked',
    );
    expect(f.statuses, isNot(contains(TaskStatus.complete)));
    expect(f.checkpoint()['settledStoreId'], before['settledStoreId']);
    expect(f.stage.readAsBytesSync(), orderedEquals(stable));
    expect(f.target.existsSync(), isFalse);
    await expectLater(
      f.coordinator.cancel(f.parent),
      throwsA(isA<TimeoutException>()),
    );
    expect(f.manifest.existsSync(), isTrue);
    expect(f.stage.readAsBytesSync(), orderedEquals(stable));
    for (final part in parts.where((p) => p.taskId != consumed.taskId)) {
      expect(
        File(await part.filePath()).readAsBytesSync(),
        orderedEquals(f.bytesFor(part)),
      );
    }
    await f.reopen(); // capable host can safely finish the user's requested deletion
    await f.coordinator.cancel(f.parent);
    expect(f.manifest.existsSync(), isFalse);
    expect(f.stage.existsSync(), isFalse);
    expect(f.target.existsSync(), isFalse);
  });

  test('cold partial native plan survives a rejected source replacement and fences old callbacks', () async {
    final parts = await f.startAndRun();
    final consumed = parts.last;
    final original = await f.deliver(consumed);
    await f.waitFor(
      () => !original.existsSync(),
      'one native range safely consumed',
    );
    final nonce = f.checkpoint()['settledStoreId'];
    expect(await f.coordinator.pause(f.parent), isTrue);
    await f.reopen();
    expect(await f.coordinator.restore(f.parent), isTrue);
    final rejected = await f.coordinator.replaceSource(
      f.parent,
      url: 'https://example.test/rejected',
      headers: const {},
    );
    expect(rejected, isNull);
    expect(f.checkpoint()['settledStoreId'], nonce);
    expect(f.stage.existsSync(), isTrue);
    const fresh = 'https://example.test/fresh';
    final renewed = await f.coordinator.replaceSource(
      f.parent,
      url: fresh,
      headers: const {},
    );
    expect(renewed, isNotNull);
    expect(f.checkpoint()['nativeAssemblyId'], isNull);
    expect(await f.coordinator.start(renewed!, f.bytes.length), isTrue);
    // Previous URL/attempt must not credit nonexistent bytes for the same
    // package task ID. A fresh task for each remaining range is still needed.
    f.complete(parts.first);
    await f.coordinator.flushPendingUpdates();
    expect(f.target.existsSync(), isFalse);
    await f.finishRemaining(2, excluded: consumed);
    expect(f.admissions.map((p) => p.url), everyElement(fresh));
    await f.waitFor(
      () => f.statuses.contains(TaskStatus.complete),
      'fully verified renewed source',
    );
    expect(f.target.readAsBytesSync(), orderedEquals(f.bytes));
    expect(
      f.receipts,
      1,
      reason: 'retired native plan cannot accept late callbacks',
    );
  });

  test('an old native v1 manifest keeps its numbered bytes and never joins a v2 writer', () async {
    // Construct an actual v7 numbered-range manifest using the old path. A
    // v1 plan originally persisted its native nonce without a v2 mode marker.
    final parts = await f.startAndRun(noV2: true);
    final first = parts.first;
    final numbered = await f.deliver(first);
    await f.coordinator.flushPendingUpdates();
    await f.reopen();
    final legacy = f.checkpoint();
    expect(legacy['schemaVersion'], 7);
    expect(legacy['settledStoreId'], isNull);
    final oldId = legacy['nativeAssemblyId'];
    expect(oldId, isA<String>());
    expect(legacy['nativeIncrementalAssembly'], isNull);
    expect(numbered.readAsBytesSync(), orderedEquals(f.bytesFor(first)));
    expect(await f.coordinator.start(f.parent, f.bytes.length), isTrue);
    await f.waitFor(
      () => !numbered.existsSync(),
      'legacy slot packed before siblings finish',
    );
    final migrated = f.checkpoint();
    expect(migrated['schemaVersion'], 8);
    expect(migrated['nativeAssemblyId'], isNull);
    expect(migrated['settledStoreId'], isA<String>());
    expect(migrated['settledStoreId'], isNot(oldId));
    expect(f.slot(migrated, first)['settledDigest'], f.digest(first));
    await f.finishRemaining(2, excluded: first);
    await f.waitFor(
      () => f.statuses.contains(TaskStatus.complete),
      'legacy claim fallback publication',
    );
    expect(f.target.readAsBytesSync(), orderedEquals(f.bytes));
    expect(f.receipts, 0);
    expect(f.v1Claims, 0);
  });
}

List<int> _bounds(DownloadTask t) =>
    (RegExp(r'^bytes=(\d+)-(\d+)$')
            .firstMatch(t.headers['Range']!)!
            .groups([1, 2]))
        .map((n) => int.parse(n!))
        .toList();

class _Cold {
  _Cold(this.root);
  final Directory root;
  final bytes = Uint8List.fromList(
    List.generate(96 * 1024 + 19, (i) => (i * 13 + (i >> 7)) & 255),
  );
  late final parent = ParallelDownloadTask(
    taskId: 'native-per-slot-cold',
    url: 'https://example.test/one',
    filename: 'one.mp4',
    directory: root.path,
    baseDirectory: BaseDirectory.root,
    chunks: 3,
    allowPause: true,
  );
  File get target => File(root.path + '/one.mp4');
  File get manifest => File(root.path + '/private/manifest.json');
  late File stage;
  String? nativeStageId;
  bool isCancelOnlySeal = false;
  final admissions = <DownloadTask>[], statuses = <TaskStatus>[];
  final records = <String, TaskRecord>{};
  final committed = <String, String>{};
  final requests = <String, List<Map>>{};
  bool blockCheckpoint = false, rejectAfterReceipt = false;
  int receipts = 0, rejected = 0, v1Claims = 0;
  Completer<void>? commitBarrier;
  late PersistentParallelDownload coordinator;

  int? logicalSize;
  int get total => logicalSize ?? bytes.length;
  int boundSeals = 0, deadlines = 0, rechecks = 0;
  final deferrals = <int>[];
  final sourceDeferrals = <int>[];
  void Function(Map<String, Object?> fields)? onNativeHashBegin;
  bool backgrounded = false;
  bool largePlan = false;
  String largeFailure = 'none';
  Duration diskPoll = kParallelDiskProgressPollInterval;
  bool strictStarted = false;
  String? historicalDigest;
  String? driftTask, driftMode;
  Completer<void>? strictBarrier;
  Future<void> Function()? afterAccepted;
  Future<void> Function()? beforeWideRead;
  Future<void> Function(int call)? beforeStrictRead;
  Future<String> Function(int call, String proof)? afterStrictRead;

  Future<File> prepareCtimeDrift(DownloadTask task, String mode) async {
    final source = File(await task.filePath());
    await source.parent.create(recursive: true);
    final data = bytesFor(task), bounds = _bounds(task);
    await source.writeAsBytes(data, flush: true);
    // FileStat's timestamp precision is platform-specific. Start with an
    // exactly representable mtime so corruption can restore that field.
    await source.setLastModified(DateTime.utc(2024, 1, 1));
    final original = await source.stat();
    final digest = sha256.convert(await source.readAsBytes()).toString();
    historicalDigest = digest;
    driftTask = task.taskId;
    driftMode = mode;
    final output = await stage.open(mode: FileMode.write);
    try {
      await output.setPosition(bounds.first);
      await output.writeFrom(data);
      await output.flush();
    } finally {
      await output.close();
    }
    if (mode != 'missing receipt') committed[task.taskId] = digest;
    afterAccepted = () async {
      // saveRecord(complete) occurs after Dart captures FileStat and accepts
      // the HTTP range, but before scheduling the production copy.
      await Future<void>.delayed(const Duration(milliseconds: 20));
      if (mode == 'corrupt source' || mode == 'corrupt stage') {
        final output = await (mode == 'corrupt source' ? source : stage)
            .open(mode: FileMode.append);
        try {
          await output.setPosition(mode == 'corrupt source' ? 0 : bounds.first);
          await output.writeByte(data.first ^ 0xff);
          await output.flush();
        } finally {
          await output.close();
        }
        if (mode == 'corrupt source') await source.setLastModified(original.modified);
      }
      expect((await Process.run('chmod', ['u+x', source.path])).exitCode, 0);
      final altered = await source.stat();
      expect(altered.type, original.type);
      expect(altered.size, original.size);
      expect(altered.modified, original.modified);
      expect(altered.changed, isNot(original.changed));
    };
    return source;
  }

  Uint8List bytesFor(DownloadTask task) {
    final bounds = _bounds(task);
    if (logicalSize != null) {
      final data = Uint8List(bounds.last - bounds.first + 1);
      for (var i = 0; i < data.length; i++) { data[i] = (i * 13 + (i >> 7)) & 255; }
      return data;
    }
    return Uint8List.sublistView(bytes, bounds.first, bounds.last + 1);
  }

  String digest(DownloadTask task) => sha256.convert(bytesFor(task)).toString();
  Map<String, dynamic> checkpoint() =>
      jsonDecode(manifest.readAsStringSync()) as Map<String, dynamic>;
  Map slot(Map checkpoint, DownloadTask task) => (checkpoint['parts'] as List)
      .cast<Map>()
      .singleWhere((p) => p['from'] == _bounds(task).first);

  void bind({bool noV2 = false}) {
    coordinator = PersistentParallelDownload(
      nativeAssemblyBackgrounded: () => backgrounded,
      freshRangeLayout: largePlan ? DownloadFreshRangeLayout.connectionWidthWithinIOSProof
          : DownloadFreshRangeLayout.checkpointed,
      beginLargeRangeSnapshotAssembly: largePlan ? (args) async {
        nativeStageId = args['id'] as String;
        stage = File((args['directory'] as String) + '/.settled-' + nativeStageId! + '.stage');
        return true;
      } : null,
      diagnosticEvent: (event, fields) {
        if (event == 'assembly.nativeSourceHashBegin') onNativeHashBegin?.call(fields);
        if (event == 'assembly.historicalSourceDeferred') sourceDeferrals.add(fields['attempt'] as int);
        if (event == 'assembly.historicalReceiptRecheck') rechecks++;
        if (event == 'assembly.historicalStageDeferred') deferrals.add(fields['attempt'] as int);
        if (event == 'assembly.nativeDeadlineDeferred') deadlines++;
      },
      progressiveSettledRangeAssembly: true,
      reclaimSettledRangeFiles: true,
      maxActiveConnections: 3,
      manifestFileResolver: (_) async {
        if (blockCheckpoint) {
          rejected++;
          throw FileSystemException(
            'synthetic unavailable private journal',
            manifest.path,
          );
        }
        return manifest;
      },
      livePartIds: () async => <String>{},
      startPart: (t, _, _) async {
        admissions.add(t);
        return true;
      },
      pausePart: (_) async {},
      cancelParts: (_) async {},
      onPartProgress: (_, _, _) {},
      saveRecord: (r) async {
        records[r.task.taskId] = r;
        if (r.task.taskId == driftTask && r.status == TaskStatus.complete) {
          final action = afterAccepted;
          afterAccepted = null;
          await action?.call();
        }
      },
      recordForId: (id) async => records[id],
      onUpdate: (event) {
        if (event is TaskStatusUpdate) statuses.add(event.status);
      },
      verifyPartSource: (task, file, size, total) async {
        if (task.url.endsWith('/rejected'))
          return (matches: false, validator: null);
        return verifiedSavedTestRange(task, file, size, total);
      },
      promoteFile: publishCompletedTestFile,
      recoveryDelay: const Duration(milliseconds: 15),
      diskProgressPollInterval: diskPoll,
      availableStorageBytes: (_) async => 512 * 1024 * 1024,
      beginNativeAssembly: (_) async => true,
      claimNativeAssembly: (_) async {
        v1Claims++;
        return null;
      }, // no old private cache; use surviving originals
      retireNativeAssembly: (args) async {
        if (args['deleteOnConfirmedCancel'] == true &&
            args['id'] == nativeStageId) {
          expect(isCancelOnlySeal, isTrue);
          if (await stage.exists()) await stage.delete();
        }
      },
      beginIncrementalNativeAssembly: noV2
          ? null
          : (args) async {
              nativeStageId = args['id'] as String;
              stage = File(
                (args['directory'] as String) +
                    '/.settled-' +
                    (args['id'] as String) +
                    '.stage',
              );
              return true;
            },
      commitNativeAssemblyRange: noV2
          ? null
          : (args) async {
              final slot = args['range'] as Map, id = slot['taskId'] as String;
              final range = (slot['from'] as int, slot['to'] as int);
              requests.putIfAbsent(id, () => []).add(Map.of(slot));
              final numbered = File(
                (args['directory'] as String) +
                    '/' +
                    id.split('.').last +
                    '.part',
              );
              final data = await numbered.readAsBytes();
              final proof = sha256.convert(data).toString();
              expect(data.length, range.$2 - range.$1 + 1);
              final known = committed[id];
              if (largePlan && id == driftTask) {
                expect(slot['requireSnapshotReceipt'], isTrue);
                expect(slot['sourceDigest'], isNull);
                await beforeWideRead?.call();
                if (known == null) return null;
                final call = requests[id]!.length;
                if (largeFailure == 'timeout once' && call == 1) {
                  throw TimeoutException('native work budget expired');
                }
                final step = call - (largeFailure == 'timeout once' ? 1 : 0);
                if (largeFailure != 'immediate proof') {
                  if (step == 1) throw const NativeAssemblySnapshotPending(8 * 1024 * 1024, 0);
                  if (step == 2) throw NativeAssemblySnapshotPending(data.length, 8 * 1024 * 1024);
                }
                final staged = await sha256.bind(stage.openRead(range.$1, range.$2 + 1)).single;
                if (known != proof || known != staged.toString()) {
                  throw const NativeAssemblyRangeConflict();
                }
                return known;
              }
              if (id == driftTask) {
                // The Swift boundary is simulated; source, eligible attempt,
                // duplicate verification and durable state above it are real.
                if (slot['requireCommittedReceipt'] != true) {
                  throw StateError('Dart attempted an ordinary, mutating commit');
                }
                final call = requests[id]!.length;
                await beforeStrictRead?.call(call);
                strictStarted = true;
                await strictBarrier?.future;
                if (driftMode == 'timeout') throw TimeoutException('native verification expired');
                if (known == null) return null;
                final staged = await sha256.bind(stage.openRead(range.$1, range.$2 + 1)).single;
                if (known != proof || known != staged.toString()) {
                  throw const NativeAssemblyRangeConflict();
                }
                return await afterStrictRead?.call(call, known) ?? known;
              }
              if (known != null) {
                // A fresh Dart process can lack the old in-memory digest. The
                // real Swift ledger verifies file identity + attempt; model the
                // qualified bytes and retain proof even without a new digest.
                expect(known, proof);
                expect(slot['sourceDigest'], anyOf(isNull, equals(proof)));
                return known;
              }
              await stage.parent.create(recursive: true);
              final file = await stage.open(mode: FileMode.writeOnlyAppend);
              try {
                if (await file.length() != bytes.length)
                  await file.truncate(bytes.length);
                await file.setPosition(range.$1);
                await file.writeFrom(data);
                await file.flush();
              } finally {
                await file.close();
              }
              committed[id] = proof;
              receipts++;
              if (rejectAfterReceipt) blockCheckpoint = true;
              await commitBarrier?.future;
              return proof;
            },
      sealIncrementalNativeAssembly: noV2
          ? null
          : (args) async {
              expect(args['id'], nativeStageId);
              if (args['range'] != null) boundSeals++;
              isCancelOnlySeal = args['stopOnly'] == true;
              return true;
            },
    );
  }

  Future<void> waitFor(bool Function() check, String description, {int limit = 350}) async {
    for (var i = 0; i < limit; i++) {
      if (check()) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('Timed out waiting for $description. Events: $statuses');
  }

  Future<List<DownloadTask>> startAndRun({bool noV2 = false}) async {
    bind(noV2: noV2);
    expect(await coordinator.start(parent, total, freshValidator: largePlan ? '"test-cold"' : null), isTrue);
    for (var i = 0; i < 3; i++) {
      await waitFor(() => admissions.length > i, 'next native admission');
      coordinator.handleUpdate(
        TaskStatusUpdate(admissions[i], TaskStatus.running),
      );
    }
    await coordinator.flushPendingUpdates();
    return [...admissions];
  }

  Future<void> reopen({bool noV2 = false}) async {
    await coordinator.dispose();
    admissions.clear();
    statuses.clear();
    bind(noV2: noV2);
  }

  Future<File> deliver(DownloadTask t) async {
    final file = File(await t.filePath());
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytesFor(t), flush: true);
    complete(t);
    return file;
  }

  void complete(DownloadTask t, {int retainedPrefix = 0}) {
    final range = _bounds(t);
    coordinator.handleUpdate(
      TaskStatusUpdate(t, TaskStatus.complete).copyWith(
        responseStatusCode: 206,
        responseHeaders: {
          'content-range':
              'bytes ' +
              (range.first + retainedPrefix).toString() +
              '-' +
              range.last.toString() +
              '/' +
              total.toString(),
          'etag': '"test-cold"',
        },
      ),
    );
  }

  Future<void> finishRemaining(
    int count, {
    required DownloadTask excluded,
  }) async {
    final seen = <String>{};
    while (seen.length < count) {
      await waitFor(
        () => admissions.any((t) => !seen.contains(t.taskId)),
        'cold missing range',
      );
      final t = admissions.firstWhere((t) => !seen.contains(t.taskId));
      expect(t.taskId, isNot(excluded.taskId));
      seen.add(t.taskId);
      coordinator.handleUpdate(TaskStatusUpdate(t, TaskStatus.running));
      await deliver(t);
    }
  }

  Future<void> dispose() async {
    await coordinator.dispose();
    await root.delete(recursive: true);
  }
}
