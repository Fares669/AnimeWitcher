part of 'player_controls_clock_test.dart';

// Rebuild the public controls without changing their State, as an adaptive
// source can attach or replace a video controller after the page first appears.
class _WindowRecorder extends _OrientationRecorder {
  final requests = <Completer<bool>>[];
  @override
  Future<bool> toggleFullscreen() {
    final request = Completer<bool>();
    requests.add(request);
    return request.future;
  }
}

void _registerBackendHandoffs() {
  for (final (code, scenario) in [
    ('P080', 'replacement media duration is ready before the first tick'),
    ('P081', 'new media dimensions reach the active orientation policy'),
    ('P082', 'retired media clock no longer delivers events'),
    ('P083', 'the replacement paused episode keeps controls available'),
    ('P084', 'inactive media has no metadata traffic during native playback'),
    ('P085', 'replacement native metadata updates the seek window'),
    ('P086', 'retired native geometry cannot rotate the new session'),
    ('P087', 'a deferred native attachment supplies its current duration'),
    ('P088', 'native detachment falls back to the current media snapshot'),
    ('P089', 'swipe release cannot seek a newly attached media player'),
    ('P090', 'swipe survives a change of only the standby backend'),
    ('P091', 'a reattached player routes fullscreen to its new window'),
    ('P092', 'two fullscreen taps dispatch only one outstanding request'),
    ('P093', 'a late fullscreen answer cannot mark the new window active'),
    ('P094', 'duration stream failure temporarily disables numeric seek'),
    ('P095', 'disposing controls detaches every old native listener'),
    ('P096', 'replacing a player preserves the existing settings panel'),
  ]) {
    testWidgets('$code $scenario', (tester) async {
      _mockVolume(tester);
      final a = _ReadCountMediaKit()..tick(3000, durationMs: 18000);
      final b = _ReadCountMediaKit()..tick(29000, durationMs: 154000);
      if (code == 'P083') b.setPlaying(false);
      final oldPlayer = mk.Player(platformPlayer: a);
      final nextPlayer = mk.Player(platformPlayer: b);
      final view1 = _FixtureVideoView()..tick(7000, durationMs: 58000);
      final view2 = _FixtureVideoView()
        ..tick(31000, durationMs: 240000)
        ..setDimensions(const Size(1280, 720), 0);
      final native = const [
        'P084',
        'P085',
        'P086',
        'P087',
        'P088',
        'P095',
      ].contains(code);
      final controller = _Controller(initialVideoView: native);
      final media = ValueNotifier(oldPlayer);
      final video = ValueNotifier<_FixtureVideoView?>(
        code == 'P087' ? null : view1,
      );
      final retainedListeners = (
        view1.mediaInfo.listeners.length,
        view1.videoSize.listeners.length,
      );
      final initial = _WindowRecorder();
      final replacement = _WindowRecorder();
      final platform = ValueNotifier(initial);
      final bar = find.byType(AnimeWitcherPlayerControls);
      final visibility = <bool>[];
      try {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              playerControllerProvider.overrideWith(() => controller),
              playerSettingsProvider.overrideWith(_Settings.new),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: PlayerLtr(
                  child: ListenableBuilder(
                    listenable: Listenable.merge([media, video, platform]),
                    builder: (_, _) => AnimeWitcherPlayerControls(
                      player: media.value,
                      videoViewController: video.value,
                      platformService: platform.value,
                      title: 'Local episode',
                      onBackPointer: () {},
                      onVisibilityChanged: visibility.add,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final controls = tester.state<AnimeWitcherPlayerControlsState>(bar);
        controls.showControls();
        await tester.pumpAndSettle();
        visibility.clear();
        final container = ProviderScope.containerOf(
          tester.element(bar),
          listen: false,
        );
        final full = find.byTooltip(
          AppLocalizations.of(tester.element(bar))!.fullscreen,
        );
        if (native && code != 'P087') {
          view1.tick(7000, durationMs: 60000);
          await tester.pump();
        }
        switch (code) {
          case 'P080':
            media.value = nextPlayer;
            await tester.pump();
            controls.seekToFraction(.5);
            expect(controller.seeks, [const Duration(seconds: 77)]);
          case 'P081':
            media.value = nextPlayer;
            await tester.pump();
            initial.sizes.clear();
            b.reportDimensions(640, 1136, widthEvent: true);
            await tester.pump();
            expect(initial.sizes, [(640, 1136)]);
          case 'P082':
          case 'P084':
            if (code == 'P082') media.value = nextPlayer;
            await tester.pumpAndSettle();
            final before = a.durationEvents.deliveries;
            for (var i = 0; i < 16; i++) {
              a.tick(i, durationMs: 50000 + i);
            }
            await tester.pump();
            final events = a.durationEvents.deliveries - before;
            debugPrint('BACKEND $code deliveries=$events');
            expect(events, 0);
          case 'P083':
            media.value = nextPlayer;
            await tester.pump();
            await tester.pump(const Duration(seconds: 4));
            expect(visibility, isNot(contains(false)));
            b.setPlaying(true);
            await tester.pump();
            await tester.pump(const Duration(seconds: 4));
            expect(visibility, contains(false));
          case 'P085':
            video.value = view2;
            await tester.pump();
            view2.tick(20000, durationMs: 260000);
            await tester.pump();
            controls.seekToFraction(.5);
            expect(controller.seeks, [const Duration(seconds: 130)]);
          case 'P086':
            video.value = view2;
            await tester.pump();
            initial.sizes.clear();
            view1.setDimensions(const Size(700, 400), 1);
            await tester.pump();
            expect(initial.sizes, isEmpty);
            view2.setDimensions(const Size(900, 600), 0);
            await tester.pump();
            expect(initial.sizes.last, (900, 600));
          case 'P087':
            video.value = view2;
            await tester.pump();
            controls.seekToFraction(.5);
            expect(controller.seeks, [const Duration(seconds: 120)]);
          case 'P088':
            video.value = null;
            await tester.pump();
            controls.seekToFraction(.5);
            expect(controller.seeks, [const Duration(seconds: 9)]);
          case 'P089':
          case 'P090':
            container.read(playerGestureHandlerProvider.notifier).isDesktop =
                false;
            final pointer = await tester.startGesture(const Offset(185, 253));
            await pointer.moveBy(const Offset(30, 0));
            await tester.pump();
            await pointer.moveBy(const Offset(45, 0));
            await tester.pump();
            expect(
              container.read(playerGestureHandlerProvider).swipeSeekValue,
              const Duration(seconds: 12),
            );
            if (code == 'P089') {
              media.value = nextPlayer;
            } else {
              video.value = view2;
            }
            await tester.pump();
            await pointer.up();
            await tester.pump();
            expect(
              controller.seeks,
              code == 'P089' ? isEmpty : [const Duration(seconds: 12)],
            );
          case 'P091':
            platform.value = replacement;
            await tester.pump();
            await tester.tap(full);
            await tester.pump();
            expect(replacement.requests, hasLength(1));
            expect(initial.requests, isEmpty);
            replacement.requests.single.complete(true);
            await tester.pump();
            expect(controls.isFullscreen, isTrue);
          case 'P092':
            await tester.tap(full);
            await tester.pump();
            await tester.tap(full);
            await tester.pump();
            expect(initial.requests, hasLength(1));
            initial.requests.single.complete(true);
            await tester.pump();
            expect(controls.isFullscreen, isTrue);
            final leave = controls.toggleFullscreen();
            expect(initial.requests, hasLength(2));
            initial.requests.last.complete(false);
            await leave;
            expect(controls.isFullscreen, isFalse);
          case 'P093':
            await tester.tap(full);
            await tester.pump();
            platform.value = replacement;
            await tester.pump();
            initial.requests.single.complete(true);
            await tester.pump();
            expect(controls.isFullscreen, isFalse);
          case 'P094':
            a.failDuration();
            await tester.pump();
            expect(tester.takeException(), isNull);
            controls.seekToFraction(.5);
            expect(controller.seeks, isEmpty);
            a.tick(11000, durationMs: 38000);
            await tester.pump();
            controls.seekToFraction(.5);
            expect(controller.seeks, [const Duration(seconds: 19)]);
          case 'P095':
            video.value = view2;
            await tester.pump();
            await tester.pumpWidget(const SizedBox.shrink());
            expect((
              view1.mediaInfo.listeners.length,
              view1.videoSize.listeners.length,
            ), retainedListeners);
            view1.tick(24000, durationMs: 54000);
            view1.setDimensions(const Size(500, 300), 1);
            await tester.pump();
            expect(tester.takeException(), isNull);
          case 'P096':
            controls.toggleSettingsPanel();
            await tester.pumpAndSettle();
            expect(find.byType(PlayerSettingsPanel), findsOneWidget);
            media.value = nextPlayer;
            await tester.pumpAndSettle();
            expect(find.byType(PlayerSettingsPanel), findsOneWidget);
            expect(controls.closeSettingsPanel(), isTrue);
        }
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        for (final request in [...initial.requests, ...replacement.requests]) {
          if (!request.isCompleted) request.complete(false);
        }
        media.dispose();
        video.dispose();
        platform.dispose();
        view1.dispose();
        view2.dispose();
        await oldPlayer.dispose();
        await nextPlayer.dispose();
      }
    });
  }
}
