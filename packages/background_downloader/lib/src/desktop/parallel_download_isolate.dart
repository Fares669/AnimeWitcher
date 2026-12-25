import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../chunk.dart';
import '../exceptions.dart';
import '../models.dart';
import '../task.dart';
import '../utils.dart';
import 'desktop_downloader.dart';
import 'download_isolate.dart';
import 'isolate.dart';
import 'settled_range_staging.dart';

/// A [ParallelDownloadTask] pings the server to get the content-length of the
/// download, then creates a list of [Chunk]s, each representing a portion
/// of the download.  Each chunk-task has its group set to 'chunk' and
/// has the taskId of the parent [ParallelDownloadTask] in its
/// [Task.metaData] field.
/// The isolate sends 'enqueue' messages back to the [DesktopDownloader] to
/// start each chunk-task, just like any other download task.
/// Messages with group 'chunk' are intercepted in the [DesktopDownloader],
/// where the sendPort for the isolate running the parent task is
/// looked up, and the update is sent to the isolate via that sendPort.
/// In the isolate, the update is processed and the new status/progress
/// of the [ParallelDownloadTask] is determined. If the status/progress has
/// changed, an update is sent and the status is processed (e.g., a complete
/// status triggers the piecing together of the downloaded file from
/// its chunk pieces).
///
/// Similarly, pause and cancel commands are sent to all chunk tasks before
/// updating the status of the parent [ParallelDownloadTask]

late ParallelDownloadTask parentTask;
var chunks = <Chunk>[]; // chunks associated with this download
var lastTaskStatus = TaskStatus.running;
Completer<TaskStatusUpdate> parallelTaskStatusUpdateCompleter = Completer();
var parallelDownloadContentLength = -1;
SettledRangeStaging? _settledStage;
bool _parallelPausePending = false;
TaskResumeException? _retainedFailure;
final _childRetryTimers = <String, Timer>{};

