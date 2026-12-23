import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/services/persistent_parallel_download.dart';
import 'package:animewitcher/core/services/settled_range_store.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:crypto/crypto.dart';

import '../../support/parallel_download_fixtures.dart';

// A real filesystem and coordinator; only the native transport and final
// platform publisher are simulated. No claim about physical iOS suspension.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) {
    test(
      'POSIX durable range reclamation',
      () {},
      skip: 'Production intentionally retains numbered ranges without a POSIX directory fence.',
    );
    return;
  }
  late _Fixture f;

  Future<_Fixture> create({
    int connections = 3,
    bool reclaim = true,
    Future<int?> Function(String)? availableStorage,
    _VerifyRange? verifySource,
    _Publish? publish,
    _OwnerLookup? owners,
    _NativeStageFixture? native,
    _IncrementalFixture? incremental,
    Duration recoveryDelay = const Duration(milliseconds: 10),
  }) async {
    f = await _Fixture.open(
      connections: connections,
      reclaim: reclaim,
      availableStorage: availableStorage,
      verifySource: verifySource,
      publish: publish,
      owners: owners,
      native: native,
      incremental: incremental,
      recoveryDelay: recoveryDelay,
    );
    addTearDown(f.dispose);
    expect(await f.start(), isTrue);
    return f;
  }

  test('incremental native receipt reclaims an out-of-order part while two siblings run', () async {
    final native = _IncrementalFixture();
    await create(incremental: native);
    final children = await f.runningChildren(3);
    final first = children.last;
    final original = await f.settle(first);
    final store = await f.waitForPacked(first);
    expect(await original.exists(), isFalse);
    expect(await f.readStageRange(store, first), f.rangeBytes(first));
    expect(f.coordinator.activeConnectionCountFor(f.parent.taskId), 2);
    expect((await f.snapshot())['settledStoreId'], native.id);
    expect(native.seals, 0);
    expect(native.commits, 1);
    expect(await f.target.exists(), isFalse);
    for (final child in children.where((task) => task != first)) {
      await f.settle(child);
    }
    await f.expectPublished();
    expect(native.seals, 1);
    expect(native.commits, 3);
    expect(f.admissions, hasLength(3));
    expect(await Directory('${f.target.path}.parts').exists(), isFalse);
  });

  test('incremental duplicate is retried when owner disappears without another completed sibling', () async {
    final owners = <String>{};
    final native = _IncrementalFixture();
    await create(incremental: native, owners: () async => {...owners},
        recoveryDelay: const Duration(milliseconds: 100));
    final first = (await f.runningChildren(3)).last;
    owners.add(first.taskId);
    final file = await f.settle(first);
    await f.waitFor(() => f.events.contains('assembly.rangeCommitted'), 'saved receipt');
    expect(await file.exists(), isTrue);
    owners.clear();
    await f.waitForPacked(first);
    expect(native.commits, 1);
    expect(f.coordinator.activeConnectionCountFor(f.parent.taskId), 2);
  });

  for (final stop in [false, true]) {
    test('background range receipt deadline keeps original and healthy sibling (manual pause: $stop)', () async {
      final native = _IncrementalFixture()..backgrounded = true..loseAck = true;
      final live = <String>{};
      await create(incremental: native, owners: () async => {...live});
      final peers = await f.runningChildren(3), first = peers.last;
      live.addAll(peers.take(2).map((part) => part.taskId));
      final numbered = await f.settle(first);
      await f.waitFor(() => f.events.contains('assembly.nativeDeadlineDeferred'), 'deadline deferred');
      final checkpoint = await f.snapshot();
      expect(f.savedPart(checkpoint, first)['settledDigest'], isNull);
      expect(checkpoint['nativeIncrementalAssembly'], isTrue);
      expect(native.seals, 0, reason: 'no opportunistic takeover on a timeout');
      expect(await numbered.readAsBytes(), orderedEquals(f.rangeBytes(first)));
      expect(f.statuses, isNot(contains(TaskStatus.paused)));
      expect(f.coordinator.activeConnectionCountFor(f.parent.taskId), 2);
      if (stop) {
        live.clear(); // the transport settles the explicit user stop
        expect(await f.coordinator.pause(f.parent), isTrue);
      }
      native.loseAck = false;
      native.backgrounded = false;
      await f.coordinator.reconcile(() async => {...live});
      if (stop) {
        expect(f.statuses.last, TaskStatus.paused);
        expect(native.commits, 1, reason: 'foreground never undoes user pause');
        expect(await numbered.exists(), isTrue);
        expect(await f.target.exists(), isFalse);
        return;
      }
      await f.waitForPacked(first);
      expect(native.commits, 2, reason: 'retry only this exact local range');
      expect(f.admissions, hasLength(3));
      live.clear();
      for (final other in peers.take(2)) { await f.settle(other); }
      await f.expectPublished();
      expect(f.statuses, isNot(contains(TaskStatus.paused)));
    });
  }

  test('next native execution window can finish in background without foreground reconciliation', () async {
    final native = _IncrementalFixture()..backgrounded = true..loseAck = true;
    await create(incremental: native);
    final children = await f.runningChildren(3), slow = children.first;
    final original = await f.settle(slow);
    await f.waitFor(() => f.events.contains('assembly.nativeDeadlineDeferred'), 'OS budget interruption');
    native.loseAck = false;
    // Do not call reconcile, resume or another task callback: only the
    // pending bounded retry is allowed to consume the new native window.
    await f.waitForPacked(slow);
    expect(await original.exists(), isFalse);
    for (final t in children.skip(1)) { await f.settle(t); }
    await f.expectPublished();
    expect(f.statuses, isNot(contains(TaskStatus.paused)));
    expect(f.admissions, hasLength(3));
  });

  test('authoritative native conflict still parks a backgrounded job without releasing bytes', () async {
    final native = _IncrementalFixture()..backgrounded = true;
    await create(incremental: native);
    final first = (await f.runningChildren(3)).last;
    native.heldTask = first.taskId;
    native.heldDigest = '0' * 64;
    final numbered = await f.settle(first);
    await f.waitFor(() => f.statuses.contains(TaskStatus.paused), 'explicit conflict stays failed closed');
    expect(f.events, isNot(contains('assembly.nativeDeadlineDeferred')));
    expect(await numbered.readAsBytes(), orderedEquals(f.rangeBytes(first)));
    expect(await f.target.exists(), isFalse);
    expect(f.savedPart(await f.snapshot(), first)['settledDigest'], isNull);
  });

  test('stop-only cancel never checkpoints an unverified Dart writer handoff', () async {
    final native = _IncrementalFixture();
    await create(incremental: native);
    final children = await f.runningChildren(3);
    await f.settle(children.last);
    await f.waitForPacked(children.last);
    Map<String, dynamic>? atCancel;
    native.onTerminalRetire = () async {
      // Exact crash window: network cancellation and native stop have landed;
      // cleanup of the job's manifest and native-owned stage has not.
      atCancel = await f.snapshot();
    };
    await f.coordinator.cancel(f.parent);
    expect(atCancel?['schemaVersion'], 9);
    expect(atCancel?['nativeIncrementalAssembly'], isTrue);
    expect(atCancel?['nativeAssemblyId'], native.id);
    expect(atCancel?['incrementalCleanupId'], isNull);
    expect(await f.target.exists(), isFalse);
  });

  test('ambiguous native conflict cannot become an unbound fallback after lost reply', () async {
    final native = _IncrementalFixture()..loseAck = true..acceptBound = false;
    await create(incremental: native);
    final children = await f.runningChildren(3);
    for (final child in children) {
      await f.settle(child);
    }
    await f.waitFor(() => f.statuses.contains(TaskStatus.paused), 'bounded recovery');
    expect(native.boundSeals, greaterThan(0));
    expect(native.seals, native.boundSeals);
    expect(await f.target.exists(), isFalse);
    for (final child in children) {
      expect(await File(await child.filePath()).exists(), isTrue);
    }
  });

  for (final replaced in [false, true]) {
    test('range handoff preserves stronger native sibling receipt (replaced: $replaced)', () async {
      final native = _IncrementalFixture();
      await create(incremental: native, recoveryDelay: const Duration(milliseconds: 100));
      final children = await f.runningChildren(3);
      final a = children.first, b = children[1];
      native.missingTask = a.taskId;
      native.heldTask = b.taskId;
      native.heldDigest = sha256.convert(f.rangeBytes(b)).toString();
      final original = File(await b.filePath());
      await original.parent.create(recursive: true);
      await original.writeAsBytes(f.rangeBytes(b), flush: true);
      final nativeStage = File('${original.parent.path}/.settled-${native.id}.stage');
      await createOwnedRangeStore(nativeStage);
      await packSettledRange(store: nativeStage, source: original, offset: _from(b),
          length: _length(b), totalBytes: f.bytes.length);
      // Swift already staged B while Dart has only received the response for A.
      await f.settle(a);
      await f.waitFor(() => native.boundSeals > 0, 'attempted bound A fallback');
      expect(native.siblingAttested, isFalse);
      expect((await f.snapshot())['nativeIncrementalAssembly'], isTrue);
      if (replaced) {
        final wrong = await original.readAsBytes();
        wrong[0] ^= 0x7f;
        await original.writeAsBytes(wrong, flush: true);
      }
      f.deliverCompletion(b);
      if (replaced) {
        await f.waitFor(() => f.statuses.contains(TaskStatus.paused), 'explicit sibling conflict');
        expect(native.siblingAttested, isFalse);
        expect(await f.target.exists(), isFalse);
        expect(await f.readStageRange(nativeStage, b), f.rangeBytes(b));
        expect(await original.exists(), isTrue);
        expect(f.statuses, isNot(contains(TaskStatus.complete)));
      } else {
        await f.waitForPacked(b);
        await f.waitFor(() => native.siblingAttested, 'retry A after durable B');
        await f.settle(children.last);
        await f.expectPublished();
        expect(f.admissions, hasLength(3));
        expect(f.statuses, isNot(contains(TaskStatus.paused)));
      }
    });
  }

  test('fallback validates actual assembled bytes after post-preflight source replacement', () async {
    final native = _IncrementalFixture()..loseAck = true;
    File? swap;
    var swapped = false;
    await create(incremental: native, availableStorage: (path) async {
      if (path.endsWith('.parts')) return null;
      if (swap != null && !swapped && native.boundSeals > 0) {
        final bytes = await swap!.readAsBytes();
        bytes[0] ^= 0x7f;
        await swap!.writeAsBytes(bytes, flush: true);
        swapped = true;
      }
      return 512 * 1024 * 1024;
    });
    final children = await f.runningChildren(3);
    swap = await f.settle(children.first);
    await f.waitFor(() => native.boundSeals == 1, 'bound handoff');
    for (final child in children.skip(1)) {
      await f.settle(child);
    }
    await f.waitFor(() => f.statuses.contains(TaskStatus.paused), 'reject changed staging');
    expect(swapped, isTrue);
    expect(await swap!.exists(), isTrue);
    expect(await f.target.exists(), isFalse);
    expect(f.statuses, isNot(contains(TaskStatus.complete)));
    expect(f.admissions, hasLength(3));
  });

  for (final mode in ['complete', 'partial', 'same-size stale stage']) {
    test('native foreground to background handoff: $mode', () async {
      final native = _NativeStageFixture(mode);
      await create(native: native);
      final children = await f.runningChildren(3);
      final metadata = jsonDecode(children.first.metaData) as Map;
      expect(metadata['nativeAssemblyId'], native.id);
      expect(metadata['nativeAssemblyTotal'], f.bytes.length);
      // First completion with Flutter running. Its numbered source is retained;
      // this must not start a competing Dart writer before the background leg.
      final first = await f.settle(children.first);
      await f.coordinator.flushPendingUpdates();
      await f.coordinator.flushPendingUpdates();
      expect(await first.exists(), isTrue);
      expect((await f.snapshot())['settledStoreId'], isNull);
      expect(native.claims, 0);
      expect(native.retires, 0);
      // Native finishes its byte work and hands off a sealed copy; the normal
      // Flutter callback queue independently validates the original responses.
      for (final child in children.skip(1)) {
        final file = File(await child.filePath());
        await file.writeAsBytes(f.rangeBytes(child), flush: true);
      }
      native.bytes = f.bytes;
      expect(await f.target.exists(), isFalse);
      for (final child in children.skip(1)) {
        f.deliverCompletion(child);
      }
      await f.expectPublished();
      expect(native.claims, 1);
      expect(
        f.events.contains('assembly.nativeStageAdopted'),
        mode == 'complete',
      );
      expect(native.retires, greaterThanOrEqualTo(1));
      expect(await f.target.readAsBytes(), orderedEquals(f.bytes));
    });
  }

  test(
    'lost native claim reply falls back without orphaning owned bytes',
    () async {
      final native = _NativeStageFixture('lost reply');
      await create(native: native);
      final children = await f.runningChildren(3);
      native.bytes = f.bytes;
      for (final child in children) {
        await f.settle(child);
      }
      await f.expectPublished();
      expect(native.claims, 1);
      expect(native.discardedUnadopted, isTrue);
      expect(await native.transferred!.exists(), isFalse);
      expect(f.events, isNot(contains('assembly.nativeStageAdopted')));
    },
  );

  // Final publication tests exercise both sides of the native handoff.
  for (final mode in ['complete', 'lost reply']) {
    for (final failure in [
      'busy',
      'false',
      'lost publish ACK',
      'second ACK lost',
    ]) {
      test(
        'fully settled $mode completes without Resume after $failure',
        () async {
          final native = _NativeStageFixture(mode);
          var attempts = 0;
          await create(
            native: native,
            publish: (source, target, total) async {
              if (++attempts == 1) {
                if (failure == 'busy') {
                  throw FileSystemException(
                    'Interrupted exclusive publish',
                    target.path,
                    const OSError('EBUSY', 16),
                  );
                }
                if (failure == 'false' || failure == 'second ACK lost')
                  return false;
                expect(
                  await publishCompletedTestFile(source, target, total),
                  isTrue,
                );
                throw TimeoutException(
                  'Exclusive rename committed; reply lost',
                );
              }
              if (failure == 'second ACK lost') {
                expect(
                  await publishCompletedTestFile(source, target, total),
                  isTrue,
                );
                throw FileSystemException(
                  'Ambiguous native error after rename',
                  target.path,
                  const OSError('EIO', 5),
                );
              }
              return publishCompletedTestFile(source, target, total);
            },
          );
          final children = await f.runningChildren(3);
          native.bytes = f.bytes;
          for (final child in children) {
            await f.settle(child);
          }
          await f.waitFor(
            () =>
                f.statuses.contains(TaskStatus.paused) ||
                f.statuses.contains(TaskStatus.complete),
            'local publication outcome',
          );
          expect(f.statuses, isNot(contains(TaskStatus.paused)));
          await f.expectPublished();
          expect(attempts, failure == 'lost publish ACK' ? 1 : 2);
          expect(f.admissions, hasLength(children.length));
          expect(
            f.events.contains('assembly.nativeStageAdopted'),
            mode == 'complete',
          );
        },
      );
    }
  }

  test('native cache miss and one missing headroom reading still finish with only one range free', () async {
    final native = _NativeStageFixture('partial');
    var lostProbe = false;
    await create(
      native: native,
      availableStorage: (_) async {
        if (native.claims == 0) return 512 * 1024 * 1024;
        if (!lostProbe) {
          lostProbe = true;
          return null;
        }
        // Enough for the largest individual 32 KiB range, never for a second
        // complete 96 KiB episode. All three original ranges are already local.
        return kParallelAssemblyStorageReserveBytes + 33 * 1024;
      },
    );
    final children = await f.runningChildren(3);
    native.bytes = f.bytes;
    for (final child in children) {
      await f.settle(child);
    }
    await f.waitFor(
      () =>
          f.statuses.contains(TaskStatus.paused) ||
          f.statuses.contains(TaskStatus.complete),
      'local fallback outcome',
    );
    expect(lostProbe, isTrue);
    expect(f.statuses, isNot(contains(TaskStatus.paused)));
    await f.expectPublished();
    expect(f.admissions, hasLength(children.length));
    expect(f.events, contains('assembly.finalRangeRetry'));
  });

  for (final phase in ['adopt', 'ready']) {
    for (final afterRename in [false, true]) {
      test(
        'native $phase manifest ACK lost afterRename=$afterRename does not pause',
        () async {
          final native = _NativeStageFixture('complete');
          final io = _RejectDigestCheckpoint(
            phase: phase,
            afterRename: afterRename,
          );
          await IOOverrides.runWithIOOverrides(() async {
            await create(native: native);
            io.tempPath = '${f.manifest.path}.tmp';
            final children = await f.runningChildren(3);
            native.bytes = f.bytes;
            for (final child in children) {
              await f.settle(child);
            }
            await f.waitFor(
              () =>
                  f.statuses.contains(TaskStatus.paused) ||
                  f.statuses.contains(TaskStatus.complete),
              'checkpoint retry outcome',
            );
            expect(io.rejected, 1);
            expect(f.statuses, isNot(contains(TaskStatus.paused)));
            await f.expectPublished();
            expect(f.admissions, hasLength(children.length));
          }, io);
        },
      );
    }
  }

  for (final onSecond in [false, true]) {
    test(
      'user pause wins while settled publish ACK is pending (second=$onSecond)',
      () async {
        final native = _NativeStageFixture('complete');
        final entered = Completer<void>();
        final release = Completer<void>();
        var attempts = 0;
        await create(
          native: native,
          publish: (source, target, total) async {
            if (++attempts == 1 && onSecond) return false;
            expect(
              await publishCompletedTestFile(source, target, total),
              isTrue,
            );
            entered.complete();
            await release.future;
            return true;
          },
        );
        final children = await f.runningChildren(3);
        native.bytes = f.bytes;
        for (final child in children) {
          await f.settle(child);
        }
        await entered.future.timeout(const Duration(seconds: 5));
        final fenced = Completer<void>();
        final stopped = f.coordinator.pause(
          f.parent,
          beforePause: () async {
            fenced.complete();
          },
        );
        await fenced.future;
        release.complete();
        expect(await stopped, isTrue);
        expect(f.statuses, isNot(contains(TaskStatus.complete)));
        expect(await f.target.readAsBytes(), orderedEquals(f.bytes));
        // A real user resume can confirm the already-committed move from disk.
        await f.reopen();
        expect(await f.start(), isTrue);
        await f.expectPublished();
        expect(f.admissions, isEmpty);
        expect(attempts, onSecond ? 2 : 1);
      },
    );
  }

  for (final refusal in [
    'ENOSPC',
    'EEXIST',
    'ENOTSUP',
    'ambiguous twice',
    'changed target',
  ]) {
    test('settled publication does not mask $refusal', () async {
      final native = _NativeStageFixture('complete');
      var attempts = 0;
      await create(
        native: native,
        publish: (source, target, total) async {
          attempts++;
          if (refusal == 'ambiguous twice') return false;
          if (refusal == 'changed target') {
            expect(
              await publishCompletedTestFile(source, target, total),
              isTrue,
            );
            final foreign = Uint8List.fromList(f.bytes)..[0] ^= 0xff;
            await target.writeAsBytes(foreign, flush: true);
            throw TimeoutException('Published target subsequently replaced');
          }
          throw FileSystemException(
            'Explicit refusal',
            target.path,
            OSError(
              refusal,
              {'ENOSPC': 28, 'EEXIST': 17, 'ENOTSUP': 45}[refusal]!,
            ),
          );
        },
      );
      final children = await f.runningChildren(3);
      native.bytes = f.bytes;
      for (final child in children) {
        await f.settle(child);
      }
      await f.waitFor(
        () => f.statuses.contains(TaskStatus.paused),
        'evidence retained',
      );
      expect(f.statuses, isNot(contains(TaskStatus.complete)));
      expect(attempts, refusal == 'ambiguous twice' ? 2 : 1);
      expect(f.admissions, hasLength(children.length));
      for (final child in children) {
        expect(
          await File(await child.filePath()).readAsBytes(),
          f.rangeBytes(child),
        );
      }
      expect(await f.target.exists(), refusal == 'changed target');
    });
  }

  for (final unknown in [false, true]) {
    test(
      'late native owner blocks ambiguous ready rename: lookup unknown=$unknown',
      () async {
        final native = _NativeStageFixture('complete');
        final live = <String>{};
        late DownloadTask childWithOwner;
        var moves = 0;
        var cold = false;
        await create(
          native: native,
          owners: () async {
            if (unknown && cold && live.isNotEmpty)
              throw TimeoutException('inventory offline');
            return {...live};
          },
          publish: (source, target, total) async {
            expect(
              await publishCompletedTestFile(source, target, total),
              isTrue,
            );
            moves++;
            live.add(childWithOwner.taskId);
            throw TimeoutException('Lost native publication ACK');
          },
        );
        final children = await f.runningChildren(3);
        childWithOwner = children.first;
        native.bytes = f.bytes;
        for (final child in children) {
          await f.settle(child);
        }
        await f.waitFor(
          () => moves == 1,
          'commit with concurrent reported owner',
        );
        await f.coordinator.flushPendingUpdates();
        expect(f.statuses, isNot(contains(TaskStatus.complete)));
        expect(f.statuses, isNot(contains(TaskStatus.paused)));
        expect(await File(await childWithOwner.filePath()).exists(), isTrue);
        cold = true;
        await f.reopen();
        // Cold restore still sees the ready checkpoint although the stage was
        // renamed and _reconcileSettledParts found the intact originals.
        expect(
          await f.start(),
          isTrue,
          reason: 'owner-wait is active, not a rejected start',
        );
        expect(f.statuses, isNot(contains(TaskStatus.complete)));
        expect(await File(await childWithOwner.filePath()).exists(), isTrue);
        live.clear();
        await f.expectPublished();
        expect(moves, 1);
        expect(f.admissions, isEmpty);
      },
    );
  }

  test('unknown ownership after second negative ACK never dispatches a third rename', () async {
    final native = _NativeStageFixture('complete');
    var attempts = 0;
    var permitExplicitResume = false;
    var ownerUnavailable = false;
    final ownerWait = Completer<void>();
    await create(
      native: native,
      owners: () async {
        if (ownerUnavailable) {
          if (!ownerWait.isCompleted) ownerWait.complete();
          throw TimeoutException(
            'inventory snapshot unavailable after second ACK',
          );
        }
        return <String>{};
      },
      publish: (source, target, total) async {
        attempts++;
        if (permitExplicitResume)
          return publishCompletedTestFile(source, target, total);
        if (attempts == 2) ownerUnavailable = true;
        return false;
      },
    );
    final children = await f.runningChildren(3);
    native.bytes = f.bytes;
    for (final child in children) {
      await f.settle(child);
    }
    await ownerWait.future.timeout(const Duration(seconds: 5));
    ownerUnavailable = false;
    await f.waitFor(
      () => f.statuses.contains(TaskStatus.paused),
      'exhausted local retry',
    );
    expect(attempts, 2);
    expect(f.statuses, isNot(contains(TaskStatus.complete)));
    expect(await f.target.exists(), isFalse);
    for (final child in children) {
      expect(
        await File(await child.filePath()).readAsBytes(),
        f.rangeBytes(child),
      );
    }
    permitExplicitResume = true;
    expect(await f.start(), isTrue);
    await f.expectPublished();
    expect(attempts, 3);
    expect(f.admissions, hasLength(children.length));
  });

  // Ordinary pause/cancel and retry of the native handoff itself.
  test('pause during native claim never publishes; same-nonce cold resume verifies again', () async {
    final native = _NativeStageFixture('gate');
    await create(native: native);
    final children = await f.runningChildren(3);
    native.bytes = f.bytes;
    for (final child in children) {
      await f.settle(child);
    }
    await native.started.future.timeout(const Duration(seconds: 5));
    final paused = f.coordinator.pause(f.parent);
    native.release.complete();
    expect(await paused, isTrue);
    expect(await f.target.exists(), isFalse);
    for (final child in children) {
      expect(await File(await child.filePath()).exists(), isTrue);
    }
    final originalId = native.id;
    await f.reopen();
    expect(await f.start(), isTrue);
    await f.expectPublished();
    expect(native.id, originalId);
    expect(native.begins, 2);
    expect(native.claims, 2);
    expect(f.admissions, isEmpty);
  });

  test('refreshing source drops native nonce and never reuses prior ranges from cache', () async {
    final native = _NativeStageFixture('complete');
    await create(native: native);
    final children = await f.runningChildren(3);
    await f.settle(children.first);
    await f.coordinator.flushPendingUpdates();
    expect(await f.coordinator.pause(f.parent), isTrue);
    final renewed = await f.coordinator.replaceSource(
      f.parent,
      url: 'https://files.example.test/fixed-renewed.mp4',
      headers: {},
    );
    expect(renewed, isNotNull);
    expect(native.retires, 1);
    expect((await f.snapshot())['nativeAssemblyId'], isNull);
    await f.reopen();
    expect(await f.coordinator.start(renewed!, f.bytes.length), isTrue);
    await f.finishAdmissions(2, excludedTaskId: children.first.taskId);
    await f.expectPublished();
    expect(native.claims, 0);
    for (final task in f.admissions) {
      expect(
        (jsonDecode(task.metaData) as Map).containsKey('nativeAssemblyId'),
        isFalse,
      );
    }
  });

  test(
    'deleting during native claim retires private stage without publication',
    () async {
      final native = _NativeStageFixture('gate');
      await create(native: native);
      final children = await f.runningChildren(3);
      native.bytes = f.bytes;
      for (final child in children) {
        await f.settle(child);
      }
      await native.started.future.timeout(const Duration(seconds: 5));
      final deleted = f.coordinator.cancel(f.parent);
      // Let cancel's already-registered restore Future settle before the native
      // claim replies. No timer duration or filesystem polling is assumed.
      await Future<void>.delayed(Duration.zero);
      native.release.complete();
      await deleted;
      expect(await f.target.exists(), isFalse);
      expect(f.statuses, isNot(contains(TaskStatus.complete)));
      expect(native.discardedUnadopted, isTrue);
      expect(await native.transferred!.exists(), isFalse);
    },
  );

  test(
    'unsupported native enrollment leaves normal early reclamation enabled',
    () async {
      final native = _NativeStageFixture('unsupported');
      await create(native: native);
      final first = (await f.runningChildren(3)).first;
      expect(
        (jsonDecode(first.metaData) as Map).containsKey('nativeAssemblyId'),
        isFalse,
      );
      await f.settle(first);
      await f.waitForPacked(first);
      expect(native.claims, 0);
    },
  );

  test('native enrollment retires before low-space fallback', () async {
    final native = _NativeStageFixture('partial');
    // Enough to settle one numbered part, not enough for both remaining copies.
    await create(
      native: native,
      availableStorage: (_) async =>
          kParallelAssemblyStorageReserveBytes + 50 * 1024,
    );
    final first = (await f.runningChildren(3)).first;
    await f.settle(first);
    await f.waitForPacked(first);
    expect(native.retires, 1);
    expect(native.claims, 0);
  });

  test(
    'out-of-order settled range is committed while siblings are live',
    () async {
      await create();
      final children = await f.runningChildren(3);
      final ordered = [...children]
        ..sort((a, b) => _from(a).compareTo(_from(b)));
      final last = ordered.last;
      final lastFile = await f.settle(last);
      final stage = await f.waitForPacked(last);

      expect(await lastFile.exists(), isFalse);
      expect(await f.target.exists(), isFalse);
      expect(f.coordinator.activeConnectionCountFor(f.parent.taskId), 2);
      expect(f.coordinator.durableBytesFor(f.parent.taskId), _length(last));
      expect(await f.readStageRange(stage, last), f.rangeBytes(last));

      // Replayed native completion for the same attempt is harmless even
      // though its numbered file has already been reclaimed.
      f.deliverCompletion(last);
      await f.coordinator.flushPendingUpdates();
      expect(f.coordinator.durableBytesFor(f.parent.taskId), _length(last));
      expect(await lastFile.exists(), isFalse);

      await f.settle(ordered[1]);
      await f.waitForPacked(ordered[1]);
      await f.settle(ordered.first);
      await f.expectPublished();
      expect(await stage.exists(), isFalse);
    },
  );

  test(
    'one active connection still packs before the next range completes',
    () async {
      await create(connections: 1);
      final first = (await f.runningChildren(1)).single;
      await f.settle(first);
      final stage = await f.waitForPacked(first);
      expect(await stage.exists(), isTrue);
      expect(await f.target.exists(), isFalse);

      final seen = {first.taskId};
      for (var i = 1; i < 3; i++) {
        final next = await f.nextAdmission(seen);
        seen.add(next.taskId);
        f.markRunning(next);
        await f.settle(next);
      }
      await f.expectPublished();
    },
  );

  test(
    'pause and relaunch recover packed bytes without requesting them again',
    () async {
      await create();
      final children = await f.runningChildren(3);
      final packed = children.last;
      final file = await f.settle(packed);
      final stage = await f.waitForPacked(packed);
      expect(await f.coordinator.pause(f.parent), isTrue);
      await f.reopen();
      expect(await file.exists(), isFalse);
      expect(await stage.exists(), isTrue);

      expect(await f.start(), isTrue);
      expect(f.coordinator.durableBytesFor(f.parent.taskId), _length(packed));
      await f.finishAdmissions(2, excludedTaskId: packed.taskId);
      await f.expectPublished();
    },
  );

  test(
    'interruption after manifest commit but before deletion stays exact',
    () async {
      await create();
      final children = await f.runningChildren(3);
      final packed = children.last;
      final file = await f.settle(packed);
      await f.waitForPacked(packed);
      expect(await f.coordinator.pause(f.parent), isTrue);
      await f.reopen();

      // Re-create the intermediate durable state: both the committed stage
      // bytes and the original validated range still exist at relaunch.
      await file.writeAsBytes(f.rangeBytes(packed), flush: true);
      expect(await f.start(), isTrue);
      expect(f.coordinator.durableBytesFor(f.parent.taskId), _length(packed));
      await f.finishAdmissions(2, excludedTaskId: packed.taskId);
      await f.expectPublished();
    },
  );

  test('failed digest checkpoint never deletes the numbered source', () async {
    final io = _RejectDigestCheckpoint();
    await IOOverrides.runWithIOOverrides(() async {
      await create();
      io.tempPath = '${f.manifest.path}.tmp';
      final children = await f.runningChildren(3);
      final part = children.last;
      final numbered = await f.settle(part);
      await f.waitFor(
        () => io.rejected == 1,
        'injected digest checkpoint failure',
      );
      await f.coordinator.flushPendingUpdates();
      final checkpoint = await f.snapshot();
      expect(f.savedPart(checkpoint, part)['settledDigest'], isNull);
      expect(await numbered.readAsBytes(), f.rangeBytes(part));
      expect(await f.target.exists(), isFalse);
      expect(await f.coordinator.pause(f.parent), isTrue);
      expect(await numbered.readAsBytes(), f.rangeBytes(part));
    }, io);
  });

  for (final damage in ['missing', 'same-size corruption', 'symlink']) {
    test('damaged durable stage cannot publish or credit bytes ($damage)', () async {
      await create();
      final children = await f.runningChildren(3);
      final part = children.last;
      final numbered = await f.settle(part);
      final stage = await f.waitForPacked(part);
      expect(await f.coordinator.pause(f.parent), isTrue);
      await f.reopen();
      expect(await numbered.exists(), isFalse);

      final foreign = File('${f.root.path}/unrelated');
      if (damage == 'same-size corruption') {
        final originalLength = await stage.length();
        final file = await stage.open(mode: FileMode.append);
        try {
          await file.setPosition(_from(part));
          await file.writeByte(f.rangeBytes(part).first ^ 0xff);
          await file.flush();
        } finally {
          await file.close();
        }
        expect(await stage.length(), originalLength);
      } else {
        await stage.delete();
        if (damage == 'symlink') {
          await foreign.writeAsBytes(f.bytes, flush: true);
          await Link(stage.path).create(foreign.path);
        }
      }
      await f
          .start(); // Retry the missing range or fail safely; never credit it.
      await f.coordinator.flushPendingUpdates();
      expect(await f.target.exists(), isFalse);
      expect(f.statuses, isNot(contains(TaskStatus.complete)));
      expect(f.coordinator.durableBytesFor(f.parent.taskId) ?? 0, 0);
      if (damage == 'symlink') {
        expect(await foreign.readAsBytes(), f.bytes);
      }
    });
  }

  test(
    'source renewal verifies packed bytes before preserving progress',
    () async {
      const rejected = 'https://files.example.test/different.mp4';
      const renewed = 'https://files.example.test/renewed.mp4';
      final probed = <String>[];
      await create(
        verifySource: (task, file, size, total) async {
          if (task.url == rejected || task.url == renewed) {
            expect(await file.readAsBytes(), f.rangeBytes(task));
            expect(file.path, isNot(await task.filePath()));
            probed.add(task.url);
            return (
              matches: task.url == renewed,
              validator: '"stable-range-fixture"',
            );
          }
          return verifiedSavedTestRange(task, file, size, total);
        },
      );
      final parts = await f.runningChildren(3);
      final packed = parts.last;
      final numbered = await f.settle(packed);
      final stage = await f.waitForPacked(packed);
      expect(await f.coordinator.pause(f.parent), isTrue);
      f.admissions.clear();
      f.statuses.clear();

      final wrong = await f.coordinator.replaceSource(
        f.parent,
        url: rejected,
        headers: {},
      );
      expect(wrong, isNull);
      expect(await f.target.exists(), isFalse);
      expect(await numbered.exists(), isFalse);
      expect(await f.readStageRange(stage, packed), f.rangeBytes(packed));

      final correct = await f.coordinator.replaceSource(
        f.parent,
        url: renewed,
        headers: {},
      );
      expect(correct, isNotNull);
      expect(probed, [rejected, renewed]);
      expect(await f.coordinator.start(correct!, f.bytes.length), isTrue);
      await f.finishAdmissions(2, excludedTaskId: packed.taskId);
      await f.expectPublished();
      expect(f.admissions.map((task) => task.url), everyElement(renewed));
    },
  );

  test('storage pressure preserves the authoritative numbered file', () async {
    await create(availableStorage: (_) async => 0);
    final children = await f.runningChildren(3);
    final part = children.last;
    final numbered = await f.settle(part);
    await f.coordinator.flushPendingUpdates();
    expect(await f.coordinator.pause(f.parent), isTrue);

    final data = await f.snapshot();
    expect(f.savedPart(data, part)['settledDigest'], isNull);
    expect(await numbered.readAsBytes(), f.rangeBytes(part));
    expect(await f.target.exists(), isFalse);
  });

  test('complete mixed ranges publish after transient storage probe failure without resume', () async {
    var rejected = 0;
    var missNext = false;
    await create(availableStorage: (_) async {
      if (missNext) {
        missNext = false;
        rejected++;
        return null;
      }
      return 512 * 1024 * 1024;
    });
    final children = await f.runningChildren(3);
    await f.settle(children[0]);
    await f.waitForPacked(children[0]);
    missNext = true;
    final numbered = await f.settle(children[1]);
    await f.waitFor(() => rejected == 1, 'one lost free-space reading');
    await f.coordinator.flushPendingUpdates();
    expect(await numbered.readAsBytes(), f.rangeBytes(children[1]));
    expect(await f.target.exists(), isFalse);
    await f.settle(children[2]);
    await f.waitFor(() => f.statuses.contains(TaskStatus.paused) ||
        f.statuses.contains(TaskStatus.complete), 'automatic finalization');
    expect(f.statuses, isNot(contains(TaskStatus.paused)));
    await f.expectPublished();
    expect(f.admissions.map((task) => task.taskId), children.map((task) => task.taskId));
  });

  test('complete mixed ranges under sustained storage pressure retain sources and pause', () async {
    var tight = false;
    var misses = 0;
    await create(availableStorage: (_) async {
      if (!tight) return 512 * 1024 * 1024;
      misses++;
      return 0;
    });
    final children = await f.runningChildren(3);
    await f.settle(children[0]);
    final stage = await f.waitForPacked(children[0]);
    tight = true;
    final second = await f.settle(children[1]);
    await f.waitFor(() => misses > 0, 'low storage');
    final third = await f.settle(children[2]);
    await f.waitFor(() => f.statuses.contains(TaskStatus.paused), 'persistent low storage pause');
    await f.coordinator.flushPendingUpdates();
    expect(misses, 2);
    expect(f.assemblyFailures.map((failure) => failure.reason),
        [ParallelAssemblyFailureReason.insufficientStorage]);
    expect(await f.readStageRange(stage, children[0]), f.rangeBytes(children[0]));
    expect(await second.readAsBytes(), f.rangeBytes(children[1]));
    expect(await third.readAsBytes(), f.rangeBytes(children[2]));
    expect(await f.target.exists(), isFalse);
    expect(f.statuses, isNot(contains(TaskStatus.complete)));
    expect(f.admissions, hasLength(3));
  });


  for (final command in ['pause', 'relaunch', 'missing numbered source']) {
    test('mixed final retry respects $command', () async {
      var missNext = false;
      var missed = false;
      await create(
        recoveryDelay: const Duration(milliseconds: 350),
        availableStorage: (_) async {
          if (missNext) {
            missNext = false;
            missed = true;
            throw TimeoutException('Injected temporary disk probe outage');
          }
          return 512 * 1024 * 1024;
        },
      );
      final children = await f.runningChildren(3);
      await f.settle(children.first);
      final stage = await f.waitForPacked(children.first);
      missNext = true;
      final original = await f.settle(children[1]);
      await f.waitFor(() => missed, 'one lost free-space probe');
      await f.coordinator.flushPendingUpdates();
      if (command == 'missing numbered source') await original.delete();
      final last = await f.settle(children.last);
      await f.waitFor(() => f.events.contains('assembly.finalRangeRetry'),
          'automatic retry queued');
      if (command == 'relaunch') {
        await f.reopen();
        expect(await f.start(), isTrue);
        await f.expectPublished();
        expect(f.admissions, isEmpty);
        expect(f.statuses, isNot(contains(TaskStatus.paused)));
        return;
      }
      if (command == 'pause') {
        expect(await f.coordinator.pause(f.parent), isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 400));
        expect(await original.readAsBytes(), f.rangeBytes(children[1]));
      }
      await f.waitFor(() => f.statuses.contains(TaskStatus.paused), 'safe pause');
      expect(await f.target.exists(), isFalse);
      expect(f.statuses, isNot(contains(TaskStatus.complete)));
      expect(f.events.where((event) => event == 'assembly.finalRangeRetry'), hasLength(1));
      expect(f.assemblyFailures, isEmpty);
      expect(await f.readStageRange(stage, children.first), f.rangeBytes(children.first));
      expect(await last.readAsBytes(), f.rangeBytes(children.last));
      expect(f.admissions, hasLength(3));
    });
  }

  for (final rejection in ['withdrawal rejected', 'ownership unknown', 'cancel rejected']) {
    test('rejected stop during final local retry does not strand complete bytes: $rejection', () async {
      var missNext = false;
      var rejectOwnerOnce = false;
      await create(
        recoveryDelay: const Duration(milliseconds: 120),
        owners: () async {
          if (rejectOwnerOnce) {
            rejectOwnerOnce = false;
            throw TimeoutException('unavailable owner inventory');
          }
          return <String>{};
        },
        availableStorage: (_) async {
          if (missNext) {
            missNext = false;
            return null;
          }
          return 512 * 1024 * 1024;
        },
      );
      final children = await f.runningChildren(3);
      await f.settle(children.first);
      await f.waitForPacked(children.first);
      missNext = true;
      await f.settle(children[1]);
      await f.waitFor(() => !missNext, 'failed pack probe');
      await f.settle(children.last);
      await f.waitFor(() => f.events.contains('assembly.finalRangeRetry'), 'pending local retry');
      if (rejection == 'ownership unknown') {
        rejectOwnerOnce = true;
        expect(await f.coordinator.pause(f.parent), isFalse);
      } else {
        Future<void> reject() async {
          // The old retry wakes while this user's stop is pending.
          await Future<void>.delayed(const Duration(milliseconds: 180));
          throw StateError('Native stop rejected');
        }
        var failed = false;
        try {
          if (rejection == 'withdrawal rejected') {
            await f.coordinator.pause(f.parent, beforePause: reject);
          } else {
            await f.coordinator.cancel(f.parent, beforeCancel: reject);
          }
        } on StateError {
          failed = true;
        }
        expect(failed, isTrue);
      }
      await f.expectPublished();
      expect(f.statuses, isNot(contains(TaskStatus.paused)));
      expect(f.admissions, hasLength(3));
    });
  }

  test('legacy v7 checkpoint can still finish using the saved range', () async {
    await create(reclaim: false);
    final children = await f.runningChildren(3);
    final legacy = children.last;
    final numbered = await f.settle(legacy);
    await f.coordinator.flushPendingUpdates();
    expect(await f.coordinator.pause(f.parent), isTrue);
    await f.reopen(reclaim: true);

    final data = await f.snapshot();
    data['schemaVersion'] = 7;
    data.remove('settledStoreId');
    for (final part in (data['parts'] as List).cast<Map>()) {
      part.remove('settledDigest');
    }
    await f.manifest.writeAsString(jsonEncode(data), flush: true);
    expect(await numbered.readAsBytes(), f.rangeBytes(legacy));
    expect(await f.start(), isTrue);
    await f.finishAdmissions(2, excludedTaskId: legacy.taskId);
    await f.expectPublished();
  });

  test('unknown and late native owners block unlink and publication', () async {
    var inventoryUnknown = false;
    var rejectedLookups = 0;
    final live = <String>{};
    await create(
      owners: () async {
        if (inventoryUnknown) {
          rejectedLookups++;
          throw TimeoutException('Native owner inventory unavailable');
        }
        return Set<String>.of(live);
      },
    );
    final parts = await f.runningChildren(3);
    final first = parts.first;
    inventoryUnknown = true;
    final numbered = await f.settle(first);
    await f.waitFor(() => rejectedLookups > 0, 'unavailable owner inventory');
    await f.coordinator.flushPendingUpdates();
    expect(f.savedPart(await f.snapshot(), first)['settledDigest'], isNotNull);
    expect(await numbered.readAsBytes(), f.rangeBytes(first));
    expect(await f.target.exists(), isFalse);

    inventoryUnknown = false;
    live.add(first.taskId); // A later snapshot still names a native owner.
    for (final part in parts.skip(1)) {
      await f.settle(part);
    }
    await f.waitFor(() {
      if (!f.manifest.existsSync()) return false;
      final state =
          jsonDecode(f.manifest.readAsStringSync()) as Map<String, dynamic>;
      return parts.every(
        (part) => f.savedPart(state, part)['settledDigest'] != null,
      );
    }, 'all validated range checkpoints while a late owner remains');
    await f.coordinator.flushPendingUpdates();
    expect(f.statuses, isNot(contains(TaskStatus.complete)));
    expect(await f.target.exists(), isFalse);
    expect(await numbered.readAsBytes(), f.rangeBytes(first));

    // Once native ownership is demonstrably clear, the coordinator's own
    // recovery timer must publish. No new callback, relaunch, or range.
    f.admissions.clear();
    live.clear();
    await f.expectPublished();
    expect(f.admissions, isEmpty);
  });

  test(
    'pause while native inventory is pending preserves the duplicate',
    () async {
      final inventoryEntered = Completer<void>();
      final inventory = Completer<Set<String>>();
      DownloadTask? holdFor;
      await create(
        owners: () {
          final part = holdFor;
          if (part != null &&
              !inventoryEntered.isCompleted &&
              f.manifest.existsSync()) {
            final state = jsonDecode(
              f.manifest.readAsStringSync(),
            ) as Map<String, dynamic>;
            if (f.savedPart(state, part)['settledDigest'] != null) {
              inventoryEntered.complete();
              return inventory.future;
            }
          }
          return Future.value(<String>{});
        },
      );
      final children = await f.runningChildren(3);
      final settled = children.first;
      holdFor = settled;
      final numbered = await f.settle(settled);
      try {
        await inventoryEntered.future.timeout(const Duration(seconds: 5));
        final pauseRequested = Completer<void>();
        final paused = f.coordinator.pause(
          f.parent,
          beforePause: () async => pauseRequested.complete(),
        );
        await pauseRequested.future.timeout(const Duration(seconds: 5));
        inventory.complete(<String>{});
        expect(await paused, isTrue);
      } finally {
        if (!inventory.isCompleted) inventory.complete(<String>{});
      }
      expect(await numbered.readAsBytes(), f.rangeBytes(settled));
      expect(
        f.savedPart(await f.snapshot(), settled)['settledDigest'],
        isNotNull,
      );
      expect(await f.target.exists(), isFalse);
      await f.reopen();
      expect(await f.start(), isTrue);
      await f.finishAdmissions(2, excludedTaskId: settled.taskId);
      await f.expectPublished();
    },
  );

  for (final changeIncumbent in [false, true]) {
    test(
      'relaunch after the packed publication rename (change: $changeIncumbent)',
      () async {
        var moveCount = 0;
        late String checkpointAtRename;
        File? renamedStage;
        await create(
          publish: (source, target, total) async {
            checkpointAtRename = await f.manifest.readAsString();
            final checkpoint =
                jsonDecode(checkpointAtRename) as Map<String, dynamic>;
            expect(checkpoint['readyToPublish']['sourcePath'], source.path);
            expect(source.path, endsWith('.stage'));
            expect(
              await publishCompletedTestFile(source, target, total),
              isTrue,
            );
            renamedStage = source;
            moveCount++;
            // Simulate process death, not a lost ACK in a still-live session.
            unawaited(f.coordinator.dispose());
            throw FileSystemException(
              'Simulated interruption after publication rename',
              target.path,
            );
          },
        );
        final parts = await f.runningChildren(3);
        for (final part in parts) {
          await f.settle(part);
        }
        await f.waitFor(() => moveCount == 1, 'single published stage rename');
        await f.coordinator.flushPendingUpdates();
        expect(f.statuses, isNot(contains(TaskStatus.complete)));
        expect(await renamedStage!.exists(), isFalse);
        expect(await f.target.readAsBytes(), f.bytes);
        await f.reopen();
        // Match the exact durable bytes at rename, before any post-rename
        // status handling or cleanup could run.
        await f.manifest.writeAsString(checkpointAtRename, flush: true);

        // The now-empty payload directory may not survive the crash window.
        await renamedStage!.parent.delete();
        if (!changeIncumbent) {
          await f.start();
          await f.expectPublished();
          expect(await f.manifest.exists(), isFalse);
        } else {
          final foreign = Uint8List.fromList(f.bytes)..[0] ^= 0xff;
          await f.target.writeAsBytes(foreign, flush: true);
          await f.start();
          await f.coordinator.flushPendingUpdates();
          expect(f.statuses, isNot(contains(TaskStatus.complete)));
          expect(await f.target.readAsBytes(), foreign);
          expect(await f.manifest.exists(), isTrue);
        }
        expect(moveCount, 1);
        expect(f.admissions, isEmpty);
      },
    );
  }

  test(
    'cancel removes owned staging but never writes an incumbent target',
    () async {
      await create();
      final children = await f.runningChildren(3);
      final part = children.last;
      await f.settle(part);
      final stage = await f.waitForPacked(part);
      const incumbent = [30, 42, 51];
      await f.target.writeAsBytes(incumbent, flush: true);
      await f.coordinator.cancel(f.parent);
      for (final other in children.where((child) => child != part)) {
        f.deliverCompletion(other);
      }
      await f.coordinator.flushPendingUpdates();
      expect(await stage.exists(), isFalse);
      expect(await f.target.readAsBytes(), incumbent);
      expect(f.statuses, isNot(contains(TaskStatus.complete)));
    },
  );
}

