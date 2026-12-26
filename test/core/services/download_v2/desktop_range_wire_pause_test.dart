import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:async/async.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:background_downloader/src/desktop/desktop_downloader.dart';
import 'package:background_downloader/src/desktop/download_isolate.dart';
import 'package:background_downloader/src/desktop/isolate.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

// Run the exact desktop byte worker and controller, not a fake range reader.
// Absolute paths avoid a Flutter-test-only path_provider channel in the
// background isolate. Every Resume starts a new Dart worker.
Future<void> _worker((DownloadTask, ResumeData?, String, SendPort) args) async {
  final (task, checkpoint, directory, reply) = args;
  final controls = ReceivePort();
  DesktopDownloader.setHttpClient(const Duration(seconds: 15), {}, false);
  unawaited(listenToIncomingMessages(task, StreamQueue(controls), reply));
  reply.send(controls.sendPort);
  try {
    await doDownloadTask(
      task,
      checkpoint,
      checkpoint != null,
      const Duration(seconds: 15),
      directory,
      reply,
    );
  } finally {
    DesktopDownloader.closeHttpClients();
    controls.close();
    reply.send('writerFinished');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  for (final scenario in [
    'stable',
    'changed validator',
    'ignored range',
    'wrong offset',
    'wrong total',
    'short chunked',
    'oversize chunked',
    'deleted',
    'expired 401',
    'expired 403',
    'fresh deleted',
    'fresh changed validator',
    'fresh missing validator',
  ]) {
    test('real desktop byte worker: $scenario', () async {
      final dir = await Directory.systemTemp.createTemp('aw-desktop-wire-');
      const slotSize = 1048576;
      const originSize = 2 * slotSize;
      const partStart = slotSize;
      const batch = 96 * 1024;
      const validator = '"resource-A"';
      final wire = <(int, int, String?)>[];
      final body = Uint8List.fromList(
        List.generate(originSize, (i) => (i * 29 + (i >> 11)) & 255),
      );
      final listening = <Completer<void>>[];
      final gate = Completer<void>();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var next = 'pause';
      server.listen((request) async {
        final match = RegExp(r'^bytes=(\d+)-(\d+)$')
            .firstMatch(request.headers.value('range') ?? '');
        final response = request.response..bufferOutput = false;
        if (match == null) {
          response.statusCode = 416;
          await response.close();
          return;
        }
        final from = int.parse(match[1]!);
        final to = int.parse(match[2]!);
        wire.add((from, to, request.headers.value('if-range')));
        final mode = next;
        if (mode.endsWith('deleted') || mode.startsWith('expired ')) {
          response.statusCode = mode.endsWith('deleted')
              ? 404
              : int.parse(mode.split(' ').last);
          await response.close();
          return;
        }
        final actual = mode == 'wrong offset' ? from - 1 : from;
        response.headers.set('accept-ranges', 'bytes');
        if (mode != 'fresh missing validator') {
          response.headers.set(
            'etag',
            mode.endsWith('changed validator') ? '"resource-B"' : validator,
          );
        }
        if (mode != 'ignored range') {
          response.statusCode = 206;
          response.headers.set(
            'content-range',
            'bytes $actual-$to/${mode == 'wrong total' ? originSize + 1 : originSize}',
          );
        }
        final length = to - actual + 1;
        if (!mode.endsWith('chunked')) response.contentLength = length;
        try {
          final give = switch (mode) {
            'pause' => batch,
            'short chunked' => batch ~/ 2,
            _ => length,
          };
          response.add(Uint8List.sublistView(body, actual, actual + give));
          if (mode == 'oversize chunked') response.add([7, 8, 9]);
          await response.flush();
          if (mode == 'pause') {
            listening.last.complete();
            await gate.future;
          }
          await response.close();
        } on HttpException {
          // A deliberate mid-body pause disconnects before the advertised EOF.
        } on SocketException {
          // Same deliberate disconnect.
        } on StateError {
          // The test writer announced an incomplete body length.
        }
      });
      final task = DownloadTask(
        url: 'http://127.0.0.1:${server.port}/asset',
        taskId: 'desktop-ranged-child',
        directory: dir.path,
        filename: 'file.part',
        baseDirectory: BaseDirectory.root,
        group: FileDownloader.chunkGroup,
        allowPause: true,
        updates: Updates.statusAndProgress,
        headers: {
          'Range': 'bytes=$partStart-${originSize - 1}',
          if (scenario.startsWith('fresh ')) 'If-Match': validator,
        },
        metaData:
            '{"parentTaskId":"desktop-ranged-parent","from":$partStart,"to":${originSize - 1},"resourceSize":$originSize}',
      );
      final checkpointFile = File(p.join(dir.path, 'checkpoint.json'));
      final destination = File(await task.filePath());
      Future<(TaskStatus, ResumeData?)> run(
        ResumeData? checkpoint, {
        bool pause = false,
      }) async {
        final updates = ReceivePort();
        final messages = StreamQueue<dynamic>(updates);
        if (pause) listening.add(Completer<void>());
        final worker = await Isolate.spawn(_worker, (
          task,
          checkpoint,
          dir.path,
          updates.sendPort,
        ));
        try {
          final control = await messages.next as SendPort;
          if (pause) {
            await listening.last.future.timeout(const Duration(seconds: 3));
            // The accepted progress must come from the worker, not the sender.
            Object? message;
            do {
              message = await messages.next.timeout(const Duration(seconds: 3));
            } while (message
                    is! (String, Task, double, int, double, Duration) ||
                message.$1 != 'progressUpdate' ||
                message.$3 <= 0);
            final expected = (checkpoint?.requiredStartByte ?? 0) + batch;
            final pending = checkpoint == null
                ? dir.listSync().whereType<File>().singleWhere(
                    (f) => p
                        .basename(f.path)
                        .startsWith('com.bbflight.background_downloader.'),
                  )
                : File(checkpoint.tempFilepath);
            for (var i = 0; pending.lengthSync() != expected && i < 300; i++) {
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
            expect(pending.lengthSync(), expected);
            control.send('pause');
          }
          TaskStatus? status;
          TaskException? failure;
          ResumeData? saved;
          while (true) {
            final message = await messages.next.timeout(
              const Duration(seconds: 3),
            );
            if (message == 'writerFinished') break;
            if (message case (
              'statusUpdate',
              Task _,
              final TaskStatus update,
              final TaskException? exception,
              _,
              _,
              _,
              _,
              _,
            )) {
              status = update;
              failure = exception;
            }
            if (message case (
              'resumeData',
              final String file,
              final int offset,
              final String? etag,
            )) {
              saved = ResumeData(task, file, offset, etag);
            }
          }
          if (pause)
            expect(status, TaskStatus.paused, reason: failure?.description);
          return (status!, saved);
        } finally {
          await messages.cancel(immediate: true);
          updates.close();
          worker.kill(priority: Isolate.immediate);
        }
      }

      try {
        if (scenario.startsWith('fresh ')) {
          next = scenario;
          final (status, checkpoint) = await run(null);
          expect(
            status,
            scenario == 'fresh deleted'
                ? TaskStatus.notFound
                : TaskStatus.failed,
          );
          expect(checkpoint, isNull);
          expect(await destination.exists(), isFalse);
          expect(wire, hasLength(1));
          return;
        }
        final cycles = scenario == 'stable' ? 3 : 1;
        for (var cycle = 0; cycle < cycles; cycle++) {
          final old = await checkpointFile.exists()
              ? ResumeData.fromJsonString(await checkpointFile.readAsString())
              : null;
          final (status, saved) = await run(old, pause: true);
          expect(status, TaskStatus.paused);
          expect(saved, isNotNull);
          final offset = (cycle + 1) * batch;
          expect(saved!.requiredStartByte, offset);
          final before = await File(saved.tempFilepath).readAsBytes();
          expect(
            sha256.convert(before),
            sha256.convert(
              Uint8List.sublistView(body, partStart, partStart + offset),
            ),
          );
          expect(await destination.exists(), isFalse);
          expect(wire.last.$1, partStart + cycle * batch);
          if (cycle > 0) expect(wire.last.$3, validator);
          await checkpointFile.writeAsString(
            jsonEncode(saved.toJson()),
            flush: true,
          );
        }
        final saved = ResumeData.fromJsonString(
          await checkpointFile.readAsString(),
        );
        next = scenario == 'stable' ? 'complete' : scenario;
        final (status, checkpoint) = await run(saved);
        expect(wire.last, (
          partStart + saved.requiredStartByte,
          originSize - 1,
          validator,
        ));
        if (scenario == 'stable') {
          expect(status, TaskStatus.complete);
          expect(
            sha256.convert(await destination.readAsBytes()),
            sha256.convert(Uint8List.sublistView(body, partStart)),
          );
        } else {
          expect(status, TaskStatus.failed);
          expect(await destination.exists(), isFalse);
          final verifiedOffset =
              saved.requiredStartByte +
              (scenario == 'short chunked' ? batch ~/ 2 : 0);
          expect(checkpoint?.requiredStartByte, verifiedOffset);
          expect(
            sha256.convert(await File(saved.tempFilepath).readAsBytes()),
            sha256.convert(
              Uint8List.sublistView(
                body,
                partStart,
                partStart + verifiedOffset,
              ),
            ),
          );
          expect(
            wire,
            hasLength(2),
            reason: 'rejected resume never requested the prefix again',
          );
        }
      } finally {
        if (!gate.isCompleted) gate.complete();
        await server.close(force: true);
        await dir.delete(recursive: true);
      }
    });
  }
}
