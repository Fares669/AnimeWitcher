import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'Apple media_kit render disables redundant mpv target-time blocking',
    () {
      final pacingPatch = File('scripts/anime4k_mpv_pacing_patch.rb');
      expect(
        pacingPatch.existsSync(),
        isTrue,
        reason: 'Apple rendering needs an explicit non-blocking mpv pacing patch before Anime4K Metal work.',
      );
      if (!pacingPatch.existsSync()) return;

      final source = pacingPatch.readAsStringSync();
      expect(source, contains('MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME'));
      expect(source, contains('anime4kBlockForTargetTime: CInt = 0'));
      expect(source, contains('AnimeWitcherNonBlockingMPVRender'));

      for (final podfilePath in <String>['ios/Podfile', 'macos/Podfile']) {
        final podfile = File(podfilePath).readAsStringSync();
        expect(
          podfile,
          contains("require_relative '../scripts/anime4k_mpv_pacing_patch'"),
          reason: '$podfilePath must load the Apple mpv pacing integration.',
        );
        expect(
          podfile,
          contains('patch_anime4k_mpv_render_pacing('),
          reason:
              '$podfilePath must patch media_kit before CocoaPods compiles it.',
        );
        expect(podfile, contains('patch_anime4k_paused_redraw('));
        expect(
          podfile.indexOf('patch_anime4k_paused_redraw('),
          greaterThan(podfile.indexOf('patch_anime4k_mpv_render_pacing(')),
          reason:
              'Paused redraw must compose after the original render pacing.',
        );
      }
    },
  );

  test('Apple patches compose with the generated media_kit render source', () {
    if (Platform.isWindows) return;

    final result = Process.runSync('ruby', const <String>[
      'scripts/test_anime4k_paused_redraw_patch.rb',
    ]);

    expect(
      result.exitCode,
      0,
      reason:
          'Ruby render patch integration contract failed:\n'
          '${result.stdout}\n${result.stderr}',
    );
  });
}
