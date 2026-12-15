part of 'player_controls_clock_test.dart';

// These are full-picture gestures, not timeline scrubs. No player, account,
// media file, external server or device-volume channel is required.
void _registerTouchJourneys() {
  late _FixtureMediaKit source;
  late mk.Player player;
  late _FixtureVideoView native;
  late _NavigationController controller;
  late ProviderContainer container;
  late PlayerGestureHandler gestures;
  late AnimeWitcherPlayerControlsState controls;
  late _OrientationRecorder orientation;
  late List<bool> visibility;

  PlayerGestureState read() => container.read(playerGestureHandlerProvider);

  Future<void> start(WidgetTester tester, {bool useNative = false}) async {
    source = _FixtureMediaKit()..tick(21000, durationMs: 120000);
    player = mk.Player(platformPlayer: source);
    native = _FixtureVideoView()..tick(44000, durationMs: 300000);
    controller = _NavigationController();
    orientation = _OrientationRecorder();
    visibility = [];
    await _mount(
      tester,
      player,
      controller,
      videoView: native,
      platformService: orientation,
      onVisibilityChanged: visibility.add,
    );
    final widget = find.byType(AnimeWitcherPlayerControls);
    controls = tester.state<AnimeWitcherPlayerControlsState>(widget);
    container = ProviderScope.containerOf(
      tester.element(widget),
      listen: false,
    );
    gestures = container.read(playerGestureHandlerProvider.notifier);
    // Flutter's test runner runs on Linux. Only enable the app's touch handler,
    // leaving device channels and the video backends as local fixtures.
    gestures.isDesktop = false;
    gestures.setVolumeLevel = (value) async => value;
    if (useNative) {
      controller.useVideoView(true);
      await tester.pumpAndSettle();
    }
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    native.dispose();
    await player.dispose();
  }

  Future<TestGesture> swipe(WidgetTester tester, {bool volume = false}) async {
    final pointer = await tester.startGesture(
      volume ? const Offset(620, 280) : const Offset(185, 253),
    );
    await pointer.moveBy(volume ? const Offset(0, -30) : const Offset(30, 0));
    await tester.pump();
    await pointer.moveBy(volume ? const Offset(0, -45) : const Offset(45, 0));
    await tester.pump();
    return pointer;
  }

  testWidgets('80 system cancellation does not commit a picture swipe', (
    tester,
  ) async {
    await start(tester);
    try {
      final pointer = await swipe(tester);
      expect(read().swipeSeekValue, const Duration(seconds: 30));
      await pointer.cancel();
      await tester.pump();
      expect(controller.seeks, isEmpty);
      expect(read().swipeSeekValue, isNull);
      final retry = await swipe(tester);
      await retry.up();
      expect(controller.seeks, [const Duration(seconds: 30)]);
    } finally {
      await finish(tester);
    }
  });

  testWidgets('81 a sheet taking focus releases the volume rail', (
    tester,
  ) async {
    await start(tester);
    try {
      final pointer = await swipe(tester, volume: true);
      expect(read().osdValue, closeTo(.4, .001));
      controls.toggleSettingsPanel();
      await tester.pump();
      expect(read().showOSD, isFalse);
      expect(read().activeDragMode, PlayerDragMode.none);
      await pointer.up();
    } finally {
      await finish(tester);
    }
  });

  testWidgets('82 the settings backdrop cannot seek underneath the sheet', (
    tester,
  ) async {
    await start(tester);
    try {
      controls.toggleSettingsPanel();
      await tester.pumpAndSettle();
      expect(find.byType(PlayerSettingsPanel), findsOneWidget);
      final pointer = await swipe(tester);
      await pointer.up();
      await tester.pump();
      expect(controller.seeks, isEmpty);
      expect(find.byType(PlayerSettingsPanel), findsOneWidget);
      controls.closeSettingsPanel();
      await tester.pumpAndSettle();
      await (await swipe(tester)).up();
      expect(controller.seeks, [const Duration(seconds: 30)]);
    } finally {
      await finish(tester);
    }
  });

  testWidgets(
    '83 a source reload drops a held picture swipe but not a retitle',
    (tester) async {
      await start(tester);
      try {
        final first = await swipe(tester);
        controller.publishTitle('Revised title');
        await tester.pump();
        expect(read().swipeSeekValue, const Duration(seconds: 30));
        controller.renewSource();
        await tester.pump();
        await first.up();
        expect(controller.seeks, isEmpty);
        expect(read().activeDragMode, PlayerDragMode.none);
      } finally {
        await finish(tester);
      }
    },
  );

  testWidgets(
    '84 an old double tap cannot skip a new episode while settings load',
    (tester) async {
      await start(tester);
      try {
        final ready = Completer<PlayerSettings>();
        gestures.getSettings = () => ready.future;
        final seeks = <Duration>[];
        gestures.onSeekRelative = (time) async => seeks.add(time);
        final tap = gestures.handleDoubleTap(const Offset(612, 289), 800);
        controller.changeEpisode(_sampleEpisodes[1]);
        await tester.pump();
        ready.complete(const PlayerSettings());
        await tap;
        await tester.pump();
        expect(seeks, isEmpty);
        await gestures.handleDoubleTap(const Offset(612, 289), 800);
        expect(seeks, [const Duration(seconds: 10)]);
      } finally {
        await finish(tester);
      }
    },
  );

  testWidgets(
    '85 swiping keeps a live DVR window bounded after duration loss',
    (tester) async {
      await start(tester);
      try {
        final first = await swipe(tester);
        expect(read().swipeSeekValue, isNotNull);
        source.tick(21000, durationMs: 0);
        await tester.pump();
        expect(read().swipeSeekValue, isNull);
        await first.up();
        expect(controller.seeks, isEmpty);
      } finally {
        await finish(tester);
      }
    },
  );

  testWidgets(
    '86 switching into a loaded native video uses its duration for number keys',
    (tester) async {
      await start(tester, useNative: true);
      try {
        controls.seekToFraction(.5);
        expect(controller.seeks, [const Duration(seconds: 150)]);
        controller.useVideoView(false);
        await tester.pumpAndSettle();
        controls.seekToFraction(.25);
        expect(controller.seeks.last, const Duration(seconds: 30));
      } finally {
        await finish(tester);
      }
    },
  );

  testWidgets('87 a late MediaKit tick cannot cap an active native swipe', (
    tester,
  ) async {
    await start(tester, useNative: true);
    try {
      native.tick(44000, durationMs: 301000);
      source.tick(200, durationMs: 15000);
      await tester.pump();
      await (await swipe(tester)).up();
      expect(controller.seeks, [const Duration(seconds: 53)]);
    } finally {
      await finish(tester);
    }
  });

  testWidgets('88 an idle native stream cannot hide seek on MediaKit', (
    tester,
  ) async {
    await start(tester);
    try {
      native.tick(0, durationMs: 0);
      await tester.pump();
      await (await swipe(tester)).up();
      expect(controller.seeks, [const Duration(seconds: 30)]);
    } finally {
      await finish(tester);
    }
  });

  testWidgets(
    '89 paused native controls do not auto-hide on a background play event',
    (tester) async {
      await start(tester, useNative: true);
      try {
        // ignore: invalid_use_of_protected_member
        native.playbackState.value = vv.VideoControllerPlaybackState.paused;
        await tester.pump();
        controls.showControls();
        await tester.pump();
        visibility.clear();
        source.setPlaying(false);
        await tester.pump();
        source.setPlaying(true);
        await tester.pump();
        await tester.pump(const Duration(seconds: 5));
        expect(visibility, isNot(contains(false)));
      } finally {
        await finish(tester);
      }
    },
  );

  testWidgets(
    '90 inactive native geometry cannot request a rotation of MediaKit',
    (tester) async {
      await start(tester);
      try {
        orientation.sizes.clear();
        native.setDimensions(const Size(1920, 1080), 1);
        await tester.pump();
        expect(orientation.sizes, isEmpty);
      } finally {
        await finish(tester);
      }
    },
  );

  testWidgets('91 numeric seek is inert when native playback is not seekable', (
    tester,
  ) async {
    await start(tester, useNative: true);
    try {
      controller.publishSeekability(false);
      await tester.pump();
      visibility.clear();
      controls.seekToFraction(.5);
      await tester.pump();
      expect(visibility, isEmpty);
      expect(controller.seeks, isEmpty);
      controller.publishSeekability(true);
      await tester.pump();
      controls.seekToFraction(.5);
      expect(controller.seeks, [const Duration(seconds: 150)]);
    } finally {
      await finish(tester);
    }
  });

  testWidgets(
    '97 the play control announces its current action even when buffering',
    (tester) async {
      final backend = _FixtureMediaKit();
      final engine = mk.Player(platformPlayer: backend);
      final control = _Controller();
      var taps = 0;
      try {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [playerControllerProvider.overrideWith(() => control)],
            child: MaterialApp(
              home: Scaffold(
                body: PlayerPlayPauseButton(
                  player: engine,
                  onPressed: () => taps++,
                ),
              ),
            ),
          ),
        );
        expect(find.bySemanticsLabel('إيقاف مؤقت'), findsOneWidget);
        control.phase(
          const PlaybackUiPhase(kind: PlaybackUiPhaseKind.bufferingRuntime),
        );
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.bySemanticsLabel('إيقاف مؤقت'), findsOneWidget);
        backend.setPlaying(false);
        await tester.idle();
        await tester.pump();
        await tester.tap(find.bySemanticsLabel('تشغيل'));
        expect(taps, 1);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await engine.dispose();
      }
    },
  );

  testWidgets(
    '98 replacing a playing engine shows the incoming paused glyph at once',
    (tester) async {
      final a = mk.Player(platformPlayer: _FixtureMediaKit());
      final b = mk.Player(
        platformPlayer: _FixtureMediaKit()..setPlaying(false),
      );
      final now = ValueNotifier(a);
      final control = _Controller();
      IconData? glyph() => tester.widget<Icon>(find.byType(Icon)).icon;
      try {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [playerControllerProvider.overrideWith(() => control)],
            child: MaterialApp(
              home: Scaffold(
                body: ValueListenableBuilder<mk.Player>(
                  valueListenable: now,
                  builder: (context, player, child) =>
                      PlayerPlayPauseButton(player: player),
                ),
              ),
            ),
          ),
        );
        final playing = glyph();
        now.value = b;
        await tester.pump();
        expect(glyph(), isNot(playing));
        now.value = a;
        await tester.pump();
        expect(glyph(), playing);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        now.dispose();
        await a.dispose();
        await b.dispose();
      }
    },
  );
}