final _header = RegExp(r'^bytes=(\d+)-(\d+)$');
RegExpMatch _rangeOf(DownloadTask task) => _header.firstMatch(
  task.headers.entries
      .firstWhere((entry) => entry.key.toLowerCase() == 'range')
      .value,
)!;
int _from(DownloadTask task) => int.parse(_rangeOf(task)[1]!);
int _to(DownloadTask task) => int.parse(_rangeOf(task)[2]!);
int _length(DownloadTask task) => _to(task) - _from(task) + 1;

typedef _VerifyRange = Future<({bool matches, String? validator})> Function(
  DownloadTask task,
  File file,
  int bytes,
  int resourceSize,
);

typedef _Publish = Future<bool> Function(File source, File target, int bytes);
typedef _OwnerLookup = Future<Set<String>> Function();

// Only the Swift boundary is stubbed here; the coordinator, response validation,
// per-range comparison, durable publication and filesystem are production paths.
final class _NativeStageFixture {
  _NativeStageFixture(this.mode);
  final String mode;
  String? id;
  Uint8List? bytes;
  File? transferred;
  bool discardedUnadopted = false;
  final started = Completer<void>();
  final release = Completer<void>();
  int begins = 0;
  int claims = 0;
  int retires = 0;

  Future<bool> begin(Map<String, Object> request) async {
    begins++;
    id = request['id'] as String;
    return mode != 'unsupported';
  }

