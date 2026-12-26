import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:background_downloader/background_downloader.dart';
import 'package:background_downloader/src/chunk.dart';
import 'package:background_downloader/src/desktop/desktop_downloader.dart';
import 'package:background_downloader/src/desktop/isolate.dart' as control;
import 'package:background_downloader/src/desktop/parallel_download_isolate.dart'
    as owner;
import 'package:background_downloader/src/desktop/settled_range_staging.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

final class _FixtureDirectories extends PathProviderPlatform {
  _FixtureDirectories(this.root);
  final String root;
  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
  @override
  Future<String?> getApplicationDocumentsPath() async => root;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // Synthetic loopback only. No app, media provider, or Internet requests.
  HttpOverrides.global = null;
  late Directory root;
  final desktop = Platform.isLinux || Platform.isMacOS || Platform.isWindows;
  setUpAll(() async {
    if (!desktop) return;
    root = await Directory.systemTemp.createTemp('desktop-package-assembly-');
    PathProviderPlatform.instance = _FixtureDirectories(root.path);
    DesktopDownloader.setHttpClient(const Duration(seconds: 10), {}, false);
  });
  setUp(() {
    owner.lastTaskStatus = TaskStatus.running;
    owner.parallelTaskStatusUpdateCompleter = Completer<TaskStatusUpdate>();
    control.isCanceled = false;
    control.isPaused = false;
  });
  tearDownAll(() async {
    if (desktop) await root.delete(recursive: true);
  });

