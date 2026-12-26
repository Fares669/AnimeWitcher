import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../base_downloader.dart' show BaseDownloader;
import '../exceptions.dart';
import '../models.dart';
import '../task.dart';
import '../utils.dart';
import 'desktop_downloader.dart';
import 'isolate.dart';

var taskRangeStartByte = 0; // Start of the Task's download range
String? eTagHeader;
late DownloadTask downloadTask; // global because filename may change

Future<String> _defaultPrivateTempDirPath() async {
  if (Platform.isLinux) {
    try {
      final supportDir = await getApplicationSupportDirectory();
      final privateTmp = Directory(p.join(supportDir.path, 'tmp'));
      if (!privateTmp.existsSync()) {
        privateTmp.createSync(recursive: true);
      }
      return privateTmp.path;
    } catch (_) {
      // Fall back to standard temporary directory if unavailable
    }
  }
  return (await getTemporaryDirectory()).path;
}

/// Execute the download task
///
/// Sends updates via the [sendPort] and can be commanded to cancel/pause via
/// the [messagesToIsolate] queue
Future<void> doDownloadTask(
  DownloadTask task,
  ResumeData? resumeData,
  bool isResume,
  Duration requestTimeout,
  String? tempFilePathConfig,
  SendPort sendPort,
) async {
  // use downloadTask from here on as a 'global' variable in this isolate,
  // as we may change the filename of the task
  downloadTask = task;
  var filePath = await downloadTask.filePath();
  // tempFilePath is taken from [resumeDataString] if this is a resuming task.
  // Otherwise, it is an unpredictable CSPRNG path in a private temp directory
  final checkpoint = isResume ? resumeData : null;
  final requiredStartByte = checkpoint?.requiredStartByte ?? 0;
  final byteResume = requiredStartByte > 0;
  final tempFilePath = byteResume
      ? checkpoint!.tempFilepath
      : p.join(
          tempFilePathConfig ?? await _defaultPrivateTempDirPath(),
          generateSecureTempFilename(),
        );
  final validator = checkpoint?.eTag;
  final rangeHeader = downloadTask.headers.entries
      .where((entry) => entry.key.toLowerCase() == 'range').firstOrNull?.value ?? '';
  final range = parseRange(rangeHeader);
  taskRangeStartByte = range.$1;
  final isChunk = task.group == BaseDownloader.chunkGroup;
  var resultStatus = TaskStatus.failed;
  if (isCanceled) {
    await processStatusUpdateInIsolate(
      downloadTask,
      TaskStatus.canceled,
      sendPort,
    );
    return;
  }
  try {
    final client = DesktopDownloader.httpClientForUrl(downloadTask.url);
    if (isPaused) throw http.RequestAbortedException();
    if (byteResume &&
        (!await determineIfResumeIsPossible(tempFilePath, requiredStartByte) ||
         !_isResumeValidator(validator))) {
      throw TaskResumeException('Saved prefix or strong resource validator is unavailable');
    }
    final request = http.AbortableRequest(
      downloadTask.httpRequestMethod,
      Uri.parse(downloadTask.url),
      abortTrigger: stopDownloadRequest(),
    );
    request.headers.addAll(downloadTask.headers);
    request.maxRedirects = defaultMaxRedirects;
    request.persistentConnection = false;
    if (byteResume || isChunk) request.headers['Accept-Encoding'] = 'identity';
    if (byteResume) {
      request.headers['Range'] =
          'bytes=${taskRangeStartByte + requiredStartByte}-${range.$2 ?? ""}';
      request.headers['If-Range'] = validator!;
    }
    switch (downloadTask.postBody) {
      case final Uint8List bytes:
        request.bodyBytes = bytes;
      case final String post:
        request.body = post;
    }
    final response = await client.send(request).timeout(requestTimeout);
    if (!isCanceled) {
      eTagHeader = desktopResumeValidator(response.headers);
      final acceptRangesHeader = response.headers['accept-ranges'];
      final serverAcceptsRanges =
          acceptRangesHeader == 'bytes' || response.statusCode == 206;
      var taskCanResume = false;
      if (downloadTask.allowPause) {
        // determine if this task can be paused
        taskCanResume = serverAcceptsRanges;
        sendPort.send(('taskCanResume', taskCanResume));
      }
      // Never overwrite or truncate a valid prefix because an origin returned
      // 200, an earlier offset, another validator, or a malformed range.
      final offered = _parseContentRange(response.headers['content-range']);
      if ((byteResume || isChunk) && okResponses.contains(response.statusCode)) {
        final parentPin = desktopStrongETag(request.headers['If-Match']);
        final pinned = byteResume ? validator : request.headers['If-Range'];
        final expectedResourceSize = isChunk
            ? (jsonDecode(task.metaData) as Map<String, dynamic>)['resourceSize'] as int?
            : null;
        if (response.statusCode != 206 || offered == null ||
            offered.$1 != taskRangeStartByte + requiredStartByte ||
            offered.$2 != (range.$2 ?? offered.$3 - 1) ||
            (expectedResourceSize != null && offered.$3 != expectedResourceSize) ||
            (response.contentLength != null &&
                response.contentLength != offered.$2 - offered.$1 + 1) ||
            (response.headers['content-encoding'] ?? 'identity').toLowerCase() != 'identity' ||
            (pinned != null && eTagHeader != pinned) ||
            (parentPin != null && eTagHeader != parentPin)) {
          throw TaskResumeException('Server did not confirm the exact saved byte range and validator');
        }
      }
      if (!downloadTask.hasFilename) {
        downloadTask = await taskWithSuggestedFilename(
          downloadTask,
          response.headers,
          true,
        );
        // update the filePath by replacing the last segment with the new filename
        filePath = p.join(p.dirname(filePath), downloadTask.filename);
        log.finest(
          'Suggested filename for taskId ${task.taskId}: ${task.filename}',
        );
      }
      responseHeaders = response.headers;
      responseStatusCode = response.statusCode;
      extractContentType(response.headers);
      if (okResponses.contains(response.statusCode)) {
        resultStatus = await processOkDownloadResponse(
          filePath,
          tempFilePath,
          serverAcceptsRanges,
          taskCanResume,
          byteResume,
          requestTimeout,
          response,
          sendPort,
          requiredStartByte: requiredStartByte,
          verifiedRange: offered,
        );
        if (resultStatus == TaskStatus.complete && isChunk && byteResume && offered != null) {
          // The current response attested only the requested suffix. After
          // verified append, report the covered whole slot to the parent.
          responseHeaders = {
            ...response.headers,
            'content-range': 'bytes $taskRangeStartByte-${offered.$2}/${offered.$3}',
          };
        }
      } else {
        // not an OK response
        responseBody = await responseContent(
          response,
          timeout: requestTimeout,
          maxBytes: DesktopDownloader.maxErrorBodyBytes,
        );
        if (byteResume && const {401, 403, 404}.contains(response.statusCode)) {
          // A failed renewal must not let the app cancel a proven old prefix
          // and start a new source implicitly. No new body has been appended.
          taskException = TaskResumeException(
            'Desktop range checkpoint: source returned HTTP ${response.statusCode}',
          );
        } else if (response.statusCode == 404) {
          resultStatus = TaskStatus.notFound;
        } else {
          taskException = TaskHttpException(
            responseBody?.isNotEmpty == true
                ? responseBody!
                : response.reasonPhrase ?? 'Invalid HTTP Request',
            response.statusCode,
          );
        }
      }
    }
  } on http.RequestAbortedException catch (e) {
    if (isPaused && !isCanceled) {
      sendPort.send(('resumeData', checkpoint?.data ?? '',
          checkpoint?.requiredStartByte ?? 0, checkpoint?.eTag));
      resultStatus = TaskStatus.paused;
    } else if (!isCanceled) {
      setTaskError(e);
    }
  } catch (e) {
    logError(downloadTask, e.toString());
    setTaskError(e);
  }
  if (byteResume && resultStatus != TaskStatus.paused &&
      resultStatus != TaskStatus.complete && !isCanceled &&
      await determineIfResumeIsPossible(tempFilePath, requiredStartByte)) {
    // A rejected new response has not touched the prior prefix.
    sendPort.send(('resumeData', tempFilePath, requiredStartByte, validator));
  }
  if (byteResume && resultStatus == TaskStatus.failed &&
      taskException is TaskResumeException &&
      !taskException!.description.startsWith('Desktop range checkpoint: ')) {
    taskException = TaskResumeException(
      'Desktop range checkpoint: ${taskException!.description}',
    );
  }
  if (isCanceled) {
    // cancellation overrides other results
    resultStatus = TaskStatus.canceled;
  }
  await processStatusUpdateInIsolate(downloadTask, resultStatus, sendPort);
}

