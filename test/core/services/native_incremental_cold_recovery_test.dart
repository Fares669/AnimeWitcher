import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/services/persistent_parallel_download.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/parallel_download_fixtures.dart';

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
  int boundSeals = 0, deadlines = 0;
  bool backgrounded = false;
  bool strictStarted = false;
  String? historicalDigest;
  String? driftTask, driftMode;
  Completer<void>? strictBarrier;
  Future<void> Function()? afterAccepted;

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
      diagnosticEvent: (event, _) {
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
              if (id == driftTask) {
                // The Swift boundary is simulated; source, eligible attempt,
                // duplicate verification and durable state above it are real.
                if (slot['requireCommittedReceipt'] != true) {
                  throw StateError('Dart attempted an ordinary, mutating commit');
                }
                strictStarted = true;
                await strictBarrier?.future;
                if (driftMode == 'timeout') throw TimeoutException('native verification expired');
                if (known == null) return null;
                final staged = await sha256.bind(stage.openRead(range.$1, range.$2 + 1)).single;
                if (known != proof || known != staged.toString()) {
                  throw const NativeAssemblyRangeConflict();
                }
                return known;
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

  Future<void> waitFor(bool Function() check, String description) async {
    for (var i = 0; i < 350; i++) {
      if (check()) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('Timed out waiting for $description. Events: $statuses');
  }

  Future<List<DownloadTask>> startAndRun({bool noV2 = false}) async {
    bind(noV2: noV2);
    expect(await coordinator.start(parent, total), isTrue);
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

  void complete(DownloadTask t) {
    final range = _bounds(t);
    coordinator.handleUpdate(
      TaskStatusUpdate(t, TaskStatus.complete).copyWith(
        responseStatusCode: 206,
        responseHeaders: {
          'content-range':
              'bytes ' +
              range.first.toString() +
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
