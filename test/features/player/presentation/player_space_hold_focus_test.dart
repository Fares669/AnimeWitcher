import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/player_screen.dart';
import 'package:animewitcher/features/player/presentation/widgets/animewitcher_player_controls.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_settings_panel.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:video_view/video_view.dart' as vv;

import '../../../support/memory_storage_service.dart';
import '../../../support/player_ui_fonts.dart';

const _libraryEnv = 'ANIMEWITCHER_TEST_LIBMPV';
const _entry = Key('open-local-movie');
const _speedBeforePress = 1.25;

class _Rates extends PlayerController {
  final requests = <({double rate, bool persist})>[];
  int playToggles = 0;
  bool opened = false;

  @override
  PlayerState build() => const PlayerState(
    playbackSpeed: _speedBeforePress,
    uiPhase: PlaybackUiPhase.idle(),
  );

  @override
  Future<void> init({
    required mk.Player? player,
    required MultimediaItem item,
    required String videoUrl,
    String? progressUrl,
    Episode? episode,
    StreamResult? selectedSource,
    Future<List<StreamResult>>? sourceResolution,
    bool autoSelectEpisodeSource = false,
    vv.VideoController? videoViewController,
    Future<void>? localPlaybackReady,
  }) async {
    opened = true;
  }

  @override
  bool get hasConfirmedPlaybackFrame => true;

  @override
  Future<double> getVolumeLevel() async => .25;

  @override
  Future<void> setPlaybackSpeed(double rate, {bool persist = false}) async {
    requests.add((rate: rate, persist: persist));
    state = state.copyWith(playbackSpeed: rate);
  }

  void switchSession() {
    state = state.copyWith(sourceSessionId: 99, playbackSpeed: 1.75);
  }

  double get speed => state.playbackSpeed;

  @override
  Future<void> togglePlayPause() async => playToggles++;
}

class _LocalSettings extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings();
}

Future<_Rates> _openPlayer(WidgetTester tester, String library) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  debugDefaultTargetPlatformOverride = TargetPlatform.linux;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  final previous = mk.NativePlayer.test;
  mk.NativePlayer.test = true;
  addTearDown(() => mk.NativePlayer.test = previous);
  mk.MediaKit.ensureInitialized(libmpv: library);

  final messenger = tester.binding.defaultBinaryMessenger;
  const wakelock =
      'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
  messenger.setMockMessageHandler(
    wakelock,
    (_) async => const StandardMessageCodec().encodeMessage([null]),
  );
  addTearDown(() => messenger.setMockMessageHandler(wakelock, null));
  for (final name in const [
    'window_manager',
    'com.yosemiteyss.flutter_volume_controller/method',
    'com.yosemiteyss.flutter_volume_controller/event',
  ]) {
    final channel = MethodChannel(name);
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }
  const texture = MethodChannel('com.alexmercerind/media_kit_video');
  messenger.setMockMethodCallHandler(texture, (call) async {
    if (call.method == 'VideoOutputManager.Create') {
      final args = call.arguments as Map<dynamic, dynamic>;
      await messenger.handlePlatformMessage(
        texture.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('VideoOutput.Resize', {
            'handle': int.parse(args['handle'] as String),
            'id': 112,
            'rect': {'left': 0, 'top': 0, 'width': 320, 'height': 180},
          }),
        ),
        (_) {},
      );
    }
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(texture, null));
  await loadPlayerUiFonts(tester);
  final controller = _Rates();
  const playerPath = '/player';
  final entry = PlayerRouteExtra(
    item: MultimediaItem(
      title: 'Local movie',
      url: 'fixture:movie',
      posterUrl: '',
      contentType: MultimediaContentType.movie,
    ),
    videoUrl: 'fixture:movie',
  );
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (context, _) => Scaffold(
          body: Center(
            child: TextButton(
              key: _entry,
              onPressed: () => PlayerRoute($extra: entry).push<void>(context),
              child: const Text('Play local movie'),
            ),
          ),
        ),
      ),
      GoRoute(
        path: playerPath,
        builder: (context, state) =>
            PlayerRoute($extra: state.extra! as PlayerRouteExtra)
                .build(context, state),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        playerControllerProvider.overrideWith(() => controller),
        playerSettingsProvider.overrideWith(_LocalSettings.new),
        deviceProfileProvider.overrideWithValue(
          const AsyncData(DeviceProfile()),
        ),
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
      ],
      child: MaterialApp.router(
        routerConfig: router,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        theme: ThemeData.dark(),
      ),
    ),
  );
  await tester.tap(find.byKey(_entry));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 540));
  expect(controller.opened, isTrue);
  expect(find.byType(PlayerScreen), findsOneWidget);
  expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_root');

  // The actual central picture tap raises the chrome before keyboard traversal.
  await tester.tapAt(tester.getCenter(find.byType(AnimeWitcherPlayerControls)));
  await tester.pump(const Duration(milliseconds: 340));
  expect(
    find.byKey(const Key('playerSettingsButton')).hitTestable(),
    findsOneWidget,
  );
  expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_root');
  return controller;
}

