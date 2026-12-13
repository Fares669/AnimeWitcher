import 'package:animewitcher/features/player/presentation/player_platform_service.dart';
import 'package:flutter/services.dart';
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
      expect((expanded, cancels), (1, 1));
      expect(requested.last, contains('DeviceOrientation.landscapeLeft'));
      sync();
      sensor.success(false);
      await tester.pump();
      expect((listens, expanded), (1, 1));
      expect(requested, hasLength(2));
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
      expect(cancels, 2);
      sync();
      await tester.pump();
      sensor.success(true);
      await tester.pump();
      expect((expanded, listens), (1, 3));
      sensor.success(false);
      sensor.success(true);
      await tester.pump();
      expect((expanded, cancels), (2, 3));
      expect(requested.last, contains('DeviceOrientation.landscapeRight'));
      service.setEpisodePageOrientation(fullscreen: false);
      sync();
      await tester.pump();
      expect(listens, 4);
      final done = service.restoreOrientation(isTablet: false, isTv: false);
      sync();
      await tester.pump();
      await done;
      expect((expanded, cancels, listens), (2, 4, 4));
      expect(requested.last, ['DeviceOrientation.portraitUp']);
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(platform));
  }
}
