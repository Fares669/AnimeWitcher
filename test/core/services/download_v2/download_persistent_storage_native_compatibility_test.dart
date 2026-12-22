import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_persistent_storage_v2.dart';
import 'package:animewitcher/core/storage/download_persistence_worker.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.bbflight.background_downloader');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late DownloadPersistenceWorker worker;
  late DownloadPersistentStorageV2 legacy;
  late DownloadPersistentStorageV2 mobile;
  late Map<String, ResumeData> resumeRows;
  late List<Task> pausedRows;
  late List<MethodCall> calls;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('bd981-checkpoint-');
    worker = DownloadPersistenceWorker.forDirectory(root.path);
    legacy = DownloadPersistentStorageV2(worker: worker);
    mobile = DownloadPersistentStorageV2(
      worker: worker,
      nativeCheckpoints: NativePersistentStorage(),
    );
    resumeRows = {};
    pausedRows = [];
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'getResumeData':
          final resume = resumeRows[call.arguments];
          return resume == null ? null : jsonEncode(resume.toJson());
        case 'pausedTasks':
          return [for (final task in pausedRows) jsonEncode(task.toJson())];
        case 'removeResumeData':
          resumeRows.remove(call.arguments);
          return null;
        default:
          throw StateError('Unexpected plugin operation: ${call.method}');
      }
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    await worker.close();
    await root.delete(recursive: true);
  });

  DownloadTask task(String id, {String attempt = 'g1', String suffix = ''}) =>
      DownloadTask(
        taskId: id,
        url: 'https://example.invalid/video.mp4$suffix',
        filename: 'video.mp4',
        headers: const {'Accept': 'video/mp4'},
        metaData: attempt,
        allowPause: true,
      );

  test(
    'mobile ignores archived opaque data but keeps the paused task record',
    () async {
      final old = task('old-paused');
      await legacy.storeTaskRecord(
        TaskRecord(old, TaskStatus.paused, 0.4, 100),
      );
      await legacy.storePausedTask(old);
      await legacy.storeResumeData(ResumeData(old, 'archived-opaque'));

      expect(await mobile.retrieveTaskRecord(old.taskId), isNotNull);
      expect(await mobile.hasQuarantinedPauseCheckpoint(old), isTrue);
      expect(await mobile.retrievePausedTask(old.taskId), isNull);
      expect(await mobile.retrieveResumeData(old.taskId), isNull);
      expect(await mobile.matchesNativeResumeCheckpoint(old), isFalse);
      expect(
        await mobile.matchesNativePauseCheckpoint(old.taskId, old.metaData),
        isFalse,
      );
      expect(
        (await legacy.retrieveResumeData(old.taskId))?.data,
        'archived-opaque',
      );
      expect(
        calls.map((call) => call.method),
        everyElement(isIn(['getResumeData', 'pausedTasks'])),
      );
    },
  );

  test(
    'native paired pause is exact; an empty queued marker cannot resume bytes',
    () async {
      final current = task('current');
      final stale = task(current.taskId, attempt: 'old-attempt');
      pausedRows.add(current);
      resumeRows[current.taskId] = ResumeData(stale, 'stale');
      expect(
        await mobile.matchesNativePauseCheckpoint(
          current.taskId,
          current.metaData,
        ),
        isFalse,
      );
      expect(await mobile.matchesNativeResumeCheckpoint(current), isFalse);

      final changedUrl = task(current.taskId, suffix: '?revision=other');
      resumeRows[current.taskId] = ResumeData(changedUrl, 'wrong-source');
      expect(
        await mobile.matchesNativePauseCheckpoint(
          current.taskId,
          current.metaData,
        ),
        isFalse,
      );
      expect(await mobile.matchesNativeResumeCheckpoint(current), isFalse);

      resumeRows[current.taskId] = ResumeData(current, '');
      expect(
        await mobile.matchesNativePauseCheckpoint(
          current.taskId,
          current.metaData,
        ),
        isTrue,
      );
      expect(await mobile.matchesNativeResumeCheckpoint(current), isFalse);
      expect(await mobile.hasResumeData(current.taskId), isFalse);

      resumeRows[current.taskId] = ResumeData(current, 'present');
      expect(await mobile.matchesNativeResumeCheckpoint(current), isTrue);
      expect(await mobile.hasResumeData(current.taskId), isTrue);
      pausedRows.clear();
      // A native failed-but-resumable task can have a valid checkpoint without
      // being in the paused inventory; that is not a Pause acknowledgment.
      expect(await mobile.matchesNativeResumeCheckpoint(current), isTrue);
      expect(
        await mobile.matchesNativePauseCheckpoint(
          current.taskId,
          current.metaData,
        ),
        isFalse,
      );
    },
  );

  test(
    'only the exact upgrade notification leaves an archived pause intact',
    () async {
      final old = task('paused-before-upgrade');
      await legacy.storeTaskRecord(
        TaskRecord(old, TaskStatus.paused, 0.4, 100),
      );
      await legacy.storePausedTask(old);
      await legacy.storeResumeData(ResumeData(old, 'archived-opaque'));

      await mobile.storeTaskRecord(
        TaskRecord(
          old,
          TaskStatus.failed,
          -1,
          100,
          TaskException('Task failed due to storage upgrade'),
        ),
      );
      final retained = await mobile.retrieveTaskRecord(old.taskId);
      expect(retained?.status, TaskStatus.paused);
      expect(retained?.progress, 0.4);
      expect(await mobile.isQuarantinedPausedRecord(retained!, old), isTrue);
      expect(
        (await legacy.retrieveResumeData(old.taskId))?.data,
        'archived-opaque',
      );

      await mobile.storeTaskRecord(
        TaskRecord(
          old,
          TaskStatus.failed,
          -1,
          100,
          TaskConnectionException('Task failed due to storage upgrade'),
        ),
      );
      expect(
        (await mobile.retrieveTaskRecord(old.taskId))?.status,
        TaskStatus.failed,
      );

      await legacy.storeTaskRecord(
        TaskRecord(old, TaskStatus.paused, 0.4, 100),
      );
      final changed = task(old.taskId, attempt: 'new-attempt');
      await mobile.storeTaskRecord(
        TaskRecord(
          changed,
          TaskStatus.failed,
          -1,
          100,
          TaskException('Task failed due to storage upgrade'),
        ),
      );
      expect(
        (await mobile.retrieveTaskRecord(old.taskId))?.task.metaData,
        'new-attempt',
      );
    },
  );

  test('settled cleanup removes only explicitly named native tokens', () async {
    final selected = task('settled');
    final other = task('unrelated');
    for (final item in [selected, other]) {
      final resume = ResumeData(item, 'present');
      resumeRows[item.taskId] = resume;
      await legacy.storeResumeData(resume);
      await legacy.storePausedTask(item);
    }
    await mobile.removeSettledChildCheckpoints([
      selected.taskId,
      selected.taskId,
    ]);
    expect(resumeRows.keys, [other.taskId]);
    expect(await legacy.retrieveResumeData(selected.taskId), isNull);
    expect(await legacy.retrieveResumeData(other.taskId), isNotNull);
    expect(
      calls
          .where((call) => call.method == 'removeResumeData')
          .map((call) => call.arguments),
      [selected.taskId],
    );
  });

  test(
    'native parallel Resume skips finished chunks but rejects empty tokens',
    () async {
      final parent = ParallelDownloadTask(
        taskId: 'native-parent',
        url: 'https://example.invalid/video.mp4',
        filename: 'video.mp4',
        chunks: 2,
        allowPause: true,
      );
      final finished = task('finished');
      final unfinished = task('unfinished');
      final parentData = ResumeData(
        parent,
        jsonEncode([
          {'task': finished.toJson(), 'status': TaskStatus.complete.index},
          {'task': unfinished.toJson(), 'status': TaskStatus.paused.index},
        ]),
      );
      var checkFinished = 0;
      Future<bool> probe(String token) => waitForPackageParallelResumeDataV2(
        task: parent,
        nativeCheckpoints: true,
        maxAttempts: 1,
        retrieveResumeData: (taskId) async {
          if (taskId == parent.taskId) return parentData;
          if (taskId == unfinished.taskId) return ResumeData(unfinished, token);
          if (taskId == finished.taskId) checkFinished++;
          return null;
        },
      );
      expect(await probe(''), isFalse);
      expect(await probe('present'), isTrue);
      expect(checkFinished, 0);
    },
  );
}
