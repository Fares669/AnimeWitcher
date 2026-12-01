import 'dart:async';
import 'dart:io';
import 'package:animewitcher/core/utils/download_artwork_http.dart';
import 'package:animewitcher/core/services/download_v2/manga_chapter_manifest_v2.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('unsupported artwork prefix returns before body and leaves staging untouched', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final root = await Directory.systemTemp.createTemp('artwork-early-header-');
    final delivered = Completer<void>();
    Socket? socket;
    addTearDown(() async {
      socket?.destroy();
      await server.close(force: true);
      await root.delete(recursive: true);
    });
    server.listen((request) async {
      request.response
        ..statusCode = HttpStatus.ok
        ..contentLength = 9 * 1024 * 1024;
      socket = await request.response.detachSocket();
      socket!.add(List<int>.filled(64, 65)); // Unsupported response bytes.
      await socket!.flush();
      delivered.complete();
      // The response intentionally never produces the remaining bytes.
    });
    final target = File('${root.path}/untouched');
    final result = downloadArtworkResponseToStage(
      Uri.parse('http://127.0.0.1:${server.port}/unsupported'),
      target,
      maxBytes: 10 * 1024 * 1024,
      timeout: const Duration(seconds: 10),
      allowed: () => true,
      acceptsHeader: isMangaPageImageHeaderV2,
    );
    await delivered.future.timeout(const Duration(seconds: 3));
    expect(await result.timeout(const Duration(seconds: 3)), isFalse);
    expect(await target.exists(), isFalse);
  });

  test('timed out streaming releases staging before a fallback write', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final directory = await Directory.systemTemp.createTemp('artwork-http-timeout-');
    final release = Completer<void>();
    final finished = Completer<void>();
    addTearDown(() async {
      if (!release.isCompleted) release.complete();
      await server.close(force: true);
      await directory.delete(recursive: true);
    });
    server.listen((request) async {
      try {
        request.response
          ..bufferOutput = false
          ..add(List<int>.filled(520 * 1024, 1));
        await request.response.flush();
        await release.future;
        request.response.add([4, 5, 6]);
        await request.response.close();
      } catch (_) {
        // Changing sources closes an expired response.
      } finally {
        finished.complete();
      }
    });
    final stage = File('${directory.path}/pending');
    final pending = downloadArtworkResponseToStage(
      Uri.parse('http://127.0.0.1:${server.port}/fixture'),
      stage,
      maxBytes: 1024 * 1024,
      timeout: const Duration(seconds: 1),
      allowed: () => true,
    );
    // A real block is already written while the response is indefinitely
    // parked. Timeout must retire the writer, not only ignore its final value.
    for (var i = 0; i < 80 && !await stage.exists(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 8));
    }
    expect(await stage.exists(), isTrue);
    expect(await pending.timeout(const Duration(seconds: 5)), isFalse);
    await stage.writeAsBytes([9, 8, 7], flush: true);
    release.complete();
    await finished.future.timeout(const Duration(seconds: 5));
    expect(await stage.readAsBytes(), [9, 8, 7]);
  });
}