  Future<List<String>?> claim(Map<String, Object> request) async {
    claims++;
    if (mode == 'partial') return null;
    expect(request['id'], id);
    final copy = Uint8List.fromList(bytes!);
    if (mode == 'same-size stale stage') copy[0] ^= 0x7f;
    final dir = request['directory'] as String;
    final stage = File('$dir/.settled-$id.stage');
    if (!await stage.exists()) await stage.writeAsBytes(copy, flush: true);
    transferred = stage;
    if (mode == 'lost reply') {
      throw TimeoutException('Native handoff ACK was lost');
    }
    if (mode == 'gate') {
      if (!started.isCompleted) started.complete();
      await release.future;
    }
    return [
      for (final range in request['ranges'] as List<Map<String, Object>>)
        sha256
            .convert(
              copy.sublist(range['from'] as int, (range['to'] as int) + 1),
            )
            .toString(),
    ];
  }

  Future<void> retire(Map<String, Object> request) async {
    retires++;
    // Test double only holds the exact file it created itself. Real Swift's
    // ledger must verify inode + device before unlinking this alias.
    if (request['discardUnadoptedClaim'] == true &&
        transferred != null &&
        await transferred!.exists()) {
      await transferred!.delete();
      discardedUnadopted = true;
    }
  }
}

