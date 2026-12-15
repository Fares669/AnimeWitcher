import 'dart:async';

import 'package:animewitcher/features/player/presentation/player_platform_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const events = EventChannel(
    'com.animewitcher.app.player/episode_orientation',
  );
  for (final platform in [
    TargetPlatform.iOS,
    TargetPlatform.android,
    TargetPlatform.linux,
  ]) {
    testWidgets('phone episode physical rotation on $platform', (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      final service = PlayerPlatformService();
      final requested = <List<dynamic>>[];
      var listens = 0;
      var cancels = 0;
      var expanded = 0;
      late MockStreamHandlerEventSink sensor;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemChrome.setPreferredOrientations') {
          requested.add(List.of(call.arguments as List));
        }
        return null;
      });
      messenger.setMockStreamHandler(
        events,
        MockStreamHandler.inline(
          onListen: (_, sink) {
            sensor = sink;
            listens++;
          },
          onCancel: (_) => cancels++,
        ),
      );
      void sync({bool tablet = false, bool tv = false, bool active = true}) =>
          service.syncEpisodeRotation(
            active: active,
            isTablet: tablet,
            isTv: tv,
            canRotate: () => true,
            onLandscape: () {
              expanded++;
              service.setEpisodePageOrientation(fullscreen: true);
            },
          );
      // No episode policy: standalone player must not start a listener.
      sync();
      service.setEpisodePageOrientation(fullscreen: false);
      sync(tablet: true);
      sync(tv: true);
      sync(active: false);
      await tester.pump();
      expect(listens, 0);
      sync();
      sync();
      await tester.pump();
      if (platform == TargetPlatform.linux) {
        expect((listens, cancels, expanded), (0, 0, 0));
        expect(requested, isEmpty);
        return;
      }
      expect(listens, 1);
      expect(requested.single, contains('DeviceOrientation.portraitUp'));
      // Native posture, not a Flutter window resize or a video dimensions event.
      tester.view.physicalSize = const Size(926, 428);
      addTearDown(tester.view.reset);
      service.updateOrientation(1920, 1080);
      sensor.success(null);
      sensor.success(false);
      await tester.pump();
      expect(expanded, 0);
      sensor.success(true);
      sensor.success(true);
      await tester.pump();
      expect(expanded, 1);
      expect(requested.last, contains('DeviceOrientation.landscapeLeft'));
      sync();
      sensor.success(false);
      sensor.success(false);
      await tester.pump();
      expect(requested.last, contains('DeviceOrientation.portraitUp'));
      expect((listens, cancels, expanded), (1, 0, 1));
      expect(requested, hasLength(3));

      // The reverse direction rotates in place too, without toggling
      // fullscreen again. A new frame must not undo the current posture.
      sensor.success(true);
      await tester.pump();
      service.updateOrientation(720, 1280);
      await tester.pump();
      expect((expanded, requested.length), (1, 4));
      expect(requested.last, contains('DeviceOrientation.landscapeRight'));
      // Minimize while sideways: stay minimized despite duplicate readings,
      // background/foreground or leaving picture-in-picture.
      service.setEpisodePageOrientation(fullscreen: false);
      sync();
      await tester.pump();
      sensor.success(true);
      await tester.pump();
      expect(requested.last, contains('DeviceOrientation.portraitUp'));
      sync(active: false);
      await tester.pump();
      expect(cancels, 1);
      sync();
      await tester.pump();
      sensor.success(true);
      await tester.pump();
      expect((expanded, listens), (1, 2));
      sensor.success(false);
      sensor.success(true);
      await tester.pump();
      expect((expanded, cancels), (2, 1));
      expect(requested.last, contains('DeviceOrientation.landscapeRight'));
      service.setEpisodePageOrientation(fullscreen: false);
      sync();
      await tester.pump();
      expect(listens, 2);
      final done = service.restoreOrientation(isTablet: false, isTv: false);
      sync();
      await tester.pump();
      await done;
      expect((expanded, cancels, listens), (2, 2, 2));
      expect(requested.last, ['DeviceOrientation.portraitUp']);
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(platform));
  }

  testWidgets(
    'delayed episode rotation keeps the latest physical or button intent',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      final service = PlayerPlatformService();
      late MockStreamHandlerEventSink sensor;
      final landscape = Completer<void>();
      final requests = <bool>[];
      var expanded = 0;
      var current = true;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method != 'SystemChrome.setPreferredOrientations') return null;
        final sideways = (call.arguments as List).contains(
          'DeviceOrientation.landscapeLeft',
        );
        requests.add(sideways);
        if (sideways) await landscape.future;
        return null;
      });
      messenger.setMockStreamHandler(
        events,
        MockStreamHandler.inline(
          onListen: (_, sink) {
            sensor = sink;
          },
        ),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      final context = tester.element(find.byType(SizedBox));
      service.setEpisodePageOrientation(fullscreen: false);
      void sync({bool active = true}) => service.syncEpisodeRotation(
        active: active,
        isTablet: false,
        isTv: false,
        canRotate: () => current,
        onLandscape: () {
          expanded++;
          service.setEpisodePageOrientation(fullscreen: true);
        },
      );
      sync();
      await tester.pump();
      sensor.success(false);
      sensor.success(true);
      await tester.pump();
      expect(requests, [false, true]);
      // The platform is still applying landscape when the handset returns
      // upright. Both dimensions and another sensor frame may arrive late.
      sensor.success(false);
      service.updateOrientation(1920, 1080);
      await tester.pump();
      expect(requests, [false, true]);
      landscape.complete();
      await tester.pump();
      expect(requests, [false, true, false]);
      expect(expanded, 1);

      // Rotate manually while upright. Neither a duplicate reading nor the
      // initial posture replay on resume should undo the button.
      service.toggleOrientation(context);
      await tester.pump();
      sensor.success(false);
      sync(active: false);
      await tester.pump();
      sync();
      await tester.pump();
      sensor.success(false);
      await tester.pump();
      expect(requests, [false, true, false, true]);
      current = false;
      sensor.success(true);
      sensor.success(false);
      await tester.pump();
      expect(requests, [false, true, false, true]);
      current = true;
      sensor.success(true);
      await tester.pump();
      service.toggleOrientation(context);
      await tester.pump();
      expect(requests, [false, true, false, true, false]);

      // Still physically sideways, even though the button chose portrait.
      // Minimize must not bounce back into fullscreen on a sensor replay.
      service.setEpisodePageOrientation(fullscreen: false);
      // A stale press from the outgoing controls cannot rotate inline.
      service.toggleOrientation(context);
      sync();
      await tester.pump();
      sensor.success(true);
      await tester.pump();
      expect(expanded, 1);
      sensor.success(false);
      sensor.success(true);
      await tester.pump();
      expect(expanded, 2);
      expect(requests, [false, true, false, true, false, true]);
      await service.restoreOrientation(isTablet: false, isTv: false);
      expect(requests.last, isFalse);
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    'first phone sample does not undo an earlier fullscreen tap',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      final service = PlayerPlatformService();
      late MockStreamHandlerEventSink sensor;
      final requested = <List<dynamic>>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemChrome.setPreferredOrientations') {
          requested.add(List.of(call.arguments as List));
        }
        return null;
      });
      messenger.setMockStreamHandler(
        events,
        MockStreamHandler.inline(
          onListen: (_, sink) {
            sensor = sink;
          },
        ),
      );
      service.setEpisodePageOrientation(fullscreen: false);
      service.syncEpisodeRotation(
        active: true,
        isTablet: false,
        isTv: false,
        canRotate: () => true,
        onLandscape: () => fail('The episode is already expanded'),
      );
      await tester.pump();
      service.setEpisodePageOrientation(fullscreen: true);
      await tester.pump();
      sensor.success(false);
      await tester.pump();
      expect(requested, hasLength(2));
      expect(requested.last, contains('DeviceOrientation.landscapeLeft'));
      sensor.success(true);
      await tester.pump();
      expect(requested, hasLength(2));
      sensor.success(false);
      await tester.pump();
      expect(requested, hasLength(3));
      expect(requested.last, contains('DeviceOrientation.portraitUp'));
      await service.restoreOrientation(isTablet: false, isTv: false);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );
}
