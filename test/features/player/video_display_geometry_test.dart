import 'package:animewitcher/features/player/data/video_display_geometry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
