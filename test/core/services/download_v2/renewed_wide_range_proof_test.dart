import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/services/download_parallel.dart';
import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/persistent_parallel_download.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/parallel_download_fixtures.dart'
    show publishCompletedTestFile;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  for (final mode in [
    'matching',
    'sameTagDifferentBytes',
    'fileChangedAfterProof',
    'afterRecordBeforePacking',
    'missingETag',
  ]) {
    test(
      'sealed wide renewal after cold reopen requires authentic full range: $mode',
      () async {
        final dir = await Directory.systemTemp.createTemp('aw-wide-verified-');
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final size = kDownloadIOSHistoricalRangeProofBytes + 127;
        final body = Uint8List(size);
        for (var i = 0; i < size; i++) {
          body[i] = (i ^ (i >> 11)) & 255;
        }
        final wire = <String>[];
        server.listen((r) async {
          wire.add('${r.uri.path}:${r.headers.value('range')}');
          final res = r.response..statusCode = 206;
          res.headers.set('Content-Range', 'bytes 0-${size - 1}/$size');
          if (mode != 'missingETag') res.headers.set('ETag', '"exact"');
          res.contentLength = size;
          res.add(body);
          await res.close();
        });
        final starts = <DownloadTask>[];
        final owners = <String>{};
        final recs = <String, TaskRecord>{};
        final captured = <String>[];
        final events = <String>[];
        var largeBegins = 0, seals = 0;
        var swapped = false;
        PersistentParallelDownload engine() => PersistentParallelDownload(
          freshRangeLayout:
              DownloadFreshRangeLayout.connectionWidthWithinIOSProof,
          beginLargeRangeSnapshotAssembly: (_) async {
            largeBegins++;
            return true;
          },
          beginIncrementalNativeAssembly: (_) async => true,
          commitNativeAssemblyRange: (_) async =>
              throw StateError('must never re-open sealed writer'),
          retireNativeAssembly: (_) async {},
          sealIncrementalNativeAssembly: (_) async {
            seals++;
            return true;
          },
          reclaimSettledRangeFiles: true,
          startPart: (t, _, _) async {
            starts.add(t);
            owners.add(t.taskId);
            return true;
          },
          cancelParts: (ids) async => owners.removeAll(ids),
          pausePart: (t) async {
            owners.remove(t.taskId);
          },
          livePartIds: () async => Set.of(owners),
          verifyPartSource: verifySavedRangeSourceV2,
          verifyPartSourceDigest: (t, f, n, total, capture) async {
            final value = await verifySavedRangeSourceV2(
              t,
              f,
              n,
              total,
              onVerifiedRemoteDigest: (digest) {
                captured.add(digest);
                capture(digest);
              },
            );
            if (mode == 'fileChangedAfterProof') {
              final open = await f.open(mode: FileMode.writeOnlyAppend);
              try {
                await open.setPosition(7);
                await open.writeByte(body[7] ^ 1);
              } finally {
                await open.close();
              }
            }
            return value;
          },
          onUpdate: (_) {},
          onPartProgress: (_, _, _) {},
          promoteFile: publishCompletedTestFile,
          saveRecord: (r) async {
            recs[r.taskId] = r;
            if (mode == 'afterRecordBeforePacking' &&
                !swapped &&
                r.status == TaskStatus.complete &&
                r.task.group == kPersistentDownloadChunkGroup) {
              swapped = true;
              final local = File(await r.task.filePath());
              final bytes = Uint8List.fromList(body)..[91] = body[91] ^ 1;
              await local.writeAsBytes(bytes, flush: true);
            }
          },
          recordForId: (id) async => recs[id],
          availableStorageBytes: (_) async => 1 << 30,
          diagnosticEvent: (name, _) => events.add(name),
        );
        final parent = ParallelDownloadTask(
          taskId: 'aw_wide_renewed',
          url: 'http://127.0.0.1:${server.port}/expired',
          filename: 'episode.bin',
          directory: dir.path,
          baseDirectory: BaseDirectory.root,
          chunks: 1,
          allowPause: true,
        );
        var e = engine();
        try {
          expect(await e.start(parent, size, freshValidator: '"exact"'), true);
          expect(largeBegins, 1);
          expect(await e.pause(parent), true);
          final fresh = await e.replaceSource(
            parent,
            url: 'http://127.0.0.1:${server.port}/fresh',
            headers: {},
          );
          expect(fresh, isNotNull);
          expect(seals, 1);
          expect(wire, isEmpty);
          final manifest = File(
            '${await parent.filePath()}.parts/manifest.json',
          );
          final sealedManifest = jsonDecode(await manifest.readAsString()) as Map;
          expect(sealedManifest['requireWideOriginProof'], true);
          expect(sealedManifest['schemaVersion'], 10);
          await e.dispose();
          e = engine();
          expect(await e.start(fresh!, size), true);
          final child = starts.last;
          expect(child.url.endsWith('/fresh'), true);
          final file = File(await child.filePath());
          await file.parent.create(recursive: true);
          final saved = Uint8List.fromList(body);
          if (mode == 'sameTagDifferentBytes') saved[size - 5] ^= 1;
          await file.writeAsBytes(saved, flush: true);
          owners.remove(child.taskId);
          e.handleUpdate(
            TaskStatusUpdate(child, TaskStatus.complete, null, null, {
              'content-range': 'bytes 0-${size - 1}/$size',
              'etag': '"exact"',
            }, 206),
          );
          final target = File(await parent.filePath());
          for (var n = 0; n < 600; n++) {
            final status = recs[parent.taskId]?.status;
            if (wire.isNotEmpty &&
                (status == TaskStatus.complete || status == TaskStatus.paused))
              break;
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          expect(
            largeBegins,
            1,
            reason: 'must not re-enroll a second private stage against the same bytes',
          );
          expect(wire, List.filled(mode == 'missingETag' ? 3 : 1, '/fresh:bytes=0-${size - 1}'));
          if (mode == 'matching') {
            expect(captured, [sha256.convert(body).toString()]);
            expect(
              recs[parent.taskId]?.status,
              TaskStatus.complete,
              reason: events.toString(),
            );
            expect(
              await sha256.bind(target.openRead()).first,
              sha256.convert(body),
            );
          } else {
            expect(await target.exists(), false);
            expect(await file.exists(), true);
            expect(
              recs[parent.taskId]?.status,
              TaskStatus.paused,
              reason: events.toString(),
            );
            if (mode == 'afterRecordBeforePacking') expect(swapped, true);
            if (![
              'fileChangedAfterProof',
              'afterRecordBeforePacking',
            ].contains(mode))
              expect(captured, isEmpty);
          }
        } finally {
          await e.dispose();
          await server.close(force: true);
          await dir.delete(recursive: true);
        }
      },
      timeout: const Timeout(Duration(seconds: 40)),
    );
  }
}
