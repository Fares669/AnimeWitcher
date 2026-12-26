import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/platform/platform_capabilities.dart';
import 'package:animewitcher/core/services/download_v2/download_transport_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/gopeed/gopeed_client.dart';
import 'package:animewitcher/core/services/gopeed/gopeed_download_gateway.dart';
import 'package:animewitcher/core/services/gopeed/gopeed_models.dart';
import 'package:animewitcher/core/services/gopeed/libgopeed_worker.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const String _kDefaultLibgopeedPath =
    '/home/ubuntu/.gemini/antigravity-cli/brain/97c2a760-2714-46db-bfef-d85908ebc668/scratch/libgopeed/libgopeed.so';

String _resolveTestLibgopeedPath() {
  final fromEnv = Platform.environment['LIBGOPEED_PATH']?.trim() ?? '';
  return fromEnv.isNotEmpty ? fromEnv : _kDefaultLibgopeedPath;
}

String _sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

Uint8List _buildDeterministicPayload(int size) {
  final bytes = Uint8List(size);
  var state = 0x13579bdf;
  for (var i = 0; i < size; i++) {
    state = (state * 1664525 + 1013904223) & 0xffffffff;
    bytes[i] = (state >> 16) & 0xff;
  }
  return bytes;
}

void main() {
  final libPath = _resolveTestLibgopeedPath();
  final libExists = File(libPath).existsSync();
  final skipReason = libExists
      ? null
      : 'Real libgopeed.so not found at $libPath';

  group('libgopeed live FFI integration', skip: skipReason, () {
    const payloadSize = 2 * 1024 * 1024; // 2 MiB
    late Uint8List payload;
    late String expectedSha256;
    late String etag;
    late Directory tempDir;
    late HttpServer server;
    late Uri baseUri;
    late LibgopeedWorker worker;
    late GopeedClient client;
    late GopeedDownloadGateway gateway;
    late List<Map<String, String>> observedHeaders;

    setUpAll(() async {
      payload = _buildDeterministicPayload(payloadSize);
      expectedSha256 = _sha256Hex(payload);
      etag = '"${expectedSha256.substring(0, 16)}"';
      observedHeaders = <Map<String, String>>[];

      tempDir = await Directory.systemTemp.createTemp('gopeed_live_ffi_');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      baseUri = Uri.parse('http://127.0.0.1:${server.port}');

      unawaited(
        server.forEach((request) async {
          try {
            final headers = <String, String>{};
            request.headers.forEach((name, values) {
              headers[name.toLowerCase()] = values.join(', ');
            });
            observedHeaders.add(headers);

            final path = request.uri.path;
            if (path == '/expired') {
              request.response.statusCode = HttpStatus.forbidden;
              request.response.write('expired');
              await request.response.close();
              return;
            }

            final slow = path == '/slow';
            final response = request.response;
            response.headers
              ..set(HttpHeaders.acceptRangesHeader, 'bytes')
              ..set(HttpHeaders.etagHeader, etag)
              ..set(HttpHeaders.contentTypeHeader, 'application/octet-stream');

            final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
            var start = 0;
            var end = payload.length - 1;
            if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
              final spec = rangeHeader.substring('bytes='.length).split('-');
              start = int.parse(spec[0]);
              if (spec.length > 1 && spec[1].isNotEmpty) {
                end = int.parse(spec[1]).clamp(start, payload.length - 1);
              }
              response.statusCode = HttpStatus.partialContent;
              response.headers.set(
                HttpHeaders.contentRangeHeader,
                'bytes $start-$end/${payload.length}',
              );
            } else {
              response.statusCode = HttpStatus.ok;
            }

            final sliceLen = end - start + 1;
            response.contentLength = sliceLen;
            if (request.method == 'HEAD') {
              await response.close();
              return;
            }

            if (slow) {
              const chunkSize = 32 * 1024;
              var offset = start;
              while (offset <= end) {
                final chunkEnd = (offset + chunkSize - 1).clamp(start, end);
                response.add(Uint8List.sublistView(payload, offset, chunkEnd + 1));
                await response.flush();
                offset = chunkEnd + 1;
                await Future<void>.delayed(const Duration(milliseconds: 25));
              }
            } else {
              response.add(Uint8List.sublistView(payload, start, end + 1));
            }
            await response.close();
          } catch (_) {
            // Client paused or canceled mid-response.
          }
        }),
      );

      worker = LibgopeedWorker(libraryPath: libPath);
      client = GopeedClient(transport: worker);
      gateway = GopeedDownloadGateway(
        client: client,
        storageDirProvider: () async => p.join(tempDir.path, 'bolt_store'),
        statusPollThrottle: const Duration(milliseconds: 100),
        capabilities: const PlatformCapabilities.forEnvironment(
          isWeb: false,
          operatingSystem: 'linux',
        ),
      );
      await gateway.initialize();
    });

    tearDownAll(() async {
      await gateway.dispose();
      await client.dispose();
      await server.close(force: true);
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('1. multi-connection WriteAt (connections: 4) completes with matching SHA-256 and no .part files', () async {
      final outDir = Directory(p.join(tempDir.path, 'multi'))
        ..createSync(recursive: true);
      final dest = p.join(outDir.path, 'episode_multi.mp4');

      final handle = await gateway.start(
        DownloadTaskSpecV2(
          taskId: 'aw_v2_dl_10000000000000000000000000000001_g1',
          url: baseUri.resolve('/file').toString(),
          destinationPath: dest,
          headers: const <String, String>{},
          allowPause: true,
          retries: 2,
          parallelChunks: 4,
          expectedBytes: payloadSize,
        ),
      );

      await (handle as CompletingDownloadTransportHandleV2).completion.timeout(
        const Duration(seconds: 30),
      );
      expect(handle.current.status, DownloadTransportStatus.complete);
      expect(handle.current.progress, 1.0);

      final downloadedFile = File(dest);
      expect(await downloadedFile.exists(), isTrue);
      final actualBytes = await downloadedFile.readAsBytes();
      expect(actualBytes.length, payloadSize);
      expect(_sha256Hex(actualBytes), expectedSha256);

      final strayEntries = outDir
          .listSync()
          .map((e) => p.basename(e.path))
          .toList();
      expect(strayEntries, <String>['episode_multi.mp4']);

      await gateway.removeTracking(handle.taskId);
      expect(await downloadedFile.exists(), isTrue);
    });

    test('2. pause and continue mid-transfer resumes and matches byte-for-byte', () async {
      final outDir = Directory(p.join(tempDir.path, 'pause_resume'))
        ..createSync(recursive: true);
      final dest = p.join(outDir.path, 'episode_slow.mp4');

      final handle = await gateway.start(
        DownloadTaskSpecV2(
          taskId: 'aw_v2_dl_10000000000000000000000000000002_g1',
          url: baseUri.resolve('/slow').toString(),
          destinationPath: dest,
          headers: const <String, String>{},
          allowPause: true,
          retries: 2,
          parallelChunks: 2,
          expectedBytes: payloadSize,
        ),
      );

      // Wait until the download has actually started streaming bytes.
      final started = Completer<void>();
      final sub = handle.snapshots.listen((snap) {
        if (!started.isCompleted &&
            snap.status == DownloadTransportStatus.running &&
            (snap.transferredBytes ?? 0) > 0) {
          started.complete();
        }
      });
      await started.future.timeout(const Duration(seconds: 15));
      await sub.cancel();

      expect(await handle.pause(), isTrue);
      expect(handle.current.status, DownloadTransportStatus.paused);
      final bytesAtPause = handle.current.transferredBytes ?? 0;
      expect(bytesAtPause, greaterThan(0));
      expect(bytesAtPause, lessThan(payloadSize));

      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(await handle.resume(), isTrue);

      await (handle as CompletingDownloadTransportHandleV2).completion.timeout(
        const Duration(seconds: 30),
      );
      expect(handle.current.status, DownloadTransportStatus.complete);
      final actualBytes = await File(dest).readAsBytes();
      expect(actualBytes.length, payloadSize);
      expect(_sha256Hex(actualBytes), expectedSha256);

      await gateway.removeTracking(handle.taskId);
    });

    test('3. 403 expired URL reports sourceExpired and replaceSource (PATCH) completes byte-for-byte', () async {
      final outDir = Directory(p.join(tempDir.path, 'renew'))
        ..createSync(recursive: true);
      final dest = p.join(outDir.path, 'episode_renew.mp4');

      final handle = await gateway.start(
        DownloadTaskSpecV2(
          taskId: 'aw_v2_dl_10000000000000000000000000000003_g1',
          url: baseUri.resolve('/expired').toString(),
          destinationPath: dest,
          headers: const <String, String>{},
          allowPause: true,
          retries: 0,
          parallelChunks: 2,
          expectedBytes: payloadSize,
        ),
      );

      final completing = handle as CompletingDownloadTransportHandleV2;
      await completing.completion.timeout(const Duration(seconds: 30));
      expect(handle.current.status, DownloadTransportStatus.failed);
      expect(
        handle.current.failureCategory,
        DownloadFailureCategory.sourceExpired,
        reason: 'failureMessage=${handle.current.failureMessage}',
      );

      final renewable = handle as SourceRenewingDownloadTransportHandleV2;
      final renewed = await renewable.replaceSource(
        url: baseUri.resolve('/file').toString(),
        headers: const <String, String>{'X-Renewed': 'yes'},
        expectedBytes: payloadSize,
      );
      expect(renewed, isTrue);
      expect(handle.current.status, DownloadTransportStatus.paused);
      expect(await handle.resume(), isTrue);

      await completing.completion.timeout(const Duration(seconds: 30));
      expect(
        handle.current.status,
        DownloadTransportStatus.complete,
        reason: 'failureCategory=${handle.current.failureCategory} failureMessage=${handle.current.failureMessage}',
      );
      final actualBytes = await File(dest).readAsBytes();
      expect(actualBytes.length, payloadSize);
      expect(_sha256Hex(actualBytes), expectedSha256);

      await gateway.removeTracking(handle.taskId);
    });

    test('4. delete?force=true removes tracking and cleans up downloaded file', () async {
      final outDir = Directory(p.join(tempDir.path, 'delete_force'))
        ..createSync(recursive: true);

      final taskId = await client.createTask(
        url: baseUri.resolve('/slow').toString(),
        path: outDir.path,
        name: 'episode_delete.mp4',
        labels: const <String, String>{
          kGopeedAwTaskIdLabel: 'aw_v2_dl_10000000000000000000000000000004_g1',
        },
        connections: 1,
        skipAutoCategorize: true,
        size: payloadSize,
      );

      await Future<void>.delayed(const Duration(milliseconds: 200));
      await client.deleteTask(taskId, force: true);

      expect(await client.getTask(taskId), isNull);
      final remaining = outDir.listSync().whereType<File>().toList();
      expect(remaining, isEmpty);
    });

    test('5. single-connection (connections: 1) download sends custom Referer/Cookie/User-Agent headers', () async {
      observedHeaders.clear();
      final outDir = Directory(p.join(tempDir.path, 'single_headers'))
        ..createSync(recursive: true);
      final dest = p.join(outDir.path, 'page_0001.bin');

      final handle = await gateway.start(
        DownloadTaskSpecV2(
          taskId: 'aw_v2_dl_10000000000000000000000000000005_g1',
          url: baseUri.resolve('/file').toString(),
          destinationPath: dest,
          headers: const <String, String>{
            'Referer': 'https://animewitcher.example/watch/1',
            'Cookie': 'session=xyz123; cf=ok',
            'User-Agent': 'AnimeWitcherTest/2.0',
          },
          allowPause: true,
          retries: 1,
          parallelChunks: 1,
          expectedBytes: payloadSize,
        ),
      );

      await (handle as CompletingDownloadTransportHandleV2).completion.timeout(
        const Duration(seconds: 30),
      );
      expect(handle.current.status, DownloadTransportStatus.complete);
      expect(_sha256Hex(await File(dest).readAsBytes()), expectedSha256);

      expect(observedHeaders, isNotEmpty);
      expect(
        observedHeaders.any(
          (h) =>
              h['referer'] == 'https://animewitcher.example/watch/1' &&
              h['cookie'] == 'session=xyz123; cf=ok' &&
              h['user-agent'] == 'AnimeWitcherTest/2.0',
        ),
        isTrue,
        reason: 'observedHeaders=$observedHeaders',
      );

      await gateway.removeTracking(handle.taskId);
    });
  });
}
