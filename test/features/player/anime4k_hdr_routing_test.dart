import 'dart:io';

import 'package:animewitcher/features/player/data/anime4k_color_signal.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Anime4K Apple HDR safety gate', () {
    test('color classifier distinguishes SDR, HDR, and unknown transfers', () {
      for (final transfer in <String>[
        'bt.1886',
        'srgb',
        'gamma2.2',
        'gamma2.4',
      ]) {
        expect(
          classifyAnime4kColorSignal(transfer: transfer),
          Anime4kColorSignal.sdr,
          reason: transfer,
        );
      }

      for (final transfer in <String>[
        'pq',
        'hlg',
        'st2084',
        'std-b67',
        'scrgb',
      ]) {
        expect(
          classifyAnime4kColorSignal(transfer: transfer),
          Anime4kColorSignal.hdr,
          reason: transfer,
        );
      }

      expect(
        classifyAnime4kColorSignal(colorSystem: 'scrgb'),
        Anime4kColorSignal.hdr,
      );
      expect(
        classifyAnime4kColorSignal(transfer: null, colorSystem: 'bt.2020-ncl'),
        Anime4kColorSignal.unknown,
      );
      expect(
        classifyAnime4kColorSignal(transfer: 'log', colorSystem: 'bt.709'),
        Anime4kColorSignal.unknown,
      );
    });

    test('Apple wrapper reads color metadata before base Metal configure', () {
      final controller = File(
        'lib/features/player/presentation/player_controller.dart',
      ).readAsStringSync();

      final readinessWait = controller.indexOf('waitForAnime4kColorSignal');
      final probe = controller.indexOf('read: () => probeAnime4kColorSignal');
      final nativePropertyRead = controller.indexOf(
        'platform.getProperty(name)',
      );
      final colorRead = controller.indexOf('await _readAnime4kColorSignal');
      final nonSdrGuard = controller.indexOf(
        'colorSignal != Anime4kColorSignal.sdr',
      );
      final baseApply = controller.indexOf('await super.applyAnime4kShaders()');

      expect(readinessWait, greaterThanOrEqualTo(0));
      expect(probe, greaterThan(readinessWait));
      expect(nativePropertyRead, greaterThan(probe));
      expect(colorRead, greaterThan(nativePropertyRead));
      expect(nonSdrGuard, greaterThan(colorRead));
      expect(baseApply, greaterThan(nonSdrGuard));
    });

    test('saved Anime4K waits for settings and native playback readiness', () {
      final controller = File(
        'lib/features/player/presentation/player_controller.dart',
      ).readAsStringSync();

      final settingsWait = controller.indexOf('playerSettingsProvider.future');
      final playbackWait = controller.indexOf(
        '_waitForAnime4kPlaybackReadiness',
      );
      final rendererRead = controller.indexOf("getProperty('current-vo')");
      final widthRead = controller.indexOf("getProperty('width')");
      final heightRead = controller.indexOf("getProperty('height')");
      final sessionGuard = controller.indexOf('sourceSessionId');
      final baseApply = controller.indexOf('await super.applyAnime4kShaders()');

      expect(
        settingsWait,
        greaterThanOrEqualTo(0),
        reason:
            'Initial episode open must await the persisted settings instead of '
            'treating AsyncLoading as Anime4K disabled.',
      );
      expect(
        playbackWait,
        greaterThanOrEqualTo(0),
        reason:
            'Initial episode open must wait for mpv renderer/video readiness '
            'instead of permanently giving up on the first startup race.',
      );
      expect(rendererRead, greaterThanOrEqualTo(0));
      expect(widthRead, greaterThanOrEqualTo(0));
      expect(heightRead, greaterThanOrEqualTo(0));
      expect(sessionGuard, greaterThanOrEqualTo(0));
      expect(baseApply, greaterThanOrEqualTo(0));
      expect(settingsWait, lessThan(baseApply));
      expect(playbackWait, lessThan(baseApply));
    });

    test('HDR and unresolved metadata fail closed through exact mpv fallback', () {
      final controller = File(
        'lib/features/player/presentation/player_controller.dart',
      ).readAsStringSync();
      final colorPolicy = File(
        'lib/features/player/data/anime4k_color_signal.dart',
      ).readAsStringSync();

      expect(controller, contains('waitForAnime4kColorSignal'));
      expect(controller, contains('colorSignal != Anime4kColorSignal.sdr'));
      expect(controller, contains('_applyResolvedMpvFallback('));
      expect(controller, contains('platform: platform,'));
      expect(controller, contains('settings: settings,'));
      expect(controller, contains('final mpvValue = await pipeline.valueForMpv()'));
      expect(controller, contains("setProperty('glsl-shaders', mpvValue)"));
      expect(controller, contains("getProperty('glsl-shaders')"));
      expect(controller, contains("getProperty('current-vo')"));
      expect(controller, contains("getProperty('gpu-dumb-mode')"));
      expect(colorPolicy, contains('return Anime4kColorSignal.unknown'));
    });

    test('HDR fallback disables native Metal using the real player handle', () {
      final controller = File(
        'lib/features/player/presentation/player_controller.dart',
      ).readAsStringSync();

      expect(controller, contains('final handle = await nativePlatform.handle'));
      expect(controller, contains('metalBridge.disable(handle: handle)'));
    });
  });

  group('Anime4K color metadata readiness', () {
    test('waits through transient unknown metadata until SDR is ready', () async {
      var reads = 0;
      final result = await waitForAnime4kColorSignal(
        maxAttempts: 5,
        retryDelay: Duration.zero,
        read: () async {
          reads++;
          return reads < 3
              ? Anime4kColorSignal.unknown
              : Anime4kColorSignal.sdr;
        },
      );

      expect(result, Anime4kColorSignal.sdr);
      expect(reads, 3);
    });

    test('returns HDR as soon as metadata becomes known', () async {
      var reads = 0;
      final result = await waitForAnime4kColorSignal(
        maxAttempts: 5,
        retryDelay: Duration.zero,
        read: () async {
          reads++;
          return reads == 1
              ? Anime4kColorSignal.unknown
              : Anime4kColorSignal.hdr;
        },
      );

      expect(result, Anime4kColorSignal.hdr);
      expect(reads, 2);
    });

    test('fails closed after bounded retries when metadata stays unknown', () async {
      var reads = 0;
      final result = await waitForAnime4kColorSignal(
        maxAttempts: 3,
        retryDelay: Duration.zero,
        read: () async {
          reads++;
          return Anime4kColorSignal.unknown;
        },
      );

      expect(result, Anime4kColorSignal.unknown);
      expect(reads, 3);
    });

    test('cancellation fails closed without another metadata read', () async {
      var reads = 0;
      final result = await waitForAnime4kColorSignal(
        maxAttempts: 5,
        retryDelay: Duration.zero,
        isCancelled: () => reads >= 1,
        read: () async {
          reads++;
          return Anime4kColorSignal.unknown;
        },
      );

      expect(result, Anime4kColorSignal.unknown);
      expect(reads, 1);
    });
  });
  test(
    'HDR transfer skips the color matrix property but scRGB still wins',
    () async {
      for (final (transfer, matrix, expected, reads) in [
        ('SMPTE_ST_2084', 'bt2020', Anime4kColorSignal.hdr, 1),
        ('sRGB', 'scRGB', Anime4kColorSignal.hdr, 2),
        ('BT.1886', 'bt709', Anime4kColorSignal.sdr, 2),
        ('auto', null, Anime4kColorSignal.unknown, 2),
      ]) {
        final properties = <String>[];
        final result = await probeAnime4kColorSignal((name) async {
          properties.add(name);
          return name.endsWith('/gamma') ? transfer : matrix;
        });
        expect(result, expected);
        expect(properties, [
          'video-params/gamma',
          if (reads == 2) 'video-params/colormatrix',
        ]);
      }
    },
  );
}
