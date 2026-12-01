import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

final class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;

  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

Future<void> _waitFor(FutureOr<bool> Function() ready) async {
  for (var i = 0; i < 600; i++) {
    if (await ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 8));
  }
  fail('Cache work did not finish in the controlled window.');
}

Future<Uint8List> _poster() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(const ui.Color(0xff3995ab), ui.BlendMode.src);
  final picture = recorder.endRecording();
  final frame = picture.toImageSync(40, 55);
  picture.dispose();
  try {
    return Uint8List.sublistView(
      (await frame.toByteData(format: ui.ImageByteFormat.png))!,
    );
  } finally {
    frame.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('constrained poster warming keeps visible cold and disk-hit paths independent', () async {
    const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0090_BASELINE');
    final directory = await Directory.systemTemp.createTemp(
      'poster_warm_low_ram_',
    );
    final oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    final png = await _poster();
    final waiting = List.generate(6, (_) => Completer<void>());
    final startedWarm = <int>[];
    final visibleRequests = <String>[];
    var activeWarm = 0;
    var peakWarm = 0;
    const host = 'https://unused.invalid';
    final prefetch = [
      for (var i = 0; i < waiting.length; i++) '$host/warm-$i.png',
    ];
    await http.runWithClient(
      () async => posterCacheManager.getFileFromCache('setup'),
      () => MockClient((request) async {
        final path = request.url.path;
        if (path.startsWith('/warm-')) {
          final id = int.parse(path.substring(6, 7));
          startedWarm.add(id);
          activeWarm++;
          if (activeWarm > peakWarm) peakWarm = activeWarm;
          await waiting[id].future;
          activeWarm--;
        } else {
          visibleRequests.add(path);
        }
        return http.Response.bytes(
          png,
          200,
          headers: const {
            'content-type': 'image/png',
            'cache-control': 'max-age=3600',
          },
        );
      }),
    );
    try {
      configureArtworkMemoryClass(lowRamAndroid: true);
      const firstVisibleCold = '$host/visible-cold.png';
      const firstVisibleWarm = '$host/visible-warm.png';
      await posterCacheManager.putFile(
        firstVisibleWarm,
        png,
        fileExtension: 'png',
      );
      warmPosters(prefetch);
      await _waitFor(() => startedWarm.length >= (baseline ? 3 : 1));
      final frozen = List<int>.of(startedWarm);
      Future<void> checkVisible(String url) async {
        final file = await posterCacheManager
            .getSingleFile(url)
            .timeout(const Duration(seconds: 4));
        final bytes = await file.readAsBytes();
        expect(bytes, png);
        final codec = await ui.instantiateImageCodec(bytes);
        final frame = await codec.getNextFrame();
        try {
          expect((frame.image.width, frame.image.height), (40, 55));
          final rgba = (await frame.image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          expect(Uint8List.sublistView(rgba, 0, 4), [0x39, 0x95, 0xab, 0xff]);
        } finally {
          frame.image.dispose();
          codec.dispose();
        }
      }

      // Neither a visible cold request nor a disk hit waits for speculative
      // requests, all of which remain blocked until both visible frames resolve.
      await Future.wait([
        checkVisible(firstVisibleCold),
        checkVisible(firstVisibleWarm),
      ]);
      expect(startedWarm, frozen);
      // Cache lookups for the first group can finish in any order even
      // though the application queues them FIFO.
      expect(frozen.toSet(), {for (var i = 0; i < (baseline ? 3 : 1); i++) i});
      expect(visibleRequests, ['/visible-cold.png']);
      for (var i = 0; i < waiting.length; i++) {
        await _waitFor(() => startedWarm.contains(i));
        waiting[i].complete();
        await _waitFor(
          () async =>
              await posterCacheManager.getFileFromCache(prefetch[i]) != null,
        );
      }
      debugPrint('ARTWORK_0090_WARM_PEAK $peakWarm visible_before_release=2');
      expect(peakWarm, baseline ? 3 : 1);
      if (baseline) {
        expect(startedWarm.toSet(), {
          for (var i = 0; i < waiting.length; i++) i,
        });
      } else {
        expect(startedWarm, List<int>.generate(waiting.length, (i) => i));
      }
    } finally {
      for (final held in waiting) {
        if (!held.isCompleted) held.complete();
      }
      configureArtworkMemoryClass(lowRamAndroid: false);
      await posterCacheManager.dispose();
      PathProviderPlatform.instance = oldPaths;
      await directory.delete(recursive: true);
    }
  });
}
