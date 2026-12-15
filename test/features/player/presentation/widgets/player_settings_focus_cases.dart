part of 'player_settings_panel_test.dart';

class _FocusGearSettings extends PlayerSettingsNotifier {
  _FocusGearSettings(this.hasChoices);

  final bool hasChoices;

  @override
  Future<PlayerSettings> build() async => PlayerSettings(
    showResize: hasChoices,
    showAnime4kButton: false,
    showPlaybackSpeed: false,
  );
}

class _FocusGearController extends _RouteController {
  _FocusGearController(this.hasChoices);

  final bool hasChoices;

  @override
  PlayerState build() => PlayerState(
    currentStream: hasChoices ? _RouteController.active : null,
    uiPhase: const PlaybackUiPhase.idle(),
  );
}

class _FocusGear {
  _FocusGear(this.t);

  final WidgetTester t;
  final parentFocus = FocusNode(debugLabel: 'fixture player keyboard');
  final resized = <BoxFit>[];
  int parentArrows = 0;
  final panel = find.byType(PlayerSettingsPanel);
  final gear = find.byKey(const ValueKey('playerSettingsButton'));
  late final _FocusGearController controller;

  AnimeWitcherPlayerControlsState get player =>
      t.state(find.byType(AnimeWitcherPlayerControls));

  Finder text(String label) =>
      find.descendant(of: panel, matching: find.text(label));

  FocusNode setting(String label) => Focus.of(t.element(text(label)));

  FocusNode gearNode() => Focus.of(
    t.element(find.descendant(of: gear, matching: find.byType(Icon)).first),
  );

  bool get focusIsInside =>
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<PlayerSettingsPanel>() !=
      null;