final class _IncrementalFixture {
  String? id;
  int commits = 0, seals = 0, boundSeals = 0;
  bool loseAck = false, acceptBound = true, siblingAttested = false;
  bool backgrounded = false;
  String? missingTask, heldTask, heldDigest;
  int? heldAttempt, heldFrom, heldTo;
  Future<bool> begin(Map<String, Object> args) async {
    id = args['id'] as String;
    return true;
  }
  Future<String?> commit(Map<String, Object> args) async {
    commits++;
    expect(args['id'], id);
    final r = args['range'] as Map<String, Object>;
    final dir = args['directory'] as String;
    final index = (r['taskId'] as String).split('.').last;
    final source = File('$dir/$index.part');
    final digest = sha256.convert(await source.readAsBytes()).toString();
    expect(r['sourceDigest'], digest);
    if (r['taskId'] == heldTask) {
      heldAttempt = r['attemptGeneration'] as int;
      heldFrom = r['from'] as int;
      heldTo = r['to'] as int;
      if (digest != heldDigest) throw const NativeAssemblyRangeConflict();
    }
    if (loseAck || r['taskId'] == missingTask) throw TimeoutException('lost reply');
    final store = File('$dir/.settled-$id.stage');
    if (!await store.exists()) await createOwnedRangeStore(store);
    return packSettledRange(store: store, source: source, offset: r['from'] as int,
        length: (r['to'] as int) - (r['from'] as int) + 1, totalBytes: args['total'] as int);
  }
  Future<bool> seal(Map<String, Object> args) async {
    seals++;
    final r = args['range'] as Map<String, Object>?;
    if (r != null) {
      boundSeals++;
      expect(r['sourceDigest'], matches(RegExp(r'^[0-9a-f]{64}$')));
      if (!acceptBound) return false;
    }
    if (heldTask != null && args['stopOnly'] != true) {
      final adopted = (args['adopted'] as List?) ?? const [];
      final safe = adopted.whereType<Map>().any((s) => s['taskId'] == heldTask &&
          s['attemptGeneration'] == heldAttempt && s['from'] == heldFrom &&
          s['to'] == heldTo && s['digest'] == heldDigest);
      if (r != null && safe) siblingAttested = true;
      return safe;
    }
    return true;
  }
  Future<void> Function()? onTerminalRetire;
  Future<void> retire(Map<String, Object> args) async {
    if (args['deleteOnConfirmedCancel'] != true) return;
    await onTerminalRetire?.call();
    // The test double is the sole creator in this positive cancellation case.
    final store = File('${args['directory']}/.settled-$id.stage');
    if (await store.exists()) await store.delete();
  }
}

