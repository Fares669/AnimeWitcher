import 'package:animewitcher/features/player/data/anime4k_color_signal.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('BGRA8 route accepts verified opaque eight-bit samples only', () {
    expect(anime4kCanRestoreOnBgra8(pixelFormat: 'yuv420p'), isTrue);
    expect(
      anime4kCanRestoreOnBgra8(
        pixelFormat: 'videotoolbox',
        hwPixelFormat: 'NV12',
        alpha: 'no',
      ),
      isTrue,
    );
    for (final name in [
      'p010le',
      'p016le',
      'yuv420p10le',
      'x2rgb10le',
      'gbrpf32le',
      'videotoolbox',
      'unknown',
      '',
    ]) {
      expect(
        anime4kCanRestoreOnBgra8(pixelFormat: name),
        isFalse,
        reason: name,
      );
    }
    expect(
      anime4kCanRestoreOnBgra8(pixelFormat: 'nv12', hwPixelFormat: 'p010le'),
      isFalse,
    );
    expect(
      anime4kCanRestoreOnBgra8(pixelFormat: 'rgb24', alpha: 'premul'),
      isFalse,
    );
  });
}
