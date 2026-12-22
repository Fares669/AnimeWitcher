import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/services/persistent_parallel_download.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:flutter_test/flutter_test.dart';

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
  }) async {
    f = await _Fixture.open(
      connections: connections,
      reclaim: reclaim,
      availableStorage: availableStorage,
      verifySource: verifySource,
      publish: publish,
      owners: owners,
    );
    addTearDown(f.dispose);
    expect(await f.start(), isTrue);
    return f;
  }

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

final class _Fixture {
  _Fixture(
    this.root,
    this.connections,
    this.availableStorage,
    this.verifySource,
    this.publish,
    this.owners,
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
  }) async {
    final root = await Directory.systemTemp.createTemp('durable-ranges-');
    final result = _Fixture(
      root,
      connections,
      availableStorage,
      verifySource,
      publish,
      owners,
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
      manifestFileResolver: (_) async => manifest,
      maxActiveConnections: connections,
      availableStorageBytes: availableStorage ?? (_) async => 512 * 1024 * 1024,
      recoveryDelay: const Duration(milliseconds: 10),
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
  String? tempPath;
  int rejected = 0;

  @override
  File createFile(String path) {
    final file = super.createFile(path);
    if (path != tempPath) return file;
    return _ManifestTemp(file, () => rejected++);
  }
}

final class _ManifestTemp implements File {
  _ManifestTemp(this._file, this._reject);
  final File _file;
  final void Function() _reject;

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
    if (contents.contains('"settledDigest":')) {
      _reject();
      throw FileSystemException(
        'Injected checkpoint write failure',
        _file.path,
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
  Future<File> rename(String newPath) => _file.rename(newPath);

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
