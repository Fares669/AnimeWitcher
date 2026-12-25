import 'dart:io';

import 'package:animewitcher/core/services/download_parallel.dart';
import 'package:animewitcher/core/services/download_v2/download_persistent_storage_v2.dart';
import 'package:animewitcher/core/services/persistent_parallel_download.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/parallel_download_fixtures.dart'
    show publishCompletedTestFile;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'background silence does not auto-pause or cancel parts and Dart still assembles active downloads',
    () async {
      final dir = await Directory.systemTemp.createTemp('aw-dart-bg-assembly-');
      addTearDown(() => dir.delete(recursive: true));

      var backgrounded = false;
      final records = <String, TaskRecord>{};
      final updates = <TaskStatus>[];
      final live = <String>{};
      final started = <DownloadTask>[];
      final paused = <String>[];
      final canceled = <String>[];

      final manager = PersistentParallelDownload(
        freshRangeLayout: DownloadFreshRangeLayout.connectionWidth,
        nativeAssemblyBackgrounded: () => backgrounded,
        reclaimSettledRangeFiles: true,
        tailStallDelay: const Duration(milliseconds: 80),
        pendingStartLeaseDelay: const Duration(milliseconds: 50),
        startPart: (task, _, _) async {
          started.add(task);
          live.add(task.taskId);
          return true;
        },
        pausePart: (task) async {
          paused.add(task.taskId);
          live.remove(task.taskId);
        },
        cancelParts: (ids) async {
          canceled.addAll(ids);
          live.removeAll(ids);
        },
        livePartIds: () async => Set<String>.of(live),
        saveRecord: (record) async {
          records[record.taskId] = record;
        },
        recordForId: (id) async => records[id],
        promoteFile: publishCompletedTestFile,
        onUpdate: (update) {
          if (update is TaskStatusUpdate) updates.add(update.status);
        },
        onPartProgress: (_, _, _) {},
      );
      addTearDown(manager.dispose);

      final parent = ParallelDownloadTask(
        taskId: 'aw_v2_dart_bg',
        url: 'https://example.invalid/video.mp4',
        filename: 'video.mp4',
        directory: dir.path,
        baseDirectory: BaseDirectory.root,
        chunks: 2,
        allowPause: true,
      );
      expect(await manager.start(parent, 16), isTrue);
      expect(started, hasLength(1));

      // Leave the app past start-lease & tail-stall windows: must not auto-pause or cancel.
      backgrounded = true;
      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(paused, isEmpty);
      expect(canceled, isEmpty);
      expect(updates, isNot(contains(TaskStatus.paused)));
      expect(manager.isActive(parent.taskId), isTrue);

      // Complete both parts while Dart is active in the background: Dart assembles directly.
      final part0 = started.first;
      final file0 = File(await part0.filePath());
      await file0.parent.create(recursive: true);
      await file0.writeAsBytes(List<int>.generate(8, (i) => i), flush: true);
      live.remove(part0.taskId);
      manager.handleUpdate(
        TaskStatusUpdate(part0, TaskStatus.complete, null, null, {
          'content-range': 'bytes 0-7/16',
        }, 206),
      );
      for (var i = 0; i < 40 && started.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(started, hasLength(2));
      final part1 = started.last;
      final file1 = File(await part1.filePath());
      await file1.writeAsBytes(List<int>.generate(8, (i) => 8 + i), flush: true);
      live.remove(part1.taskId);
      manager.handleUpdate(
        TaskStatusUpdate(part1, TaskStatus.complete, null, null, {
          'content-range': 'bytes 8-15/16',
        }, 206),
      );

      final target = File(await parent.filePath());
      for (var i = 0; i < 100 && !await target.exists(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(await target.exists(), isTrue);
      expect(await target.readAsBytes(), List<int>.generate(16, (i) => i));
      expect(updates, contains(TaskStatus.complete));
      expect(updates, isNot(contains(TaskStatus.paused)));
    },
  );

  test(
    'pause with an unresolved sibling preserves nativePauseSource lineage on already-paused siblings',
    () async {
      final dir = await Directory.systemTemp.createTemp('aw-pause-lineage-');
      addTearDown(() => dir.delete(recursive: true));

      final records = <String, TaskRecord>{};
      final live = <String>{};
      final started = <DownloadTask>[];
      final predecessors = <String, NativePausedRangeSourceV2?>{};
      var failPauseOnPart1 = true;

      late final PersistentParallelDownload manager;
      manager = PersistentParallelDownload(
        freshRangeLayout: DownloadFreshRangeLayout.connectionWidth,
        startPart: (task, _, _) async {
          started.add(task);
          predecessors[task.taskId] = manager.nativePausePredecessorFor(task);
          live.add(task.taskId);
          return true;
        },
        pausePart: (task) async {
          if (failPauseOnPart1 && task.taskId.endsWith('.part.1')) {
            throw StateError('transient pause failure');
          }
          live.remove(task.taskId);
          manager.rememberNativePauseRequest(
            task,
            DownloadPersistentStorageV2.pauseRequestDigest(task),
          );
        },
        cancelParts: (ids) async => live.removeAll(ids),
        livePartIds: () async => Set<String>.of(live),
        saveRecord: (record) async {
          records[record.taskId] = record;
        },
        recordForId: (id) async => records[id],
        promoteFile: publishCompletedTestFile,
        onUpdate: (_) {},
        onPartProgress: (_, _, _) {},
      );
      addTearDown(manager.dispose);

      final parent = ParallelDownloadTask(
        taskId: 'aw_v2_lineage',
        url: 'https://example.invalid/video.mp4',
        filename: 'video.mp4',
        directory: dir.path,
        baseDirectory: BaseDirectory.root,
        chunks: 2,
        allowPause: true,
      );
      expect(await manager.start(parent, 16), isTrue);
      for (var i = 0; i < 40 && started.length < 2; i++) {
        manager.handleUpdate(
          TaskStatusUpdate(started.first, TaskStatus.running),
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(started, hasLength(2));
      final part0 = started.firstWhere((t) => t.taskId.endsWith('.part.0'));
      final expectedDigest =
          DownloadPersistentStorageV2.pauseRequestDigest(part0);

      // First pause stops part 0 (recording nativePauseSource) while part 1 fails to pause.
      expect(await manager.pause(parent), isFalse);
      // Second pause fails again on part 1: part 0 is already stopped (!launched)
      // and hits the unresolved branch — its nativePauseSource must stay intact.
      expect(await manager.pause(parent), isFalse);
      // Final successful pause stops part 1 as well.
      failPauseOnPart1 = false;
      expect(await manager.pause(parent), isTrue);

      // Resuming must hand part 0's original predecessor digest back so URLSession resumes in place.
      started.clear();
      predecessors.clear();
      expect(await manager.start(parent, 16), isTrue);
      for (var i = 0; i < 40 && !predecessors.containsKey(part0.taskId); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(
        predecessors[part0.taskId],
        isNotNull,
        reason: 'part 0 must keep its nativePauseSource across unresolved pauses',
      );
      expect(predecessors[part0.taskId]!.origin, 1);
      expect(predecessors[part0.taskId]!.digest, expectedDigest);
    },
  );
}
