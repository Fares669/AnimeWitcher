import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/player_gesture_handler.dart';
import 'package:animewitcher/features/player/presentation/player_platform_service.dart';
import 'package:animewitcher/features/player/presentation/widgets/animewitcher_player_controls.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_volume_controller/flutter_volume_controller.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:video_view/video_view.dart' as vv;

const _bridge = MethodChannel('VideoViewPlugin');
const _event = MethodChannel('VideoViewPlugin/91');

class _OfflinePlayer extends mk.PlatformPlayer {
  _OfflinePlayer() : super(configuration: const mk.PlayerConfiguration());

  @override
  Future<void> open(mk.Playable playable, {bool play = true}) async {
    state = state.copyWith(playing: play, duration: const Duration(minutes: 2));
  }

  void confirmPlayback() {
    state = state.copyWith(position: const Duration(seconds: 1));
    positionController.add(state.position);
  }

  @override
  Future<void> pause() async => state = state.copyWith(playing: false);

  @override
  Future<void> setVolume(double volume) async {
    state = state.copyWith(volume: volume);
  }

  @override
  Future<void> setSubtitleTrack(mk.SubtitleTrack track) async {}
}

class _Settings extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings();
}

class _History extends Fake implements HistoryRepository {
  @override
  int getPosition(String url) => 0;
}