/// Execute the parallel download task
///
/// Sends updates via the [sendPort] and can be commanded to cancel/pause via
/// the [messagesToIsolate] queue.
///
/// If [isResume] is false, we create [Chunk]s and enqueue each of its tasks
/// by sending a message to the [DesktopDownloader], then wait for the
/// completion of [parallelTaskStatusUpdateCompleter]
///
/// If [isResume] is true, [resumeData] contains the json encoded [chunks] list,
/// and the associated chunk [DownloadTask] tasks will be started by the
/// [DesktopDownloader], so we just wait for completion of
/// [parallelTaskStatusUpdateCompleter]
///
/// Incoming messages from the [DesktopDownloader] are received in the
/// [listenToIncomingMessages] function
Future<void> doParallelDownloadTask(
  ParallelDownloadTask task,
  ResumeData? resumeData,
  bool isResume,
  Duration requestTimeout,
  SendPort sendPort,
) async {
  parentTask = task;
  _settledStage = null;
  _parallelPausePending = false;
  _retainedFailure = null;
  if (isCanceled) {
    await processStatusUpdateInIsolate(task, TaskStatus.canceled, sendPort);
    return;
  }
  if (isPaused) {
    await _pauseUnstartedParent(task, resumeData, sendPort);
    return;
  }
  if (!isResume) {
    try {
      // start the download by creating [Chunk]s and enqueuing chunk tasks
      final request = http.AbortableRequest(
        'HEAD', Uri.parse(task.url), abortTrigger: stopDownloadRequest(),
      )..headers.addAll(task.headers);
      final response = await http.Response.fromStream(await DesktopDownloader
          .httpClientForUrl(task.url).send(request).timeout(requestTimeout));
      if (isCanceled) {
        await processStatusUpdateInIsolate(task, TaskStatus.canceled, sendPort);
        return;
      }
      if (isPaused) {
        await _pauseUnstartedParent(task, null, sendPort);
        return;
      }
      responseHeaders = response.headers;
      responseStatusCode = response.statusCode;
      if ([200, 201, 202, 203, 204, 205, 206].contains(response.statusCode)) {
        // get suggested filename if needed, and change task and parentTask
        if (!task.hasFilename) {
          task = (await taskWithSuggestedFilename(
            task,
            response.headers,
            true,
          )) as ParallelDownloadTask;
          parentTask = task;
          log.finest(
            'Suggested filename for taskId ${task.taskId}: ${task.filename}',
          );
        }
        if (isPaused) {
          await _pauseUnstartedParent(task, null, sendPort);
          return;
        }
        extractContentType(response.headers);
        final validator = desktopResumeValidator(response.headers);
        final headers = {...task.headers};
        final parentPin = _parallelParentStrongETag(task);
        if (parentPin != null && validator != parentPin) {
          throw TaskResumeException('Source changed after the exact Range probe');
        }
        if (validator != null) {
          headers.removeWhere((key, _) => key.toLowerCase() == 'if-range');
          headers['If-Range'] = validator;
        }
        chunks = createChunks(task.copyWith(headers: headers), response.headers);
        for (final chunk in chunks) {
          // Ask main isolate to enqueue the child task. Updates related to the child
          // will be sent to this isolate (the child's metaData contains the parent taskId).
          sendPort.send(('enqueueChild', chunk.task));
        }
        // wait for all chunk tasks to complete
        final statusUpdate = await parallelTaskStatusUpdateCompleter.future;
        await processStatusUpdateInIsolate(task, statusUpdate.status, sendPort);
      } else {
        log.fine(
          'TaskId ${task.taskId}: Invalid server response code ${response.statusCode}',
        );
        // not an OK response
        responseBody = response.body;
        if (response.statusCode == 404) {
          await processStatusUpdateInIsolate(
            task,
            TaskStatus.notFound,
            sendPort,
          );
        } else {
          taskException = TaskHttpException(
            responseBody?.isNotEmpty == true
                ? responseBody!
                : response.reasonPhrase ?? 'Invalid HTTP Request',
            response.statusCode,
          );
          await processStatusUpdateInIsolate(task, TaskStatus.failed, sendPort);
        }
      }
    } on http.RequestAbortedException catch (e) {
      if (isPaused && !isCanceled) {
        await _pauseUnstartedParent(task, null, sendPort);
      } else if (isCanceled) {
        await processStatusUpdateInIsolate(task, TaskStatus.canceled, sendPort);
      } else {
        setTaskError(e);
        await processStatusUpdateInIsolate(task, TaskStatus.failed, sendPort);
      }
    } catch (e) {
      logError(task, e.toString());
      setTaskError(e);
      await processStatusUpdateInIsolate(task, TaskStatus.failed, sendPort);
    }
  } else {
    // resume: reconstruct [chunks], resume unfinished chunks, and wait for completion
    chunks = List.from(
      jsonDecode(resumeData!.data, reviver: Chunk.listReviver),
    );
    parallelDownloadContentLength = chunks.fold(
      0,
      (previousValue, chunk) =>
          previousValue + chunk.toByte - chunk.fromByte + 1,
    );
    if (chunks.every((chunk) => chunk.status == TaskStatus.complete)) {
      final result = await stitchChunks();
      _completeParallelTask(
        TaskStatusUpdate(
          task,
          result,
          null,
          responseBody,
          responseHeaders,
          responseStatusCode,
        ),
      );
    } else {
      for (final chunk in chunks) {
        if (chunk.status != TaskStatus.complete) {
          sendPort.send(('resumeChild', chunk));
        }
      }
    }
    final statusUpdate = await parallelTaskStatusUpdateCompleter.future;
    await processStatusUpdateInIsolate(task, statusUpdate.status, sendPort);
  }
}

