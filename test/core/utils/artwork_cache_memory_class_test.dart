import 'dart:ui' as ui;

import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('low-memory budget retains recent actual decoded surfaces', () async {
    const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0074_BASELINE');
    final cache = PaintingBinding.instance.imageCache;
    final oldSize = cache.maximumSize;
    final oldBytes = cache.maximumSizeBytes;
    final oldQuality = highQualityArtwork.value;
    cache
      ..clear()
      ..clearLiveImages();
    addTearDown(() {
      configureArtworkMemoryClass(lowRamAndroid: false);
      highQualityArtwork.value = oldQuality;
      cache
        ..clear()
        ..clearLiveImages()
        ..maximumSize = oldSize
        ..maximumSizeBytes = oldBytes;
    });
    configureArtworkMemoryClass(lowRamAndroid: true);
    applyArtworkQuality(true);
    expect(highQualityArtwork.value, isTrue);
    var created = 0;
    ImageStreamCompleter paint(int seed) {
      created++;
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder)
          .drawColor(ui.Color(0xff294400 + seed), ui.BlendMode.src);
      final picture = recorder.endRecording();
      final image = picture.toImageSync(720, 720);
      picture.dispose();
      return OneFrameImageStreamCompleter(
        SynchronousFuture(ImageInfo(image: image)),
      );
    }

    const unique = 78;
    for (var i = 0; i < unique; i++) {
      cache.putIfAbsent(i, () => paint(i));
    }
    final whileIdle = cache.currentSizeBytes;
    expect(whileIdle, (baseline ? 78 : 48) * 720 * 720 * 4);
    for (var revisit = 0; revisit < 3; revisit++) {
      for (var i = unique - 20; i < unique; i++) {
        cache.putIfAbsent(i, () => paint(i));
      }
    }
    expect(created, unique, reason: 'return through the recent working set');
    expect(cache.currentSizeBytes, whileIdle);
    debugPrint('ARTWORK_0074_SURFACE_BYTES $whileIdle');
  });
}