  Future<void> waitFor(bool Function() check, List<Object> failures) async {
    for (var i = 0; i < 500; i++) {
      if (failures.isNotEmpty) throw failures.first;
      if (check()) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('Timed out waiting for the real package parent owner');
  }

  for (final scenario in [
    'complete',
    'pause-resume',
    'cancel',
    'single',
    'wide',
  ]) {
    test(
      'desktop package owner: $scenario',
      () async {
        final chunks = scenario == 'single'
            ? 1
            : scenario == 'wide'
            ? 32
            : 2;
        final body = Uint8List.fromList(
          List.generate(2 * 1024 * 1024 + 19, (i) => (i * 13 + (i >> 7)) & 255),
        );
        final gate = Completer<void>();
        final childPaths = <String, String>{};
        final live = <Future<void>>[];
        final failures = <Object>[];
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final port = ReceivePort();
        final client = HttpClient();
        var headCount = 0;
        final wire = <(int, int)>[];
        addTearDown(() async {
          if (!gate.isCompleted) gate.complete();
          client.close(force: true);
          port.close();
          await server.close(force: true);
        });
        server.listen((request) async {
          final response = request.response;
          response.headers.set('accept-ranges', 'bytes');
          if (request.method == 'HEAD') {
            headCount++;
            response.contentLength = body.length;
          } else {
            final range = RegExp(r'^bytes=(\d+)-(\d+)$')
                .firstMatch(request.headers.value('range') ?? '')!;
            final from = int.parse(range.group(1)!);
            final to = int.parse(range.group(2)!);
            wire.add((from, to));
            response.statusCode = HttpStatus.partialContent;
            response.contentLength = to - from + 1;
            response.headers.set(
              'content-range',
              'bytes $from-$to/${body.length}',
            );
            if (from == 0 && chunks > 1) await gate.future;
            response.add(Uint8List.sublistView(body, from, to + 1));
          }
          await response.close();
        });
        final target = File(p.join(root.path, '$scenario.mp4'));
        final stage = File(p.join('${target.path}.bd-staging', 'payload'));
        final task = ParallelDownloadTask(
          taskId: 'desk-$scenario',
          url: 'http://127.0.0.1:${server.port}/file',
          directory: root.path,
          filename: p.basename(target.path),
          baseDirectory: BaseDirectory.root,
          chunks: chunks,
          allowPause: true,
        );
        String? saved;
        bool ignoreCanceledOriginal = false;
        Future<void> drive(DownloadTask child, bool resumed) async {
          try {
            final req = await client.getUrl(Uri.parse(child.url));
            req.headers.set('range', child.headers['Range']!);
            final response = await req.close();
            final file = File(await child.filePath());
            childPaths[child.taskId] = file.path;
            final sink = file.openWrite();
            await response.pipe(sink);
            if ((scenario == 'pause-resume' || scenario == 'cancel') &&
                ignoreCanceledOriginal &&
                !resumed &&
                child.headers['Range']!.startsWith('bytes=0-'))
              return;
            final contentRange = response.headers.value('content-range')!;
            await owner.chunkStatusUpdate(
              task,
              TaskStatusUpdate(child, TaskStatus.complete, null, null, {
                'content-range': contentRange,
              }, response.statusCode),
              port.sendPort,
            );
          } catch (e) {
            failures.add(e);
          }
        }

        final subscription = port.listen((message) {
          if (message case ('enqueueChild', final DownloadTask child)) {
            live.add(drive(child, false));
          }
          if (message case ('resumeChild', final Chunk chunk)) {
            live.add(drive(chunk.task, true));
          }
          if (message case (
            'pauseTasks',
            final List<DownloadTask> unfinished,
          )) {
            // This fixture models the control boundary; the full V2 test
            // exercises the real isolate and on-disk paused child rows.
            unawaited(
              owner.finishParallelPause(task, [
                for (final child in unfinished)
                  (child.taskId, TaskStatus.paused, 0, null),
              ], port.sendPort),
            );
          }
          if (message case ('resumeData', final String checkpoint, _, _)) {
            saved = checkpoint;
          }
        });
        addTearDown(subscription.cancel);
        final transfer = owner.doParallelDownloadTask(
          task,
          null,
          false,
          const Duration(seconds: 10),
          port.sendPort,
        );
        if (chunks == 1) {
          await transfer;
          expect(
            (await owner.parallelTaskStatusUpdateCompleter.future).status,
            TaskStatus.complete,
          );
        } else {
          await waitFor(
            () => stage.existsSync() && stage.lengthSync() == body.length,
            failures,
          );
          expect(target.existsSync(), isFalse);
          if (scenario == 'pause-resume' || scenario == 'cancel') {
            final settled = await File(
              childPaths.values.firstWhere((path) => File(path).existsSync()),
            ).length();
            expect(settled, greaterThan(0));
            ignoreCanceledOriginal = true;
          }
          if (scenario == 'pause-resume') {
            control.isPaused = true;
            await owner.pauseParallelDownloadTask(task, port.sendPort);
            await transfer;
            await waitFor(() => saved != null, failures);
            expect(
              (await owner.parallelTaskStatusUpdateCompleter.future).status,
              TaskStatus.paused,
            );
            expect(stage.existsSync(), isFalse);
            expect(target.existsSync(), isFalse);
            control.isPaused = false;
            owner.lastTaskStatus = TaskStatus.running;
            owner.parallelTaskStatusUpdateCompleter =
                Completer<TaskStatusUpdate>();
            gate.complete();
            await Future.wait([...live]); // old simulated child has stopped
            await owner.doParallelDownloadTask(
              task,
              ResumeData(task, saved!, -1, null),
              true,
              const Duration(seconds: 10),
              port.sendPort,
            );
            expect(
              (await owner.parallelTaskStatusUpdateCompleter.future).status,
              TaskStatus.complete,
            );
            expect(headCount, 1, reason: 'resume used the package checkpoint');
          } else if (scenario == 'cancel') {
            control.isCanceled = true;
            await owner.cancelParallelDownloadTask(task, port.sendPort);
            await transfer;
            expect(
              (await owner.parallelTaskStatusUpdateCompleter.future).status,
              TaskStatus.canceled,
            );
            expect(stage.existsSync(), isFalse);
            expect(target.existsSync(), isFalse);
            gate.complete();
            await Future.wait([...live]);
            return;
          } else {
            gate.complete();
            await transfer;
            expect(
              (await owner.parallelTaskStatusUpdateCompleter.future).status,
              TaskStatus.complete,
            );
          }
        }
        await Future.wait([...live]);
        expect(failures, isEmpty);
        expect(await target.readAsBytes(), orderedEquals(body));
        if (scenario == 'wide') {
          expect(childPaths, hasLength(32));
          expect(wire, hasLength(32));
          wire.sort((a, b) => a.$1.compareTo(b.$1));
          var offset = 0;
          for (final (from, to) in wire) {
            expect(from, offset);
            expect(to, greaterThanOrEqualTo(from));
            offset = to + 1;
          }
          expect(offset, body.length);
        }
        expect(stage.existsSync(), isFalse);
      },
      skip: !desktop,
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }

  test(
    'a strongly pinned range plan does not require advisory HEAD Accept-Ranges',
    () {
      final task = ParallelDownloadTask(
        url: 'http://127.0.0.1/test',
        filename: 'asset.mp4',
        chunks: 4,
        headers: const {'If-Match': '"v1"'},
      );
      expect(
        owner.createChunks(task, const {
          'content-length': '100',
          'etag': '"v1"',
        }),
        hasLength(4),
      );
      expect(
        () => owner.createChunks(task, const {
          'content-length': '100',
          'etag': '"v2"',
        }),
        throwsStateError,
      );
      expect(
        () => owner.createChunks(task.copyWith(headers: {}), const {
          'content-length': '100',
          'etag': '"v1"',
        }),
        throwsStateError,
      );
    },
    skip: !desktop,
  );

  test(
    'unknown space fails back and exclusive publish never replaces',
    () async {
      final source = File(p.join(root.path, 'settled'))
        ..writeAsBytesSync([5, 6, 7]);
      final target = File(p.join(root.path, 'occupied'))
        ..writeAsBytesSync([91]);
      final range = (path: source.path, offset: 0, length: 3);
      final staging = SettledRangeStaging(
        target: () async => target.path,
        owner: 'test',
        totalBytes: 3,
        availableBytes: (_) => null,
      );
      staging.offer(range, outstandingBytes: 3);
      expect(await staging.finish([range]), StagingResult.useOriginals);
      expect(desktopRenameExclusive(source.path, target.path), isFalse);
      expect(await source.readAsBytes(), [5, 6, 7]);
      expect(await target.readAsBytes(), [91]);
      expect(Directory('${target.path}.bd-staging').existsSync(), isFalse);
    },
    skip: !desktop,
  );
}