/// Process incoming [update] for a chunk, within the [ParallelDownloadTask]
/// represented by [task]
Future<void> chunkStatusUpdate(
  Task task,
  TaskStatusUpdate update,
  SendPort sendPort,
) async {
  final chunkTask = update.task;
  if (isCanceled || parallelTaskStatusUpdateCompleter.isCompleted) return;
  if (_parallelPausePending) return; // the owner barrier supplies final state
  final current = chunks.firstWhereOrNull((chunk) => chunk.task == chunkTask);
  if (update.status == TaskStatus.complete && current != null &&
      !_matchesRangeResponse(current, update)) {
    taskException = TaskResumeException('Completed range does not match its immutable slot');
    await _settledStage?.stop();
    cancelAllChunkTasks(sendPort);
    _completeParallelTask(TaskStatusUpdate(task, TaskStatus.failed, taskException));
    return;
  }
  // first check for fail -> retry
  if (update.status == TaskStatus.failed && chunkTask.retriesRemaining > 0 &&
      update.exception is! TaskResumeException) {
    chunkTask.decreaseRetriesRemaining();
    final waitTime = Duration(
      seconds: 2 << min(chunkTask.retries - chunkTask.retriesRemaining - 1, 8),
    );
    log.finer(
      'Chunk task with taskId ${chunkTask.taskId} failed, waiting ${waitTime.inSeconds}'
      ' seconds before retrying. ${chunkTask.retriesRemaining}'
      ' retries remaining',
    );
    _childRetryTimers.remove(chunkTask.taskId)?.cancel();
    _childRetryTimers[chunkTask.taskId] = Timer(waitTime, () {
      _childRetryTimers.remove(chunkTask.taskId);
      if (!isPaused && !isCanceled && !parallelTaskStatusUpdateCompleter.isCompleted) {
        sendPort.send(('retryChild', chunkTask));
      }
    });
  } else {
    // no retry
    final newStatusUpdate = updateChunkStatus(update);
    if (update.status == TaskStatus.complete && chunks.length > 1 &&
        !isCanceled && !isPaused &&
        chunks.any((chunk) => chunk.status != TaskStatus.complete)) {
      final settled = chunks.firstWhereOrNull((chunk) => chunk.task == update.task);
      if (settled != null && _matchesRangeResponse(settled, update)) {
        final staging = _settledStage ??= SettledRangeStaging(
          totalBytes: parallelDownloadContentLength,
          owner: parentTask.taskId,
          target: () async {
            final path = await parentTask.filePath();
            await verifyTaskDestinationPath(parentTask, path);
            return path;
          },
        );
        try {
          final range = await _range(settled);
          final outstanding = chunks.fold<int>(0, (total, chunk) =>
              total + (chunk.status == TaskStatus.complete
                  ? 0
                  : chunk.toByte - chunk.fromByte + 1));
          staging.offer(range, outstandingBytes: outstanding);
        } on FileSystemException {
          // Original package files remain the fallback.
        }
      }
    }
    switch (newStatusUpdate) {
      case TaskStatus.complete:
        final result = await stitchChunks();
        _completeParallelTask(
          TaskStatusUpdate(
            task,
            result,
            null,
            responseBody,
            responseHeaders,
            responseStatusCode,
          ),
        );

      case TaskStatus.failed:
        taskException = update.exception;
        responseBody = update.responseBody;
        final failure = update.exception;
        if (failure is TaskResumeException &&
            failure.description.startsWith('Desktop range checkpoint: ')) {
          // A rejected suffix is not a deletion request. Quiesce and persist
          // the current manifest using the same real child ownership barrier
          // as explicit Pause. A sibling may have advanced since the previous
          // checkpoint, or even completed; never cancel its valid bytes.
          _retainedFailure = failure;
          await pauseParallelDownloadTask(parentTask, sendPort);
          break;
        }
        await _settledStage?.stop();
        cancelAllChunkTasks(sendPort);
        _completeParallelTask(
          TaskStatusUpdate(
            task,
            TaskStatus.failed,
            taskException,
            responseBody,
            responseHeaders,
            responseStatusCode,
          ),
        );

      case TaskStatus.notFound:
        await _settledStage?.stop();
        responseBody = update.responseBody;
        cancelAllChunkTasks(sendPort);
        _completeParallelTask(
          TaskStatusUpdate(
            task,
            TaskStatus.notFound,
            null,
            responseBody,
            responseHeaders,
            responseStatusCode,
          ),
        );

      default:
        // ignore all other status updates, including null
        break;
    }
  }
}

Future<SettledRange> _range(Chunk chunk) async => (
  path: await chunk.task.filePath(),
  offset: chunk.fromByte,
  length: chunk.toByte - chunk.fromByte + 1,
);

bool _matchesRangeResponse(Chunk chunk, TaskStatusUpdate update) {
  if (update.responseStatusCode != 206) return false;
  final header = update.responseHeaders?.entries.firstWhereOrNull(
    (entry) => entry.key.toLowerCase() == 'content-range',
  )?.value;
  return header?.trim().toLowerCase() ==
      'bytes ${chunk.fromByte}-${chunk.toByte}/$parallelDownloadContentLength';
}

