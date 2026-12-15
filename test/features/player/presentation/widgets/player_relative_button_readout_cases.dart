part of 'player_controls_clock_test.dart';

class _ReadoutCapability extends _Controller {
  _ReadoutCapability({required this.native, required this.seekable});
  final bool native;
  final bool seekable;

  @override
  PlayerState build() =>
      super.build().copyWith(useExoPlayer: native, isSeekable: seekable);
}

void _registerRelativeButtonReadout() {
  const tips = ['إرجاع 10 ثوانٍ', 'تقديم 10 ثوانٍ'];
  final actions = [
    for (final tip in tips)
      find.descendant(
        of: find.byTooltip(tip),
        matching: find.byType(TextButton),
      ),
  ];

  ({int callbacks, int taps, int dimmed}) readout(WidgetTester t) {
    var callbacks = 0;
    var taps = 0;
    var dimmed = 0;
    for (final action in actions) {
      expect(action, findsOneWidget);
      final button = t.widget<TextButton>(action);
      if (button.onPressed != null) callbacks++;
      final data = t.getSemantics(action).getSemanticsData();
      final tap = data.hasAction(ui.SemanticsAction.tap);
      if (tap) taps++;
      expect(
        data.flagsCollection.isEnabled,
        button.onPressed == null ? ui.Tristate.isFalse : ui.Tristate.isTrue,
      );
      final glyph = t.widget<SeekIcon>(
        find.descendant(of: action, matching: find.byType(SeekIcon)),
      );
      if (glyph.color == HotstarPlayerStyle.mutedText) dimmed++;
      expect(glyph.seconds, 10);
    }
    return (callbacks: callbacks, taps: taps, dimmed: dimmed);
  }

  Future<void> run(
    WidgetTester t, {
    required bool native,
    required bool seekable,
    bool tv = false,
    required Future<void> Function(_ReadoutCapability) verify,
  }) async {
    final inertPlayer = mk.Player(platformPlayer: _FixtureMediaKit());
    final inertNative = native ? _FixtureVideoView() : null;
    final controller = _ReadoutCapability(native: native, seekable: seekable);
    try {
      await _mount(t, inertPlayer, controller, tv: tv, videoView: inertNative);
      t
          .state<AnimeWitcherPlayerControlsState>(
            find.byType(AnimeWitcherPlayerControls),
          )
          .showControls();
      await t.pumpAndSettle();
      await verify(controller);
      expect(controller.seeks, isEmpty);
    } finally {
      await t.pumpWidget(const SizedBox.shrink());
      inertNative?.dispose();
      await inertPlayer.dispose();
    }
  }

  testWidgets('P571 an unavailable relative action is visibly disabled', (
    tester,
  ) async {
    await run(
      tester,
      native: true,
      seekable: false,
      verify: (_) async {
        final shown = readout(tester);
        debugPrint('RELATIVE_P571 desktop=$shown');
        expect(shown, (callbacks: 0, taps: 0, dimmed: 2));
      },
    );
  });

  testWidgets('P572 TV relative labels follow the same capability transition', (
    tester,
  ) async {
    await run(
      tester,
      native: true,
      seekable: true,
      tv: true,
      verify: (state) async {
        final available = readout(tester);
        final original = actions.map(tester.getRect).toList();
        state.publishSeekability(false);
        await tester.pumpAndSettle();
        final unavailable = readout(tester);
        final during = actions.map(tester.getRect).toList();
        state.publishSeekability(true);
        await tester.pumpAndSettle();
        final restored = readout(tester);
        debugPrint('RELATIVE_P572 TV=$available → $unavailable → $restored');
        expect(during, original);
        expect(restored, available);
        expect(
          [available.callbacks, unavailable.callbacks, restored.callbacks],
          [2, 0, 2],
        );
        expect([available.taps, unavailable.taps, restored.taps], [2, 0, 2]);
        expect(
          [available.dimmed, unavailable.dimmed, restored.dimmed],
          [0, 2, 0],
        );
      },
    );
  });

  testWidgets(
    'P573 the inactive native flag does not disable MediaKit labels',
    (tester) async {
      await run(
        tester,
        native: false,
        seekable: false,
        verify: (_) async {
          final shown = readout(tester);
          debugPrint('RELATIVE_P573 MediaKit=$shown');
          expect(shown, (callbacks: 2, taps: 2, dimmed: 0));
        },
      );
    },
  );
}
