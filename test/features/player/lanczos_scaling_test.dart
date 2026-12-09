import 'package:animewitcher/features/player/data/anime4k_lanczos_assets.dart';
import 'package:animewitcher/features/player/data/anime4k_shader_library.dart';
import 'package:animewitcher/features/player/data/preview_lanczos.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:media_kit/lanczos_scaling.dart';

void main() {
  test('reference luma and chroma Lanczos options are verifiable', () {
    for (final k in ['scale', 'dscale', 'cscale']) {
      expect(mpvLanczos3Options[k], 'lanczos');
      expect(mpvLanczos3Options['$k-radius'], '3');
    }
    expect(mpvLanczos3Options['scale-antiring'], '0.7');
    expect(mpvLanczos3Options['cscale-antiring'], '0.7');
    expect(mpvLanczos3Options['dscale-antiring'], '0');
    expect(mpvLanczos3Options['correct-downscaling'], 'yes');
    expect(mpvScalingOptionMatches('0.7', '0.700000'), isTrue);
    expect(mpvScalingOptionMatches('3', '2'), isFalse);
    expect(mpvScalingOptionMatches('lanczos', 'bilinear'), isFalse);
    expect(mpvSoftwareLanczosOptions.values.toSet(), {'lanczos'});
  });

  test('only live iOS chroma bypasses the broken mpv 0.36 plane pass', () {
    final otherPlayback = mpvPlaybackScalingOptions(legacyIosChroma: false);
    final iosPlayback = mpvPlaybackScalingOptions(legacyIosChroma: true);
    expect(otherPlayback, {
      ...mpvLanczos3Options,
      ...mpvSoftwareLanczosOptions,
    });
    expect(iosPlayback, {...otherPlayback, 'cscale': 'bilinear'});
    expect(iosPlayback['scale'], 'lanczos');
    expect(iosPlayback['dscale'], 'lanczos');
    expect(iosPlayback['dscale-antiring'], '0');
    expect(iosPlayback['scale-antiring'], '0.7');
    expect(iosPlayback['zimg-scaler-chroma'], 'lanczos');
    // Software-decoded previews do not use the affected VideoToolbox mapper.
    expect(mpvLanczos3Options['cscale'], 'lanczos');
  });

  test('identity bypass, constants, anti-aliasing and edge bounds', () {
    final flat = img.Image(width: 31, height: 7, numChannels: 3);
    img.fill(flat, color: img.ColorRgb8(32, 127, 220));
    expect(identical(previewLanczos3(flat, 31, 7), flat), isTrue);
    for (final (w, h) in [(45, 3), (3, 17), (62, 14)]) {
      for (final p in previewLanczos3(flat, w, h)) {
        expect([p.r, p.g, p.b], [32, 127, 220]);
      }
    }
    final input = img.Image(width: 96, height: 2, numChannels: 3);
    for (final p in input) {
      final v = p.x.isEven ? 0 : 255;
      p.setRgb(v, v, v);
    }
    final small = previewLanczos3(input, 12, 2);
    for (var x = 2; x < 10; ++x) {
      expect(small.getPixel(x, 0).r, closeTo(127.5, 1));
    }
  });

  test('only verified geometric files are substituted; IO failure omits them not CNN', () async {
    const sha =
        '9141668ced0b26512253e6396e805820716f35b57c92950d9da489f8b96a7ba4';
    expect(
      autoPreLanczosAsset('Anime4K_AutoDownscalePre_x2.glsl', sha),
      endsWith('AutoPre-x2.glsl'),
    );
    expect(
      autoPreLanczosAsset('Anime4K_AutoDownscalePre_x2.glsl', 'custom'),
      isNull,
    );
    expect(autoPreLanczosAsset('Anime4K_Restore_CNN_M.glsl', sha), isNull);
    const p = Anime4kPipeline(
      value: 'original',
      files: ['A', 'B', 'C', 'D'],
      missing: [],
      sourcePaths: ['/folder/x2', '/cnn', '/folder/x4', '/after'],
      mpvPathOverrides: {'/folder/x2': 'x2', '/folder/x4': 'x4'},
    );
    final paths = await p.pathsForMpv(
      materialize: (s) async =>
          s == 'x2' ? '/private/geo2' : throw StateError('unavailable'),
    );
    expect(paths, ['/private/geo2', '/cnn', '/after']);
    expect(p.sourcePaths, ['/folder/x2', '/cnn', '/folder/x4', '/after']);
    expect(p.value, 'original');
  });
}
