import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('settings expose Anime4K on Android and iOS', () {
    final source = File(
      'lib/features/settings/presentation/settings_screen.dart',
    ).readAsStringSync();

    expect(source, contains('Platform.isAndroid'));
    expect(source, contains('Platform.isIOS'));
  });

  test('Android player explicitly uses mpv GPU output for Anime4K', () {
    final source = File('lib/features/player/presentation/player_screen.dart')
        .readAsStringSync();

    expect(source, contains("'player_anime4k_enabled'"));
    expect(source, contains("'player_anime4k_mode'"));
    expect(source, contains("Platform.isAndroid ? 'gpu' : 'libmpv'"));
  });

  test('player verifies a real mpv GPU renderer before applying shaders', () {
    final source = File(
      'lib/features/player/presentation/player_controller_base.dart',
    ).readAsStringSync();

    expect(source, contains("getProperty('current-vo')"));
    expect(source, contains("getProperty('gpu-dumb-mode')"));
    expect(source, contains('anime4kGpuRendererSupportsShaders'));
    expect(source, contains("getProperty('glsl-shaders')"));
  });

  test('player checks gpu-dumb-mode only after asking mpv to load shaders', () {
    final source = File(
      'lib/features/player/presentation/player_controller_base.dart',
    ).readAsStringSync();

    // Apple routing deliberately materializes a guarded GLSL value so Metal
    // and mpv shaders can never process the same frame. Keep this wiring test
    // focused on the behavioral invariant: when the mpv route is selected,
    // the resolved pipeline is assigned, submitted to mpv, and only then is
    // gpu-dumb-mode inspected to verify that mpv accepted real GPU shaders.
    final resolve = source.indexOf('final glslValue =');
    expect(resolve, greaterThanOrEqualTo(0));
    final apply = source.indexOf(
      "setProperty('glsl-shaders', glslValue)",
      resolve,
    );
    expect(apply, greaterThan(resolve));
    final readback = source.indexOf("getProperty('glsl-shaders')", apply);
    expect(readback, greaterThan(apply));
    final dumbMode = source.indexOf("getProperty('gpu-dumb-mode')", readback);
    expect(dumbMode, greaterThan(readback));
  });

  test(
    'sample preview delegates the installed chain to the shared renderer',
    () {
      final source = File(
        'lib/features/player/presentation/widgets/anime4k_sample_preview.dart',
      ).readAsStringSync();

      expect(source, contains('upscalingPreviewRendererProvider'));
      expect(source, contains('installedAnime4kPipeline: installed'));
      expect(source, isNot(contains('Player(')));
    },
  );

  test('offscreen preview requires a proven shader frame for readback', () {
    final source = File('lib/features/player/data/upscaling_preview_mpv.dart')
        .readAsStringSync();

    final apply = source.indexOf("'glsl-shaders': shaders");
    final verify = source.indexOf('if (renderedReadyFrame && proven())');
    final readback = source.indexOf('egl.pixels(width, height, arena)', verify);
    expect(apply, greaterThanOrEqualTo(0));
    expect(verify, greaterThan(apply));
    expect(readback, greaterThan(verify));
  });
}