final class _Fixture {
  _Fixture(
    this.root,
    this.connections,
    this.availableStorage,
    this.verifySource,
    this.publish,
    this.owners,
    this.native,
    this.incremental,
    this.recoveryDelay,
  ) : parent = ParallelDownloadTask(
        taskId: 'durable-range-fixture',
        url: 'https://files.example.test/fixed.mp4',
        filename: 'fixed.mp4',
        directory: root.path,
        baseDirectory: BaseDirectory.root,
        chunks: 3,
        allowPause: true,
      );

  static Future<_Fixture> open({
    required int connections,
    required bool reclaim,
    Future<int?> Function(String)? availableStorage,
    _VerifyRange? verifySource,
    _Publish? publish,
    _OwnerLookup? owners,
    _NativeStageFixture? native,
    _IncrementalFixture? incremental,
    Duration recoveryDelay = const Duration(milliseconds: 10),
  }) async {
    final root = await Directory.systemTemp.createTemp('durable-ranges-');
    final result = _Fixture(
      root,
      connections,
      availableStorage,
      verifySource,
      publish,
      owners,
      native,
      incremental,
      recoveryDelay,
    );
    result._startCoordinator(reclaim);
    return result;
  }

  final Directory root;
  final ParallelDownloadTask parent;
  final int connections;
  final Future<int?> Function(String)? availableStorage;
  final _VerifyRange? verifySource;
  final _Publish? publish;
  final _OwnerLookup? owners;
  final _NativeStageFixture? native;
  final _IncrementalFixture? incremental;
  final Duration recoveryDelay;
  final events = <String>[];
  final assemblyFailures = <ParallelAssemblyFailure>[];
  final bytes = Uint8List.fromList(
    List.generate(96 * 1024 + 19, (i) => (i * 13 + (i >> 7)) & 255),
  );
  final _records = <String, TaskRecord>{};
  final admissions = <DownloadTask>[];
  final statuses = <TaskStatus>[];
  late PersistentParallelDownload coordinator;