/// Return true if resume is possible
///
/// Confirms that file at [tempFilePath] exists and its length equals
/// [requiredStartByte]
Future<bool> determineIfResumeIsPossible(
  String tempFilePath,
  int requiredStartByte,
) async {
  if (await FileSystemEntity.type(tempFilePath, followLinks: false) ==
      FileSystemEntityType.file) {
    if (await File(tempFilePath).length() == requiredStartByte) {
      return true;
    } else {
      log.fine('Partially downloaded file is corrupted, resume not possible');
    }
  } else {
    log.fine('Partially downloaded file not available, resume not possible');
  }
  return false;
}

/// Process response with valid response code
///
/// Performs the actual bytes transfer from response to a temp file,
/// and handles the result of the transfer:
/// - .complete -> copy temp to final file location
/// - .failed -> delete temp file
/// - .paused -> post resume information
Future<TaskStatus> processOkDownloadResponse(
  String filePath,
  String tempFilePath,
  bool serverAcceptsRanges,
  bool taskCanResume,
  bool isResume,
  Duration requestTimeout,
  http.StreamedResponse response,
  SendPort sendPort, {
  required int requiredStartByte,
  required (int, int, int)? verifiedRange,
}) async {
  // contentLength is extracted from response header, and if not available
  // we attempt to extract from [Task.headers], allowing developer to
  // set the content length if already known
  final contentLength = verifiedRange == null
      ? getContentLength(response.headers, downloadTask)
      : verifiedRange.$2 - verifiedRange.$1 + 1;
  startByte = requiredStartByte;
  var resultStatus = TaskStatus.failed;
  var oversized = false;
  var actualTempFilePath = tempFilePath;
  IOSink? outStream;
  try {
    // do the actual download
    try {
      Directory(p.dirname(actualTempFilePath)).createSync(recursive: true);
      if (!isResume) {
        await File(actualTempFilePath).create(exclusive: true);
      }
      outStream = File(actualTempFilePath)
          .openWrite(mode: isResume ? FileMode.append : FileMode.write);
    } catch (e) {
      if (!isResume) {
        // Fallback to the target download directory as a hidden file
        final targetDir = p.dirname(filePath);
        Directory(targetDir).createSync(recursive: true);
        actualTempFilePath = p.join(targetDir, '.${p.basename(tempFilePath)}');
        log.info(
          'Standard temporary directory not writeable ($e). '
          'Falling back to target directory temp file: $actualTempFilePath',
        );
        await File(actualTempFilePath).create(exclusive: true);
        outStream = File(actualTempFilePath).openWrite(mode: FileMode.write);
      } else {
        rethrow;
      }
    }
    // Content-Length is optional for chunked responses. Never let unframed
    // bytes write beyond the claimed slot, even before the file is published.
    var remaining = contentLength;
    final body = verifiedRange == null ? response.stream : response.stream.takeWhile((data) {
      if (data.length > remaining) {
        oversized = true;
        return false;
      }
      remaining -= data.length;
      return true;
    });
    final transferBytesResult = await transferBytes(
      body,
      outStream,
      contentLength,
      downloadTask,
      sendPort,
      requestTimeout,
    );
    if (oversized) throw TaskResumeException('Range body exceeded its declared bounds');
    switch (transferBytesResult) {
      case .complete:
        if (verifiedRange != null && bytesTotal != contentLength) {
          throw TaskConnectionException('Range ended before its declared length');
        }
        // verify destination path stays inside configured base/target directory
        await verifyTaskDestinationPath(downloadTask, filePath);
        // copy file to destination, creating dirs if needed
        await outStream.flush();
        final dirPath = p.dirname(filePath);
        Directory(dirPath).createSync(recursive: true);
        File(actualTempFilePath).copySync(filePath);
        resultStatus = TaskStatus.complete;

      case .canceled:
        // temp file is deleted in finally, after closing outStream
        resultStatus = TaskStatus.canceled;

      case .paused:
        if (taskCanResume) {
          await outStream.flush();
          await outStream.close();
          outStream = null;
          final file = File(actualTempFilePath);
          final actualBytes = await file.length();
          if (actualBytes != bytesTotal + startByte) {
            throw TaskResumeException('Could not persist the exact paused prefix');
          }
          sendPort.send(('resumeData', actualTempFilePath, actualBytes, eTagHeader));
          resultStatus = TaskStatus.paused;
        } else {
          taskException = TaskResumeException(
            'Task was paused but cannot resume',
          );
          resultStatus = TaskStatus.failed;
        }

      case .failed:
        break;

      default:
        throw ArgumentError('Cannot process $transferBytesResult');
    }
  } catch (e) {
    logError(downloadTask, e.toString());
    setTaskError(e);
  } finally {
    try {
      try {
        await outStream?.close();
      } catch (_) {}
      final tempFile = File(actualTempFilePath);
      if (oversized && tempFile.existsSync()) {
        // The new response violated its framing. Discard that response only,
        // not the pre-existing validated prefix of a resumed range.
        final file = await tempFile.open(mode: FileMode.writeOnlyAppend);
        try {
          if (await file.length() < requiredStartByte) {
            throw const FileSystemException('Previous prefix is no longer available');
          }
          await file.truncate(requiredStartByte);
          await file.flush();
        } finally {
          await file.close();
        }
      }
      final verifiedBytes = tempFile.existsSync()
          ? min(oversized ? requiredStartByte : bytesTotal + startByte, tempFile.lengthSync())
          : 0;
      final retryConfig = downloadTask.options?.retryConfig;
      final minResumeBytes = retryConfig?.resetRetriesOnProgress == true
          ? min(1 << 20, retryConfig!.minProgressBytes)
          : 1 << 20;
      if (resultStatus == TaskStatus.failed &&
          serverAcceptsRanges &&
          (verifiedBytes > minResumeBytes || (isResume && verifiedBytes > 0))) {
        // send ResumeData to allow resume after fail
        sendPort.send((
          'resumeData',
          actualTempFilePath,
          verifiedBytes,
          eTagHeader,
        ));
      } else if (resultStatus != TaskStatus.paused && tempFile.existsSync()) {
        tempFile.deleteSync();
      }
    } catch (e) {
      logError(
        downloadTask,
        'Could not settle temp file $actualTempFilePath: $e',
      );
    }
  }
  return resultStatus;
}

