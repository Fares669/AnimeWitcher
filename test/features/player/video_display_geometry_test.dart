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

    expect(fit(1280, 720, 2556, 1179), (2096, 1179));
    expect(fit(1280, 720, 2556, 1179, cover: true), (2556, 1438));
    expect(fit(1920, 1080, 1179, 2556), (1179, 663));
    expect(fit(641, 481, 641, 481), (641, 481));
    expect(fit(3840, 2160, 1920, 1080), (1920, 1080));
    expect(fit(1920, 1080, 0, 0), isNull);
    expect(fit(0, 0, 1920, 1080), isNull);
    expect(fit(3000, 2, 1920, 1080, cover: true), isNull);
  });
}