  File get target => File('${root.path}/fixed.mp4');
  File get manifest => File('${root.path}/app-support/manifest.json');

  void _startCoordinator(bool reclaim) {
    coordinator = PersistentParallelDownload(
      progressiveSettledRangeAssembly: true,
      reclaimSettledRangeFiles: reclaim,
      beginNativeAssembly: native?.begin,
      claimNativeAssembly: native?.claim,
      nativeAssemblyBackgrounded: () => incremental?.backgrounded == true,
      beginIncrementalNativeAssembly: incremental?.begin,
      commitNativeAssemblyRange: incremental?.commit,
      sealIncrementalNativeAssembly: incremental?.seal,
      retireNativeAssembly: incremental?.retire ?? native?.retire,
      manifestFileResolver: (_) async => manifest,
      maxActiveConnections: connections,
      availableStorageBytes: availableStorage ?? (_) async => 512 * 1024 * 1024,
      recoveryDelay: recoveryDelay,
      diagnosticEvent: (event, _) => events.add(event),
      onAssemblyFailure: assemblyFailures.add,
      verifyPartSource: verifySource ?? verifiedSavedTestRange,
      promoteFile: publish ?? publishCompletedTestFile,
      startPart: (task, _, _) async {
        admissions.add(task);
        return true;
      },
      pausePart: (_) async {},
      cancelParts: (_) async {},
      livePartIds: owners ?? () async => <String>{},
      saveRecord: (record) async => _records[record.task.taskId] = record,
      recordForId: (taskId) async => _records[taskId],
      onPartProgress: (_, _, _) {},
      onUpdate: (update) {
        if (update is TaskStatusUpdate) statuses.add(update.status);
      },
    );
  }