void main() {
  testWidgets(
    'right-side volume swipe keeps device gain working while the native player creates',
    (tester) async {
      const source = 'https://video.test/local-fixture.mp4';
      final creation = Completer<Map<String, int>>();
      final calls = <MethodCall>[];
      final deviceWrites = <double>[];
      var deviceVolume = 0.4;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_bridge, (call) async {
        calls.add(call);
        return call.method == 'create' ? creation.future : null;
      });
      messenger.setMockMethodCallHandler(_event, (_) async => null);
      messenger.setMockMethodCallHandler(
        FlutterVolumeController.methodChannel,
        (call) async {
          if (call.method == 'getVolume') return deviceVolume.toString();
          if (call.method == 'setVolume') {
            deviceVolume = (call.arguments['volume'] as num).toDouble();
            deviceWrites.add(deviceVolume);
          }
          return null;
        },
      );
      for (final channel in const [
        MethodChannel('com.yosemiteyss.flutter_volume_controller/event'),
        MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async => null);
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      }
      addTearDown(() {
        for (final channel in [
          _bridge,
          _event,
          FlutterVolumeController.methodChannel,
        ]) {
          messenger.setMockMethodCallHandler(channel, null);
        }
      });
      final container = ProviderContainer(
        overrides: [
          playerSettingsProvider.overrideWith(_Settings.new),
          historyRepositoryProvider.overrideWithValue(_History()),
          deviceProfileProvider.overrideWithValue(
            const AsyncData(DeviceProfile()),
          ),
        ],
      );
      final backend = _OfflinePlayer();
      final player = mk.Player(platformPlayer: backend);
      final video = vv.VideoController();
      final keepAlive = container.listen(playerControllerProvider, (_, _) {});
      final controller = container.read(playerControllerProvider.notifier);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(900, 600);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      Future<void> swipe(Offset at, double dy) async {
        final gesture = await tester.startGesture(at);
        await gesture.moveBy(Offset(0, dy.sign * 30));
        await tester.pump(); // Let the real gesture read device volume.
        await gesture.moveBy(Offset(0, dy));
        await tester.pump();
        await gesture.up();
        await tester.pump();
      }

      try {
        await controller.init(
          player: player,
          item: MultimediaItem(
            title: 'Volume fixture',
            url: source,
            posterUrl: '',
            contentType: MultimediaContentType.movie,
            provider: 'Remote',
          ),
          videoUrl: source,
          selectedSource: const StreamResult(
            url: source,
            source: 'Offline mock',
          ),
          videoViewController: video,
        );
        backend.confirmPlayback();
        await tester.pump();
        expect(
          container.read(playerControllerProvider).uiPhase.fullscreenBlocking,
          isFalse,
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: PlayerLtr(
                  child: AnimeWitcherPlayerControls(
                    player: player,
                    videoViewController: video,
                    platformService: PlayerPlatformService(nativePip: false),
                    title: 'Volume fixture',
                    onBackPointer: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        // The Linux test host is not a touch device. Keep the actual gesture
        // recognizer and callbacks, changing only this physical platform gate.
        container.read(playerGestureHandlerProvider.notifier).isDesktop = false;
        expect(creation.isCompleted, isFalse);
        await swipe(const Offset(740, 300), -45);
        expect(deviceWrites, isNotEmpty);
        expect(deviceWrites.last, greaterThan(0.4));
        final raised = deviceWrites.last;
        tester.view.physicalSize = const Size(600, 900);
        await tester.pump();
        await swipe(const Offset(500, 330), 30);
        expect(deviceWrites.last, lessThan(raised));
        expect(deviceWrites.every((value) => value >= 0 && value <= 1), isTrue);
        final premature = calls
            .where((call) => call.method == 'setVolume')
            .toList();
        debugPrintSynchronously(
          'VOLUME_SWIPE_NATIVE_BEFORE_CREATE=${premature.map((call) => call.arguments).toList()} '
          'DEVICE_WRITES=$deviceWrites',
        );
        expect(premature, isEmpty);
        creation.complete(const {'id': 91, 'subId': 92});
        await tester.pump();
        final beforeReadySwipe = deviceWrites.length;
        await swipe(const Offset(500, 330), -40);
        expect(deviceWrites.length, greaterThan(beforeReadySwipe));
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.disposeController(player: player);
        video.dispose();
        if (!creation.isCompleted)
          creation.complete(const {'id': 91, 'subId': 92});
        await tester.pump();
        keepAlive.close();
        container.dispose();
        await player.dispose();
      }
    },
  );

  testWidgets(
    'pending gain applies once at readiness and channel errors never escape',
    (tester) async {
      final creation = Completer<Map<String, int>>();
      final calls = <MethodCall>[];
      var reject = false;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_event, (_) async => null);
      messenger.setMockMethodCallHandler(_bridge, (call) async {
        calls.add(call);
        if (call.method == 'create') return creation.future;
        if (call.method == 'setVolume' && reject) {
          throw PlatformException(code: 'player-no-longer-present');
        }
        return null;
      });
      final video = vv.VideoController();
      try {
        expect(video.setVolume(0.3), isTrue);
        expect(video.setVolume(0.45), isTrue);
        await tester.pump();
        expect(calls.map((call) => call.method), ['create']);
        creation.complete(const {'id': 91, 'subId': 92});
        await tester.pump();
        final write = calls.where((call) => call.method == 'setVolume').single;
        expect(write.arguments, {'id': 91, 'value': 0.45});
        expect(video.setVolume(double.nan), isFalse);
        reject = true;
        expect(video.setVolume(0.5), isTrue);
        await tester.pump();
        expect(tester.takeException(), isNull);
      } finally {
        video.dispose();
        if (!creation.isCompleted)
          creation.complete(const {'id': 91, 'subId': 92});
        await tester.pump();
        messenger.setMockMethodCallHandler(_bridge, null);
        messenger.setMockMethodCallHandler(_event, null);
      }
    },
  );

  testWidgets(
    'closing while native creation is pending does not dispatch gain',
    (tester) async {
      final creation = Completer<Map<String, int>>();
      final calls = <MethodCall>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_bridge, (call) async {
        calls.add(call);
        return call.method == 'create' ? creation.future : null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(_bridge, null));
      final video = vv.VideoController();
      expect(video.setVolume(0.4), isTrue);
      video.dispose();
      expect(video.setVolume(0.5), isFalse);
      creation.complete(const {'id': 91, 'subId': 92});
      await tester.pump();
      expect(calls.map((call) => call.method), ['create', 'dispose']);
      expect(calls.last.arguments, 91);
      expect(tester.takeException(), isNull);
    },
  );
}