void main() {
  final library = Platform.environment[_libraryEnv];
  final unavailable = !Platform.isLinux || library == null;
  for (final held in [true, false]) {
    testWidgets(
      'root Space ${held ? 'boost' : 'pending timer'} cancels on real Tab focus handoff',
      skip: unavailable,
      (tester) async {
        final controller = await _openPlayer(tester, library!);
        final expectedBefore = [if (held) (rate: 2.0, persist: false)];
        await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
        try {
          await tester.pump(Duration(milliseconds: held ? 280 : 90));
          expect(controller.requests, expectedBefore);
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          final focus = FocusManager.instance.primaryFocus!;
          expect(focus.debugLabel, isNot('player_root'));
          expect(
            focus.ancestors.any((node) => node.debugLabel == 'player_root'),
            isTrue,
          );
          await tester.pump(const Duration(milliseconds: 270));
        } finally {
          await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
        }
        await tester.pump();
        final calls = controller.requests.toList();
        final toggles = controller.playToggles;
        debugPrint(
          'Space focus witness held=$held: rates=$calls toggles=$toggles',
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 6));
        expect(calls, [
          ...expectedBefore,
          if (held) (rate: _speedBeforePress, persist: false),
        ]);
        expect(toggles, 0);
      },
    );
  }

  testWidgets(
    'the cancelled Space repeat and release do not activate a control or change a selected speed',
    skip: unavailable,
    (tester) async {
      final controller = await _openPlayer(tester, library!);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
      try {
        await tester.pump(const Duration(milliseconds: 280));
        await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
        await tester.pump(const Duration(milliseconds: 220));
        final panel = find.byType(PlayerSettingsPanel);
        expect(panel, findsOneWidget);
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          isNot('player_root'),
        );
        expect(controller.speed, _speedBeforePress);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(panel, findsOneWidget);

        await tester.tap(
          find.descendant(of: panel, matching: find.text('Speed')),
        );
        await tester.pump();
        await tester.tap(
          find.descendant(of: panel, matching: find.text('1.5x')),
        );
        await tester.pump();
        expect(controller.speed, 1.5);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump(const Duration(milliseconds: 180));
        expect(panel, findsNothing);
        expect(find.byType(PlayerScreen), findsOneWidget);
        await tester.tapAt(const Offset(640, 380));
        await tester.pump(const Duration(milliseconds: 280));
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_root');
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
        await tester.pump(const Duration(milliseconds: 280));
      } finally {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      }
      await tester.pump();
      expect(controller.requests, [
        (rate: 2.0, persist: false),
        (rate: _speedBeforePress, persist: false),
        (rate: 1.5, persist: true),
      ]);
      expect(controller.speed, 1.5);
      expect(controller.playToggles, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    },
  );

  testWidgets(
    'a cancelled Space press never restores an old speed into a newer source',
    skip: unavailable,
    (tester) async {
      final controller = await _openPlayer(tester, library!);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
      try {
        await tester.pump(const Duration(milliseconds: 280));
        expect(controller.speed, 2.0);
        controller.switchSession();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      } finally {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      }
      await tester.pump();
      expect(controller.requests, [(rate: 2.0, persist: false)]);
      expect(controller.speed, 1.75);
      expect(controller.playToggles, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    },
  );

  testWidgets(
    'the same-focus Space hold restores its speed on release exactly once',
    skip: unavailable,
    (tester) async {
      final controller = await _openPlayer(tester, library!);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
      try {
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
        await tester.pump(const Duration(milliseconds: 280));
        expect(controller.requests, [(rate: 2.0, persist: false)]);
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_root');
      } finally {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      }
      await tester.pump();
      expect(controller.requests, [
        (rate: 2.0, persist: false),
        (rate: _speedBeforePress, persist: false),
      ]);
      expect(controller.speed, _speedBeforePress);
      expect(controller.playToggles, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    },
  );

  testWidgets(
    'a fresh Space activates the focused gear, not the player hold',
    skip: unavailable,
    (tester) async {
      final controller = await _openPlayer(tester, library!);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(controller.playToggles, 1);
      expect(controller.requests, isEmpty);
      final gear = find.byKey(const Key('playerSettingsButton'));
      final gearNode = tester
          .widget<Focus>(
            find.descendant(of: gear, matching: find.byType(Focus)).last,
          )
          .focusNode;
      for (var i = 0; i < 30 && gearNode?.hasFocus != true; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      expect(gearNode?.hasFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump(const Duration(milliseconds: 280));
      expect(find.byType(PlayerSettingsPanel), findsOneWidget);
      expect(controller.playToggles, 1);
      expect(controller.requests, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    },
  );
}