  Future<void> dispose() async {
    await coordinator.dispose();
    await root.delete(recursive: true);
  }

  Future<void> reopen({bool reclaim = true}) async {
    await coordinator.dispose();
    admissions.clear();
    statuses.clear();
    _startCoordinator(reclaim);
  }

  Future<bool> start() => coordinator.start(parent, bytes.length);

  Future<void> waitFor(bool Function() check, String description) async {
    for (var i = 0; i < 500; i++) {
      if (check()) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('Timed out: $description; statuses: $statuses');
  }

  Future<DownloadTask> nextAdmission(Set<String> seen) async {
    await waitFor(
      () => admissions.any((task) => !seen.contains(task.taskId)),
      'next native range admission',
    );
    return admissions.firstWhere((task) => !seen.contains(task.taskId));
  }

  void markRunning(DownloadTask task) =>
      coordinator.handleUpdate(TaskStatusUpdate(task, TaskStatus.running));

  Future<List<DownloadTask>> runningChildren(int count) async {
    final seen = <String>{};
    final children = <DownloadTask>[];
    while (children.length < count) {
      final task = await nextAdmission(seen);
      seen.add(task.taskId);
      children.add(task);
      markRunning(task);
    }
    await coordinator.flushPendingUpdates();
    return children;
  }

  Future<void> finishAdmissions(int count, {String? excludedTaskId}) async {
    final seen = <String>{};
    for (var i = 0; i < count; i++) {
      final task = await nextAdmission(seen);
      expect(task.taskId, isNot(excludedTaskId));
      seen.add(task.taskId);
      markRunning(task);
      await settle(task);
    }
  }

  List<int> rangeBytes(DownloadTask task) =>
      Uint8List.sublistView(bytes, _from(task), _to(task) + 1);

  void deliverCompletion(DownloadTask task) => coordinator.handleUpdate(
    TaskStatusUpdate(task, TaskStatus.complete).copyWith(
      responseStatusCode: HttpStatus.partialContent,
      responseHeaders: {
        'content-range': 'bytes ${_from(task)}-${_to(task)}/${bytes.length}',
        'etag': '"stable-range-fixture"',
      },
    ),
  );

  Future<File> settle(DownloadTask task) async {
    final numbered = File(await task.filePath());
    await numbered.parent.create(recursive: true);
    await numbered.writeAsBytes(rangeBytes(task), flush: true);
    deliverCompletion(task);
    return numbered;
  }

  Future<Map<String, dynamic>> snapshot() async =>
      jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;

  Map<String, dynamic> savedPart(
    Map<String, dynamic> data,
    DownloadTask task,
  ) => (data['parts'] as List).cast<Map<String, dynamic>>().singleWhere(
    (part) => part['from'] == _from(task) && part['to'] == _to(task),
  );

  Future<File> waitForPacked(DownloadTask task) async {
    final numbered = File(await task.filePath());
    File? stage;
    await waitFor(() {
      if (!manifest.existsSync() || numbered.existsSync()) return false;
      final data =
          jsonDecode(manifest.readAsStringSync()) as Map<String, dynamic>;
      final id = data['settledStoreId'];
      final digest = savedPart(data, task)['settledDigest'];
      if (id is! String || digest is! String || digest.isEmpty) return false;
      stage = File('${target.path}.parts/.settled-$id.stage');
      return stage!.existsSync();
    }, 'durable checkpoint and reclamation for ${task.taskId}');
    return stage!;
  }

  Future<List<int>> readStageRange(File stage, DownloadTask task) async {
    final input = await stage.open();
    try {
      await input.setPosition(_from(task));
      return await input.read(_length(task));
    } finally {
      await input.close();
    }
  }

  Future<void> expectPublished() async {
    await waitFor(
      () => statuses.contains(TaskStatus.complete),
      'final publish',
    );
    await coordinator.flushPendingUpdates();
    expect(
      statuses.where((status) => status == TaskStatus.complete),
      hasLength(1),
    );
    expect(await target.readAsBytes(), bytes);
  }
}

// Only the coordinator's temporary manifest write is fault-injected. The
// packed bytes, the original part, and all other filesystem IO remain real.
final class _RejectDigestCheckpoint extends IOOverrides {
  _RejectDigestCheckpoint({this.phase, this.afterRename = false});
  final String? phase;
  final bool afterRename;
  String? tempPath;
  int rejected = 0;