/// Update the status for this chunk, and return the status for the parent task
/// as derived from the sum of the child tasks, or null if undefined
///
/// The updates are received from the [DeskTopDownloader], which intercepts
/// status updates for the [chunkGroup]. Not all regular statuses are passed on
TaskStatus? updateChunkStatus(TaskStatusUpdate update) {
  final chunk = chunks.firstWhereOrNull((chunk) => chunk.task == update.task);
  if (chunk == null) {
    return null; // chunk is not part of this parent task
  }
  chunk.status = update.status;
  final newStatusUpdate = parentTaskStatus();
  if ((newStatusUpdate != null && newStatusUpdate != lastTaskStatus)) {
    lastTaskStatus = newStatusUpdate;
    return newStatusUpdate;
  }
  return null;
}

/// Returns the [TaskStatus] for the parent of this chunk, as derived from
/// the 'sum' of the child tasks, or null if undetermined
///
/// The updates are received from the [DeskTopDownloader], which intercepts
/// status updates for the [chunkGroup]
TaskStatus? parentTaskStatus() {
  final failed = chunks.firstWhereOrNull(
    (chunk) => chunk.status == TaskStatus.failed,
  );
  if (failed != null) {
    return TaskStatus.failed;
  }
  final notFound = chunks.firstWhereOrNull(
    (chunk) => chunk.status == TaskStatus.notFound,
  );
  if (notFound != null) {
    return TaskStatus.notFound;
  }
  final allComplete = chunks.every(
    (chunk) => chunk.status == TaskStatus.complete,
  );
  if (allComplete) {
    return TaskStatus.complete;
  }
  return null;
}

/// Process incoming [update] for a chunk, within the [ParallelDownloadTask]
/// represented by [task]
void chunkProgressUpdate(
  Task task,
  TaskProgressUpdate update,
  SendPort sendPort,
) {
  // update of child task of a [ParallelDownloadTask], only for regular
  // progress updates
  final now = DateTime.now();
  if (update.progress > 0 && update.progress < 1) {
    final parentProgressUpdate = updateChunkProgress(update);
    if (parentProgressUpdate != null &&
        shouldSendProgressUpdate(parentProgressUpdate, now)) {
      processProgressUpdateInIsolate(
        task,
        parentProgressUpdate,
        sendPort,
        parallelDownloadContentLength,
      );
      lastProgressUpdate = parentProgressUpdate;
      nextProgressUpdateTime = now.add(const Duration(milliseconds: 500));
    }
  }
}

/// Update the progress for this chunk, and return the progress for the parent
/// task as derived from the sum of the child tasks, or null if undefined
///
/// The updates are received from the [DeskTopDownloader], which intercepts
/// progress updates for the [chunkGroup].
/// Only true progress updates (in range 0-1) are passed on to this method
double? updateChunkProgress(TaskProgressUpdate update) {
  final chunk = chunks.firstWhereOrNull((chunk) => chunk.task == update.task);
  if (chunk == null) {
    return null; // chunk is not part of this parent task
  }
  chunk.progress = update.progress;
  return parentTaskProgress();
}

/// Returns the progress for the parent of this chunk, as derived
/// from the 'sum' of the child tasks
///
/// The updates are received from the [DeskTopDownloader], which intercepts
/// progress updates for the [chunkGroup].
/// Only true progress updates (in range 0-1) are passed on to this method,
/// so we just calculate the average progress
double parentTaskProgress() {
  if (parallelDownloadContentLength <= 0) return 0;
  return chunks.fold<double>(0, (bytes, chunk) =>
      bytes + chunk.progress * (chunk.toByte - chunk.fromByte + 1)) /
      parallelDownloadContentLength;
}

void _completeParallelTask(TaskStatusUpdate update) {
  if (!parallelTaskStatusUpdateCompleter.isCompleted) {
    lastTaskStatus = update.status;
    parallelTaskStatusUpdateCompleter.complete(update);
  }
}

/// Cancel this [ParallelDownloadTask]
Future<void> cancelParallelDownloadTask(ParallelDownloadTask task, SendPort sendPort) async {
  _cancelChildRetries();
  cancelAllChunkTasks(sendPort);
  await _settledStage?.stop();
  _completeParallelTask(TaskStatusUpdate(task, TaskStatus.canceled));
}

