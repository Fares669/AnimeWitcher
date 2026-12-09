import 'dart:ui' as ui;

import 'package:animewitcher/features/settings/presentation/account_crop_raster.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';

ui.Picture _picture() {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(const ui.Color(0xff2266ae), ui.BlendMode.src);
  return recorder.endRecording();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0078_BASELINE');

  test(
    'failed native crop raster still releases its recorded picture',
    () async {
      final picture = _picture();
      // Force the pinned native Picture failure path without depending on an
      // out-of-memory condition on the tester machine.
      await expectLater(
        rasterizeAccountCropPicture(picture, 0, 8),
        throwsA(isA<Exception>()),
      );
      final disposed = picture.debugDisposed;
      expect(disposed, !baseline);
      debugPrint('ARTWORK_0078_FAILED_OWNER ${disposed ? 0 : 1}');
      if (!disposed) picture.dispose();
    },
  );

  test(
    'the returned crop still owns its original exact native pixels',
    () async {
      final picture = _picture();
      final frame = await rasterizeAccountCropPicture(picture, 8, 8);
      expect(picture.debugDisposed, isTrue);
      try {
        final rgba = (await frame.toByteData())!;
        expect(rgba.lengthInBytes, 8 * 8 * 4);
        for (var i = 0; i < rgba.lengthInBytes; i += 4) {
          expect(rgba.getUint32(i), 0x2266aeff);
        }
      } finally {
        frame.dispose();
      }
    },
  );
}
