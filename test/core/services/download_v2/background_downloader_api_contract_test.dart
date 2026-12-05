import 'dart:convert';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('background_downloader transfer API contract compiles', () {
    expect(_transferApiContract, isA<Function>());
  });

  test('keeps serialized 9.6.6 paused and retry checkpoints readable', () {
    // Produced by the pinned 9.6.6 package's public serializers, not a
    // newly formatted task. The package can also persist these wire values.
    final legacy = jsonDecode(
      File(
        'test/core/services/download_v2/fixtures/'
        'background_downloader_9_6_6_checkpoint.json',
      ).readAsStringSync(),
    ) as Map<String, dynamic>;

    final record = TaskRecord.fromJson(
      legacy['record'] as Map<String, dynamic>,
    );
    final parallel = Task.createFromJson(
      legacy['parallel'] as Map<String, dynamic>,
    ) as ParallelDownloadTask;
    final resume = ResumeData.fromJson(
      legacy['resume'] as Map<String, dynamic>,
    );
    final retry = TaskStatusUpdate.fromJson(
      legacy['retryStatus'] as Map<String, dynamic>,
    );

    expect(record.status, TaskStatus.paused);
    expect(record.progress, .4);
    expect(record.expectedFileSize, 1000);
    expect(record.task.taskId, 'legacy-paused');
    expect(record.task.retriesRemaining, 2);
    expect(record.task.headers, {
      'Range': 'bytes=100-199',
      'If-Range': '"legacy-e1"',
    });
    expect(parallel.chunks, 4);
    expect(parallel.allowPause, isTrue);
    expect(resume.task.taskId, record.task.taskId);
    expect(resume.requiredStartByte, 140);
    expect(resume.eTag, '"legacy-e1"');
    expect(resume.data, 'legacy-synthetic-checkpoint');
    expect(retry.status, TaskStatus.waitingToRetry);
    expect(retry.task.retriesRemaining, 2);
  });
}

void _transferApiContract(Transfers transfers, Task task, Transfer transfer) {
  final Future<Transfer> start = transfers.start(task);
  final Future<Transfer> getOrStart = transfers.getOrStart(
    task,
    matchBy: (existingTask) => existingTask.taskId == task.taskId,
    reEnqueueIfFailed: false,
  );
  final Future<List<Transfer>> rehydrate = transfers.rehydrateFromDatabase();
  final Future<bool> pause = transfer.pause();
  final Future<bool> resume = transfer.resume();
  final Future<bool> cancel = transfer.cancel();
  final Future<TaskStatusUpdate> result = transfer.result;

  // Keep the typed references live so the compiler verifies every API surface.
  Object.hash(start, getOrStart, rehydrate, pause, resume, cancel, result);
}
