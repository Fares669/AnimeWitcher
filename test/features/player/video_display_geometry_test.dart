import 'dart:ui' as ui;

import 'package:animewitcher/features/player/data/video_display_geometry.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' show VideoParams;

void main() {
  test(
    'late color/decoder metadata keeps the scheduled display geometry',
    () async {
      const initial = VideoParams(dw: 1920, dh: 1080, rotate: 0);
      const tagged = VideoParams(
        dw: 1920,
        dh: 1080,
        rotate: 0,
        hwPixelformat: 'nv12',
        colormatrix: 'bt.709',
        colorlevels: 'limited',
        gamma: 'bt.1886',
      );
      const rotated = VideoParams(dw: 1920, dh: 1080, rotate: 90);
      const newRendition = VideoParams(dw: 1280, dh: 720, rotate: 90);

      expect(initial, isNot(tagged)); // The old after-await check rejects this.
      final scheduled = videoDisplayGeometry(initial);
      expect(videoDisplayGeometry(tagged), scheduled);
      expect(
        await Stream.fromIterable([initial, tagged, rotated, newRendition])
            .map(videoDisplayGeometry)
            .distinct()
            .toList(),
        [
          scheduled,
          (width: 1920, height: 1080, rotation: 90),
          (width: 1280, height: 720, rotation: 90),
        ],
      );
    },
  );

  test('only iOS adopts the linear texture sampler', () {
    for (final platform in TargetPlatform.values) {
      expect(
        videoTextureFilterQuality(platform),
        platform == TargetPlatform.iOS
            ? ui.FilterQuality.low
            : ui.FilterQuality.none,
      );
    }
  });

  testWidgets(
    'texture sampling leaves the aligned grid and smooths a rescale',
    (tester) async {
      // A software paint witness for sampling, not an Apple texture/GPU test.
      await tester.runAsync(() async {
        const n = 8;
        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder);
        final paint = ui.Paint()..isAntiAlias = false;
        for (var y = 0; y < n; y++) {
          for (var x = 0; x < n; x++) {
            paint.color = x == y
                ? const ui.Color(0xff2d2d2d)
                : const ui.Color(0xffebebeb);
            canvas.drawRect(
              ui.Rect.fromLTWH(x.toDouble(), y.toDouble(), 1, 1),
              paint,
            );
          }
        }
        final picture = recorder.endRecording();
        final source = await picture.toImage(n, n);
        picture.dispose();

        Future<List<int>> sample(int size, ui.FilterQuality quality) async {
          final rec = ui.PictureRecorder();
          ui.Canvas(rec).drawImageRect(
            source,
            ui.Rect.fromLTWH(0, 0, n.toDouble(), n.toDouble()),
            ui.Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble()),
            ui.Paint()
              ..isAntiAlias = false
              ..filterQuality = quality,
          );
          final pic = rec.endRecording();
          final image = await pic.toImage(size, size);
          pic.dispose();
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          image.dispose();
          return [for (var i = 0; i < size * size; i++) data.getUint8(i * 4)];
        }

        final filter = videoTextureFilterQuality(TargetPlatform.iOS);
        final original = await sample(n, ui.FilterQuality.none);
        expect(await sample(n, filter), original);
        final nearest = await sample(n ~/ 2, ui.FilterQuality.none);
        final linear = await sample(n ~/ 2, filter);
        // Four samples in a 2x2 diagonal cell: 45, 235, 235, 45.
        // The closest-pixel path preserves the unsupported dark step instead.
        for (final i in [0, 5, 10, 15]) {
          expect(nearest[i], 45);
          expect(linear[i], closeTo(140, 1));
        }
        expect(linear[3], 235); // unmodified flat area
        source.dispose();
      });
    },
  );
  test('physical contain excludes bars; cover keeps source aspect', () {
    (int, int)? fit(int w, int h, int vw, int vh, {bool cover = false}) {
      final result = fittedVideoPixels(
        videoWidth: w,
        videoHeight: h,
        viewportWidth: vw,
        viewportHeight: vh,
        cover: cover,
      );
      return result == null ? null : (result.width, result.height);
    }

    expect(fit(854, 480, 1179, 2556), (1179, 663));
    expect(fit(1280, 720, 2048, 2732), (2048, 1152));
    expect(fit(1280, 720, 2556, 1179), (2096, 1179));
    expect(fit(1280, 720, 2556, 1179, cover: true), (2556, 1438));
    expect(fit(1920, 1080, 1179, 2556), (1179, 663));
    expect(fit(641, 481, 641, 481), (641, 481));
    expect(fit(3840, 2160, 1920, 1080), (1920, 1080));
    expect(fit(1920, 1080, 0, 0), isNull);
    expect(fit(0, 0, 1920, 1080), isNull);
    expect(fit(3000, 2, 1920, 1080, cover: true), isNull);
  });

  test('late metadata, viewport change, rendition switch and unsupported spatial transforms', () {
    ({VideoPixels source, VideoPixels output})? grid(
      int? w,
      int? h,
      int? dw,
      int? dh,
      int? rotate,
      int? vw,
      int? vh,
    ) => decodedGridToDisplay(
      width: w,
      height: h,
      displayWidth: dw,
      displayHeight: dh,
      rotation: rotate,
      viewport: vw == null || vh == null
          ? null
          : (width: vw, height: vh, cover: false),
    );
    final output = (width: 1920, height: 1080);
    expect(grid(null, null, null, null, null, 1920, 1080), isNull);
    expect(grid(1280, 720, null, null, 0, 1920, 1080), isNull);
    expect(grid(1280, 720, 1280, 720, 0, null, null), isNull);
    expect(grid(1280, 720, 1280, 720, 0, 1920, 1080), (
      source: (width: 1280, height: 720),
      output: output,
    ));
    // ABR switch, unchanged widget: compare on the new decoded grid.
    expect(grid(1920, 1080, 1920, 1080, 0, 1920, 1080), (
      source: output,
      output: output,
    ));
    expect(grid(3840, 2160, 3840, 2160, 0, 1920, 1080), (
      source: (width: 3840, height: 2160),
      output: output,
    ));
    expect(grid(640, 360, 640, 360, 0, 1920, 1080)?.output, output); // >2x
    expect(grid(1920, 1080, 1920, 1080, 0, 1280, 800)?.output, (
      width: 1280,
      height: 720,
    ));
    expect(grid(720, 576, 1024, 576, 0, 1920, 1080), isNull);
    expect(grid(720, 1280, 720, 1280, 90, 1920, 1080), isNull);
  });
}
