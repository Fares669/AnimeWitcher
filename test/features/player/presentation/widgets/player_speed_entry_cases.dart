part of 'player_controls_clock_test.dart';

class _RateControl extends _Controller {
  _RateControl({required super.initialVideoView});

  void live(bool next) => state = state.copyWith(isLive: next);
  void renew() =>
      state = state.copyWith(sourceSessionId: state.sourceSessionId + 1);
  void episode() =>
      state = state.copyWith(activeEpisodeUrl: 'local:replacement');
}

class _SpeedScreen {
  _SpeedScreen(this.tester, {required this.tv, required this.native})
    : controller = _RateControl(initialVideoView: native);

  final WidgetTester tester;
  final bool tv;
  final bool native;
  final _RateControl controller;
  final settings = _Settings();
  final media = _FixtureMediaKit()..tick(12000, durationMs: 120000);
  late final player = mk.Player(platformPlayer: media);
  final video = _FixtureVideoView()..tick(12000, durationMs: 120000);
  late AnimeWitcherPlayerControlsState controls;
  Finder get speed => find.byWidgetPredicate(
    (w) => w is PlayerIconButton && w.icon == LucideIcons200.gauge,
  );
  Finder get gear => find.byKey(const ValueKey('playerSettingsButton'));
  Finder get dialog => find.byType(Dialog);

  Future<void> mount(double current) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = tv
        ? const Size(1366, 820)
        : const Size(780, 360);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await _mount(
      tester,
      player,
      controller,
      settings: settings,
      tv: tv,
      videoView: video,
    );
    settings.change(showPlaybackSpeed: true);
    controls = tester.state<AnimeWitcherPlayerControlsState>(
      find.byType(AnimeWitcherPlayerControls),
    );
    await controller.setPlaybackSpeed(current);
    controller.speedWrites.clear();
    controls.showControls();
    await tester.pumpAndSettle();
  }

  Future<void> showPicker() async {
    if (tv) {
      expect(speed.hitTestable(), findsOneWidget);
      await tester.tap(speed);
      await tester.pumpAndSettle();
      expect(dialog, findsOneWidget);
    } else {
      await tester.tap(gear);
      await tester.pumpAndSettle();
      await tester.tap(find.text('السرعة'));
      await tester.pumpAndSettle();
      expect(find.byType(PlayerSettingsPanel), findsOneWidget);
    }
  }

  Future<void> dispose() async {
    await tester.pumpWidget(const SizedBox.shrink());
    video.dispose();
    await player.dispose();
  }
}