  @override
  File createFile(String path) {
    final file = super.createFile(path);
    if (path != tempPath) return file;
    return _ManifestTemp(file, (contents) {
      if (phase != null && rejected != 0) return false;
      if (!contents.contains('"settledDigest":')) return false;
      if (phase != null &&
          contents.contains('"readyToPublish":') != (phase == 'ready')) {
        return false;
      }
      rejected++;
      return true;
    }, afterRename);
  }
}

final class _ManifestTemp implements File {
  _ManifestTemp(this._file, this._reject, this.afterRename);
  final File _file;
  final bool Function(String) _reject;
  final bool afterRename;
  bool rejectRename = false;

  @override
  String get path => _file.path;

  @override
  Directory get parent => _file.parent;

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) async {
    final reject = _reject(contents);
    rejectRename = reject && afterRename;
    if (reject && !afterRename) {
      throw FileSystemException(
        'Injected checkpoint write failure',
        _file.path,
        const OSError('EINTR', 4),
      );
    }
    return _file.writeAsString(
      contents,
      mode: mode,
      encoding: encoding,
      flush: flush,
    );
  }

  @override
  Future<File> rename(String newPath) async {
    final renamed = await _file.rename(newPath);
    if (rejectRename) {
      throw FileSystemException(
        'Lost checkpoint rename ACK',
        newPath,
        const OSError('EINTR', 4),
      );
    }
    return renamed;
  }

  @override
  Future<bool> exists() => _file.exists();

  @override
  bool existsSync() => _file.existsSync();

  @override
  Future<String> readAsString({Encoding encoding = utf8}) =>
      _file.readAsString(encoding: encoding);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