/// Cancel the tasks associated with each chunk
///
/// Accomplished by sending list of taskIds to cancel to the
/// [DesktopDownloader]
void cancelAllChunkTasks(SendPort sendPort) {
  sendPort.send((
    'cancelTasksWithId',
    chunks.map((e) => e.task.taskId).toList(),
  ));
}

/// Pause this [ParallelDownloadTask]
///
/// Because each [Chunk] is a [DownloadTask], each is paused
/// and generates its own [ResumeData].
/// [ResumeData] for a [ParallelDownloadTask] is the list of [Chunk]s,
/// including their status and progress, json encoded.
/// To resume, we need to recreate the list of [Chunk]s and pass this with
/// the resumed [ParallelDownloadTask], then resume each of the
/// [DownloadTask]s. This is done in [DesktopDownloader.resume]
Future<void> pauseParallelDownloadTask(ParallelDownloadTask task, SendPort sendPort) async {
  // HEAD (or an isolate starting up) has not created the plan yet. That
  // path will acknowledge using its untouched checkpoint or zero-byte marker.
  if (_parallelPausePending || chunks.isEmpty ||
      parallelTaskStatusUpdateCompleter.isCompleted) return;
  _parallelPausePending = true;
  _cancelChildRetries();
  sendPort.send(('pauseTasks', [for (final chunk in chunks)
    if (chunk.status != TaskStatus.complete) chunk.task,
  ]));
}

void _cancelChildRetries() {
  for (final timer in _childRetryTimers.values) {
    timer.cancel();
  }
  _childRetryTimers.clear();
}

Future<void> _pauseUnstartedParent(
  ParallelDownloadTask task, ResumeData? checkpoint, SendPort sendPort,
) async {
  sendPort.send(('resumeData', checkpoint?.data ?? '', -1, null));
  await processStatusUpdateInIsolate(task, TaskStatus.paused, sendPort);
}

Future<void> finishParallelPause(
  ParallelDownloadTask task,
  List<(String, TaskStatus, int, TaskStatusUpdate?)> results,
  SendPort sendPort,
) async {
  if (isCanceled ||
      !_parallelPausePending ||
      parallelTaskStatusUpdateCompleter.isCompleted)
    return;
  final byId = {for (final result in results) result.$1: result};
  for (final chunk in chunks) {
    if (chunk.status == TaskStatus.complete) continue;
    final result = byId[chunk.task.taskId];
    final size = chunk.toByte - chunk.fromByte + 1;
    if (result == null ||
        result.$3 < 0 ||
        result.$3 > size ||
        (result.$2 != TaskStatus.complete && result.$2 != TaskStatus.paused) ||
        (result.$2 == TaskStatus.complete &&
            (result.$4 == null || !_matchesRangeResponse(chunk, result.$4!)))) {
      await _settledStage?.stop();
      taskException =
          _retainedFailure ??
          TaskResumeException('Could not settle the exact range checkpoint');
      _completeParallelTask(
        TaskStatusUpdate(task, TaskStatus.failed, taskException),
      );
      return;
    }
    chunk.status = result.$2;
    chunk.progress = result.$2 == TaskStatus.complete ? 1 : result.$3 / size;
  }
  if (_retainedFailure == null &&
      chunks.every((chunk) => chunk.status == TaskStatus.complete)) {
    _completeParallelTask(TaskStatusUpdate(task, await stitchChunks()));
    return;
  }
  await _settledStage?.stop();
  if (isCanceled) return;
  final progress = parentTaskProgress();
  if (progress > 0) {
    processProgressUpdateInIsolate(
      task,
      progress,
      sendPort,
      parallelDownloadContentLength,
    );
  }
  sendPort.send(('resumeData', jsonEncode(chunks), -1, null));
  final failure = _retainedFailure;
  if (failure != null) {
    taskException = failure;
    _completeParallelTask(TaskStatusUpdate(task, TaskStatus.failed, failure));
  } else {
    _completeParallelTask(TaskStatusUpdate(task, TaskStatus.paused));
  }
}