void _registerSpeedEntries() {
  void scenario(
    String name,
    Future<void> Function(WidgetTester t, _SpeedScreen screen) action, {
    double initial = 1,
    bool tv = false,
    bool native = false,
  }) {
    testWidgets(name, (t) async {
      final screen = _SpeedScreen(t, tv: tv, native: native);
      try {
        await screen.mount(initial);
        await action(t, screen);
      } finally {
        await screen.dispose();
      }
    });
  }

  scenario('P387 a live shortcut never displays an unavailable speed', (
    t,
    s,
  ) async {
    s.controller.live(true);
    await t.pump();
    s.controls.stepPlaybackSpeed(faster: true);
    await t.pump();
    expect(s.controller.speedWrites, isEmpty);
    expect(find.text('1.25x'), findsNothing);
  });
  scenario(
    'P388 slower at the native lower bound is a no-op',
    (t, s) async {
      s.controls.stepPlaybackSpeed(faster: false);
      await t.pump();
      expect(s.controller.speedWrites, isEmpty);
      expect(find.text('0.25x'), findsNothing);
    },
    native: true,
    initial: 0.5,
  );
  scenario('P389 MediaKit keyboard can still reach quarter speed', (
    t,
    s,
  ) async {
    s.controls.stepPlaybackSpeed(faster: false);
    await t.pump();
    expect(s.controller.speedWrites, [(0.25, true)]);
  }, initial: 0.5);
  scenario(
    'P390 native TV does not offer an impossible quarter preset',
    (t, s) async {
      await s.showPicker();
      expect(t.widget<Slider>(find.byType(Slider)).min, 0.5);
      expect(find.text('0.25x'), findsNothing);
      await t.tap(find.widgetWithText(InkWell, '0.5x').last);
      await t.pumpAndSettle();
      expect(s.controller.speedWrites, [(0.5, true)]);
    },
    tv: true,
    native: true,
  );
  scenario(
    'P391 TV gauge names the setting and reads the compact rate',
    (t, s) async {
      expect(t.widget<PlayerIconButton>(s.speed).tooltip, 'سرعة التشغيل: 1.5x');
      expect(find.byTooltip('سرعة التشغيل: 1.5x'), findsOneWidget);
    },
    tv: true,
    initial: 1.5,
  );
  scenario('P392 replacing the active episode dismisses its speed modal', (
    t,
    s,
  ) async {
    await s.showPicker();
    s.controller.episode();
    await t.pumpAndSettle();
    expect(s.dialog, findsNothing);
    expect(s.controller.speedWrites, isEmpty);
  }, tv: true);
  scenario('P393 switching renderers retires incompatible slider bounds', (
    t,
    s,
  ) async {
    await s.showPicker();
    s.controller.useVideoView(true);
    await t.pumpAndSettle();
    expect(s.dialog, findsNothing);
    await s.showPicker();
    expect(t.widget<Slider>(find.byType(Slider)).max, 2);
  }, tv: true);
  scenario('P394 mid-dialog live detection removes VOD controls', (t, s) async {
    await s.showPicker();
    s.controller.live(true);
    await t.pumpAndSettle();
    expect(s.dialog, findsNothing);
    expect(s.speed, findsNothing);
  }, tv: true);
  scenario('P395 an old picker cannot change a subsequent source session', (
    t,
    s,
  ) async {
    await s.showPicker();
    final stale = t.widget<Slider>(find.byType(Slider)).onChanged!;
    s.controller.renew();
    stale(2);
    await t.pumpAndSettle();
    expect(s.controller.speedWrites, isEmpty);
    expect(s.dialog, findsNothing);
  }, tv: true);
  scenario('P396 activating the TV speed action twice only opens one route', (
    t,
    s,
  ) async {
    final open = t.widget<PlayerIconButton>(s.speed).onPressed!;
    open();
    open();
    await t.pumpAndSettle();
    expect(s.dialog, findsOneWidget);
    await t.tap(find.byIcon(Icons.close));
    await t.pumpAndSettle();
    expect(s.dialog, findsNothing);
    expect(s.controller.speedWrites, isEmpty);
  }, tv: true);
  scenario(
    'P397 a new title alone preserves the dialog and current value',
    (t, s) async {
      await s.showPicker();
      s.controller.publishTitle('Renamed');
      await t.pumpAndSettle();
      expect(s.dialog, findsOneWidget);
      expect(t.widget<Slider>(find.byType(Slider)).value, 1.75);
      expect(s.controller.speedWrites, isEmpty);
    },
    tv: true,
    initial: 1.75,
  );
  scenario('P398 the gear reflects a non-preset slider value', (t, s) async {
    await s.showPicker();
    expect(find.text('1.35x'), findsOneWidget);
    expect(
      t
          .getSemantics(find.byKey(const ValueKey<double>(1.35)))
          .flagsCollection
          .isSelected,
      ui.Tristate.isTrue,
    );
    expect(s.controller.speedWrites, isEmpty);
  }, initial: 1.35);
  scenario('P399 selected gear speed never persists a redundant command', (
    t,
    s,
  ) async {
    await s.showPicker();
    final choice = find.text('1.25x');
    await t.ensureVisible(choice);
    await t.pumpAndSettle();
    await t.tap(choice);
    await t.pumpAndSettle();
    expect(s.controller.speedWrites, isEmpty);
  }, initial: 1.25);
  scenario('P400 the gear can restore quarter speed after a temporary change', (
    t,
    s,
  ) async {
    await s.showPicker();
    final choice = find.text('0.25x');
    expect(choice, findsOneWidget);
    await t.ensureVisible(choice);
    await t.pumpAndSettle();
    await t.tap(choice);
    await t.pumpAndSettle();
    expect(s.controller.speedWrites, [(0.25, true)]);
  });
  scenario('P401 native gear keeps unsupported slow presets hidden', (
    t,
    s,
  ) async {
    await s.showPicker();
    expect(find.text('0.25x'), findsNothing);
    expect(find.text('0.5x'), findsOneWidget);
  }, native: true);
  scenario('P402 the phone exposes the same high ceiling as shortcuts', (
    t,
    s,
  ) async {
    await s.showPicker();
    final fastest = find.text('3x');
    expect(fastest, findsOneWidget);
    await t.ensureVisible(fastest);
    await t.pumpAndSettle();
    await t.tap(fastest);
    await t.pumpAndSettle();
    expect(s.controller.speedWrites, [(3.0, true)]);
  });
  scenario('P403 scrolling a native gear never offers a wide-engine ceiling', (
    t,
    s,
  ) async {
    await s.showPicker();
    expect(find.text('2x'), findsOneWidget);
    expect(find.text('3x'), findsNothing);
  }, native: true);
}