final _strictContentRange = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$');
final _strongETag = RegExp(r'^"[!#-~\x80-\xff]*"$');

(int, int, int)? _parseContentRange(String? header) {
  final match = _strictContentRange.firstMatch(header?.trim() ?? '');
  if (match == null) return null;
  final start = int.tryParse(match[1]!);
  final end = int.tryParse(match[2]!);
  final total = int.tryParse(match[3]!);
  if (start == null || end == null || total == null || end < start || total <= end) {
    return null;
  }
  return (start, end, total);
}

bool _isResumeValidator(String? validator) {
  if (validator == null) return false;
  if (_strongETag.stringMatch(validator) == validator) return true;
  return _validatorDate(validator) != null;
}

DateTime? _validatorDate(String? value) {
  if (value == null) return null;
  try {
    final parsed = HttpDate.parse(value);
    return HttpDate.format(parsed) == value ? parsed : null;
  } on FormatException {
    return null;
  } on HttpException {
    return null;
  }
}

/// A single strong tag, not a wildcard, weak tag, or an If-Match tag list.
String? desktopStrongETag(String? value) {
  final tag = value?.trim();
  return tag != null && _strongETag.stringMatch(tag) == tag ? tag : null;
}

/// A weak or missing validator cannot authorize an append to prior bytes.
String? desktopResumeValidator(Map<String, String> headers) {
  final etag = headers['etag']?.trim();
  if (etag != null) return desktopStrongETag(etag);
  final modified = headers['last-modified']?.trim();
  final modifiedAt = _validatorDate(modified);
  final date = _validatorDate(headers['date']?.trim());
  return modifiedAt != null && date != null &&
      date.difference(modifiedAt) >= const Duration(seconds: 60) ? modified : null;
}

/// Extract content type from [headers] and set [mimeType] and [charSet]
void extractContentType(Map<String, String> headers) {
  final contentType = headers['content-type'];
  if (contentType != null) {
    final regEx = RegExp(r'(.*);\s*charset\s*=(.*)');
    final match = regEx.firstMatch(contentType);
    if (match != null) {
      mimeType = match.group(1);
      charSet = match.group(2);
    } else {
      mimeType = contentType;
    }
  }
}