  Future<void> start({bool hasChoices = true}) async {
    controller = _FocusGearController(hasChoices);
    addTearDown(parentFocus.dispose);
    await _openPlayerQuality(
      t,
      controller,
      openChoices: false,
      openGear: false,
      viewport: const Size(970, 660),
      onResize: resized.add,
      settings: () => _FocusGearSettings(hasChoices),
      wrapControls: (child) => Focus(
        focusNode: parentFocus,
        // Stand in for PlayerScreen's global shortcuts without running any
        // renderer, fetching sources or writing device settings.
        onKeyEvent: (_, event) {
          if (event is! KeyDownEvent) return KeyEventResult.ignored;
          if (event.logicalKey == LogicalKeyboardKey.keyS &&
              parentFocus.hasPrimaryFocus) {
            player.showControls();
            player.toggleSettingsPanel();
            return KeyEventResult.handled;
          }
          if (event.logicalKey == LogicalKeyboardKey.escape &&
              player.closeSettingsPanel()) {
            return KeyEventResult.handled;
          }
          if (const [
            LogicalKeyboardKey.arrowDown,
            LogicalKeyboardKey.arrowUp,
            LogicalKeyboardKey.arrowLeft,
            LogicalKeyboardKey.arrowRight,
          ].contains(event.logicalKey)) {
            parentArrows++;
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: child,
      ),
    );
    parentFocus.requestFocus();
    await t.pumpAndSettle();
  }

  Future<void> key(LogicalKeyboardKey key) async {
    await t.sendKeyEvent(key);
    await t.pumpAndSettle();
  }

  Future<void> closeTap() async {
    await t.tapAt(const Offset(20, 200));
    await t.pumpAndSettle();
  }

  Future<void> finish() async {
    if (parentFocus.parent != null) {
      parentFocus.requestFocus();
      await t.pump();
    }
    await t.pumpWidget(const SizedBox.shrink());
  }
}

void _registerGearFocusCases() {
  void scenario(
    String name,
    Future<void> Function(WidgetTester, _FocusGear) run,
  ) {
    testWidgets(name, (t) async {
      final g = _FocusGear(t);
      try {
        await run(t, g);
      } finally {
        await g.finish();
      }
    });
  }

  group('gear focus', () {
    scenario('P512 Enter on gear focuses the active category inside it', (
      t,
      g,
    ) async {
      await g.start();
      g.gearNode().requestFocus();
      await t.pump();
      await g.key(LogicalKeyboardKey.enter);
      expect(g.panel, findsOneWidget);
      expect(g.setting('الصورة').hasPrimaryFocus, isTrue);
      expect(g.controller.reads, 0);
    });

    scenario('P513 S hands the video keyboard focus to the visible settings', (
      t,
      g,
    ) async {
      await g.start();
      expect(g.parentFocus.hasPrimaryFocus, isTrue);
      await g.key(LogicalKeyboardKey.keyS);
      expect(g.panel, findsOneWidget);
      expect(g.focusIsInside, isTrue);
      expect(g.parentFocus.hasPrimaryFocus, isFalse);
    });

    scenario('P514 arrows navigate the picture panel, not the player behind', (
      t,
      g,
    ) async {
      await g.start();
      await g.key(LogicalKeyboardKey.keyS);
      g.setting('الصورة').requestFocus();
      await t.pump();
      await g.key(LogicalKeyboardKey.arrowDown);
      expect(g.setting('الحجم').hasPrimaryFocus, isTrue);
      expect(g.parentArrows, 0);
      expect(g.controller.reads, 0);
    });

    scenario('P515 arrows stop at the panel edge and cannot leak a command', (
      t,
      g,
    ) async {
      await g.start();
      await g.key(LogicalKeyboardKey.keyS);
      final last = g.setting('الجودة')..requestFocus();
      await t.pump();
      await g.key(LogicalKeyboardKey.arrowDown);
      expect(g.parentArrows, 0);
      expect(last.hasPrimaryFocus, isTrue);
    });

    scenario('P516 closing the keyboard panel restores its Settings opener', (
      t,
      g,
    ) async {
      await g.start();
      final opener = g.gearNode()..requestFocus();
      await t.pump();
      await g.key(LogicalKeyboardKey.enter);
      g.setting('الحجم').requestFocus();
      await t.pump();
      await g.key(LogicalKeyboardKey.escape);
      expect(g.panel, findsNothing);
      expect(opener.hasPrimaryFocus, isTrue);
    });

    scenario('P517 S cannot capture focus if there are no available settings', (
      t,
      g,
    ) async {
      await g.start(hasChoices: false);
      expect(g.gear, findsNothing);
      await g.key(LogicalKeyboardKey.keyS);
      expect(g.panel, findsNothing);
      expect(g.parentFocus.hasPrimaryFocus, isTrue);
      expect(g.controller.reads, 0);
    });

    scenario('P518 Tab and Shift-Tab cycle inside the settings scope', (
      t,
      g,
    ) async {
      await g.start();
      await g.key(LogicalKeyboardKey.keyS);
      final tab = g.setting('الصورة')..requestFocus();
      await t.pump();
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await g.key(LogicalKeyboardKey.tab);
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(g.focusIsInside, isTrue);
      await g.key(LogicalKeyboardKey.tab);
      expect(tab.hasPrimaryFocus, isTrue);
      expect(g.controller.reads, 0);
    });

    scenario('P519 pointer picture size still chooses Zoom once', (t, g) async {
      await g.start();
      await t.tap(g.gear);
      await t.pumpAndSettle();
      await t.tap(g.text('الحجم'));
      await t.pumpAndSettle();
      await t.tap(g.text('تغيير الحجم والتركيز'));
      await t.pumpAndSettle();
      expect(g.resized, [BoxFit.cover]);
      await g.closeTap();
      expect(g.panel, findsNothing);
      expect(g.resized, [BoxFit.cover]);
      expect(g.controller.reads, 0);
    });

    scenario('P520 S still closes the panel it opened', (t, g) async {
      await g.start();
      await g.key(LogicalKeyboardKey.keyS);
      expect(g.panel, findsOneWidget);
      await g.key(LogicalKeyboardKey.keyS);
      expect(g.panel, findsNothing);
      expect(g.parentFocus.hasPrimaryFocus, isTrue);
    });
  });
}