/// Stitch all chunks together into one file, per the [parentTask]
Future<TaskStatus> stitchChunks() async {
  IOSink? outStream;
  File? ownedOutput;
  var completed = false;
  try {
    final ordered = chunks.sorted((a, b) => a.fromByte - b.fromByte);
    final stage = _settledStage;
    if (stage != null) {
      final result = await stage.finish([for (final chunk in ordered) await _range(chunk)]);
      switch (result) {
        case StagingResult.published:
          completed = true;
          return TaskStatus.complete;
        case StagingResult.targetExists:
          throw const FileSystemException('Download destination is occupied');
        case StagingResult.stopped:
          return isCanceled ? TaskStatus.canceled : TaskStatus.paused;
        case StagingResult.useOriginals:
          break; // No early bytes are authoritative.
      }
    }
    final destPath = await parentTask.filePath();
    await verifyTaskDestinationPath(parentTask, destPath);
    await Directory(p.dirname(destPath)).create(recursive: true);
    final outFile = File(destPath);
    await outFile.create(exclusive: true);
    ownedOutput = outFile;
    outStream = outFile.openWrite();
    for (final chunk in ordered) {
      final inFile = File(await chunk.task.filePath());
      if (await FileSystemEntity.type(inFile.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await inFile.length() != chunk.toByte - chunk.fromByte + 1) {
        throw const FileSystemException('Chunk length does not match the requested range');
      }
      await outStream.addStream(inFile.openRead());
    }
    await outStream.flush();
    await outStream.close();
    outStream = null;
    completed = true;
    return TaskStatus.complete;
  } catch (e) {
    logError(parentTask, e.toString());
    setTaskError(e);
    return TaskStatus.failed;
  } finally {
    try { await outStream?.close(); } on FileSystemException { /* keep primary failure */ }
    if (!completed) {
      try { await ownedOutput?.delete(); } on FileSystemException { /* not published */ }
    } else {
      for (final chunk in chunks) {
        try {
          final file = File(await chunk.task.filePath());
          await file.delete();
        } on FileSystemException {
          // The verified final output is already available.
        }
      }
    }
  }
}

/// Returns a list of chunk information for this task, and sets
/// [parallelDownloadContentLength] to the total length of the download
///
/// Throws a StateError if any information is missing, which should lead
/// to a failure of the [ParallelDownloadTask]
List<Chunk> createChunks(
  ParallelDownloadTask task,
  Map<String, String> headers,
) {
  final requestedChunks = task.urls.length * task.chunks;
  if (requestedChunks <= 0) {
    throw StateError('Number of chunks must be greater than 0');
  }
  final int contentLength;
  try {
    contentLength = getContentLength(headers, task);
  } on StateError {
    throw StateError(
      'Server does not provide content length - cannot chunk download. '
      'If you know the length, set Range or Known-Content-Length header',
    );
  }
  if (contentLength <= 0) {
    throw StateError(
      'Server does not provide content length - cannot chunk download. '
      'If you know the length, set Range or Known-Content-Length header',
    );
  }
  parallelDownloadContentLength = contentLength;
  final acceptsRanges = headers.entries.any(
    (element) =>
        element.key.toLowerCase() == 'accept-ranges' &&
        element.value.toLowerCase() == 'bytes',
  );
  final parentPin = _parallelParentStrongETag(task);
  // Accept-Ranges is advisory. A pinned V2 parent already got a real 206
  // probe; the HEAD and all GETs still have to match its representation.
  if (!acceptsRanges &&
      (parentPin == null || desktopResumeValidator(headers) != parentPin)) {
    throw StateError('Server does not accept ranges - cannot chunk download');
  }
  final actualChunks = min(requestedChunks, contentLength);
  final baseSize = contentLength ~/ actualChunks;
  final remainder = contentLength % actualChunks;
  var offset = 0;
  return [
    for (var i = 0; i < actualChunks; i++)
      () {
        final size = baseSize + (i < remainder ? 1 : 0);
        final from = offset;
        final to = offset + size - 1;
        offset += size;
        return Chunk(
          parentTask: task,
          url: task.urls[i % task.urls.length],
          filename: generateSecureTempFilename('chunk_'),
          fromByte: from,
          toByte: to,
          resourceSize: contentLength,
        );
      }(),
  ];
}

String? _parallelParentStrongETag(Task task) => desktopStrongETag(
  task.headers.entries.firstWhereOrNull(
    (entry) => entry.key.toLowerCase() == 'if-match',
  )?.value,
);
