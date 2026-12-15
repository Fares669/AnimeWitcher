part of 'player_controls_clock_test.dart';

// Real player chrome with deterministic, offline transport and synthetic items.
class _PausedController extends _Controller {
  _PausedController(MultimediaItem? item) : super(multimediaItem: item);

  final jumps = <Duration>[];

  @override
  Future<void> seekRelative(Duration amount, {bool fast = false}) async {
    jumps.add(amount);
  }
}

class _PausedPlayer {
  _PausedPlayer(this.t);
  final WidgetTester t;
  final visibility = <bool>[];
  final media = _FixtureMediaKit()..tick(60000, durationMs: 120000);
  late _PausedController controller;
  late AnimeWitcherPlayerControlsState controls;
  final gear = find.byKey(const ValueKey('playerSettingsButton'));
  final panel = find.byType(PlayerSettingsPanel);
  final metadata = find.byType(PlayerMetadataScrim);
  Finder get overlay =>
      find.descendant(of: metadata, matching: find.byType(Opacity));
  Finder title(String label) =>
      find.descendant(of: metadata, matching: find.text(label));

  static MultimediaItem item({
    String title = 'A paused story',
    String id = 'a',
  }) => MultimediaItem(
    title: title,
    url: 'local:paused:$id',
    posterUrl: '',
    logoUrl: '',
    contentType: MultimediaContentType.movie,
  );

  Future<void> start({bool missing = false, bool blank = false}) async {
    final player = mk.Player(platformPlayer: media);
    addTearDown(player.dispose);
    controller = _PausedController(
      missing
          ? null
          : blank
          ? item(title: '  \n ')
          : item(),
    );
    await _mount(t, player, controller, onVisibilityChanged: visibility.add);
    controls = t.state<AnimeWitcherPlayerControlsState>(
      find.byType(AnimeWitcherPlayerControls),
    );
    controller.publishSeekability(true);
    controls.showControls();
    media.setPlaying(false);
    await t.idle();
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));
    expect(gear.hitTestable(), findsOneWidget);
    expect(t.widget<PlayerMetadataScrim>(metadata).isPaused, isTrue);
    visibility.clear();
  }

  void replace(MultimediaItem? next, int serial) {
    controller.multimediaItem = next;
    controller.publishTitle('Fixture change $serial');
  }

  Future<void> wait(int ms) async {
    await t.pump(Duration(milliseconds: ms));
    await t.pump();
  }

  Future<void> repaint() async {
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));
  }

  Future<void> freshDeadline() async {
    await wait(7650);
    expect(overlay, findsNothing);
    await wait(350);
    expect(overlay, findsOneWidget);
    expect(visibility.where((e) => !e), hasLength(1));
  }

  Future<void> finish() async {
    await t.pumpWidget(const SizedBox.shrink());
    expect(t.takeException(), isNull);
  }
}

void _registerPauseOwnership() {
  testWidgets(
    'P258 an unlisted local file never hides paused transport for an absent item',
    (t) async {
      final v = _PausedPlayer(t);
      await v.start(missing: true);
      await v.wait(8800);
      expect(v.visibility, isEmpty);
      expect(v.gear.hitTestable(), findsOneWidget);
      await v.finish();
    },
  );

  testWidgets('P259 whitespace metadata has no empty black curtain', (t) async {
    final v = _PausedPlayer(t);
    await v.start(blank: true);
    await v.wait(8400);
    expect(v.overlay, findsNothing);
    expect(v.visibility, isEmpty);
    await v.finish();
  });

  testWidgets('P260 picture settings remain in front during a long pause', (
    t,
  ) async {
    final v = _PausedPlayer(t);
    await v.start();
    await t.tap(v.gear);
    await v.repaint();
    expect(v.panel, findsOneWidget);
    await v.wait(8450);
    expect(v.overlay, findsNothing);
    expect(v.visibility, isEmpty);
    expect(v.panel, findsOneWidget);
    await v.finish();
  });

  testWidgets('P261 leaving settings starts a fresh pause interval', (t) async {
    final v = _PausedPlayer(t);
    await v.start();
    await t.tap(v.gear);
    await v.wait(6350);
    expect(v.controls.closeSettingsPanel(), isTrue);
    await t.pump();
    await v.freshDeadline();
    await v.finish();
  });

  testWidgets(
    'P262 keyboard settings dismiss an already painted synopsis immediately',
    (t) async {
      final v = _PausedPlayer(t);
      await v.start();
      await v.wait(8200);
      await v.repaint();
      expect(v.overlay, findsOneWidget);
      v.controls.toggleSettingsPanel();
      await t.pump();
      expect(v.panel, findsOneWidget);
      expect(v.overlay, findsNothing);
      await v.finish();
    },
  );

  testWidgets('P263 the up-next choice owns the picture until dismissed', (
    t,
  ) async {
    final v = _PausedPlayer(t);
    await v.start();
    v.controller.publishNextEpisode(true, 5);
    await v.repaint();
    expect(find.byType(NextEpisodeOverlay), findsOneWidget);
    await v.wait(8240);
    expect(v.overlay, findsNothing);
    expect(v.visibility, isEmpty);
    v.controller.publishNextEpisode(false, 5);
    await t.pump();
    await v.freshDeadline();
    await v.finish();
  });

  testWidgets(
    'P264 switching items cannot inherit the last half second of a previous pause',
    (t) async {
      final v = _PausedPlayer(t);
      await v.start();
      await v.wait(6890);
      v.replace(_PausedPlayer.item(title: 'Second story', id: 'b'), 1);
      await t.pump();
      expect(
        t.widget<PlayerMetadataScrim>(v.metadata).item!.title,
        'Second story',
      );
      await v.freshDeadline();
      expect(v.title('Second story'), findsOneWidget);
      await v.finish();
    },
  );

  testWidgets(
    'P265 late-arriving metadata does not obscure the just-populated player',
    (t) async {
      final v = _PausedPlayer(t);
      await v.start(missing: true);
      await v.wait(7400);
      v.replace(_PausedPlayer.item(), 1);
      await t.pump();
      await v.freshDeadline();
      expect(v.title('A paused story'), findsOneWidget);
      await v.finish();
    },
  );

  testWidgets(
    'P266 moving the pointer onto a painted synopsis can show it again after idle',
    (t) async {
      final v = _PausedPlayer(t);
      await v.start();
      await v.wait(8100);
      await v.repaint();
      expect(v.overlay, findsOneWidget);
      v.visibility.clear();
      final mouse = await t.createGesture(kind: ui.PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(111, 211));
      await t.pump();
      await v.wait(600);
      expect(v.gear.hitTestable(), findsOneWidget);
      expect(v.overlay, findsNothing);
      await v.wait(7500);
      expect(v.overlay, findsOneWidget);
      expect(v.visibility, [true, false]);
      await v.finish();
    },
  );

  testWidgets(
    'P267 ten-second seek while paused earns time to read the new position',
    (t) async {
      final v = _PausedPlayer(t);
      await v.start();
      await v.wait(7000);
      await t.tap(find.byTooltip('تقديم 10 ثوانٍ'));
      await t.pump();
      expect(v.controller.jumps, [const Duration(seconds: 10)]);
      await v.freshDeadline();
      await v.finish();
    },
  );

  testWidgets(
    'P268 pre-deadline pointer motion defers chrome hiding even if already visible',
    (t) async {
      final v = _PausedPlayer(t);
      await v.start();
      final mouse = await t.createGesture(kind: ui.PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(221, 256));
      await v.wait(7120);
      await mouse.moveTo(const Offset(223, 260));
      await t.pump();
      await v.freshDeadline();
      await v.finish();
    },
  );

  testWidgets(
    'P269 slow timeline drag is not covered even after eight seconds stationary',
    (t) async {
      final v = _PausedPlayer(t);
      await v.start();
      final gesture = await t.startGesture(t.getCenter(_seekTrack));
      await gesture.moveBy(const Offset(61, 0));
      await gesture.moveBy(const Offset(18, 0));
      await t.pump();
      await v.wait(9600);
      final active = v.overlay.evaluate().length;
      await gesture.up();
      await t.pump();
      expect(active, 0);
      expect(v.controller.seeks, hasLength(1));
      await v.freshDeadline();
      await v.finish();
    },
  );

  testWidgets('P270 tap-to-seek completion restarts paused idle time', (
    t,
  ) async {
    final v = _PausedPlayer(t);
    await v.start();
    await v.wait(7040);
    final track = t.getRect(_seekTrack);
    await t.tapAt(Offset(track.left + track.width * .25, track.center.dy));
    await t.pump();
    expect(v.controller.seeks.single.inMilliseconds, closeTo(30000, 3));
    await v.freshDeadline();
    await v.finish();
  });

  testWidgets(
    'P271 pointer cancellation returns paused transport without a seek',
    (t) async {
      final v = _PausedPlayer(t);
      await v.start();
      await v.wait(7010);
      final gesture = await t.startGesture(t.getCenter(_seekTrack));
      await gesture.moveBy(const Offset(-64, 0));
      await gesture.moveBy(const Offset(-12, 0));
      await t.pump();
      await gesture.cancel();
      await t.pump();
      expect(v.controller.seeks, isEmpty);
      await v.freshDeadline();
      await v.finish();
    },
  );

  testWidgets(
    'P272 clearing metadata before expiry cannot dismiss visible controls',
    (t) async {
      final v = _PausedPlayer(t);
      await v.start();
      await v.wait(6990);
      v.replace(null, 1);
      await t.pump();
      expect(t.widget<PlayerMetadataScrim>(v.metadata).item, isNull);
      await v.wait(1500);
      expect(v.visibility, isEmpty);
      expect(v.gear.hitTestable(), findsOneWidget);
      await v.finish();
    },
  );

  testWidgets(
    'P273 a later unrelated title refresh does not delay the scheduled synopsis',
    (t) async {
      final v = _PausedPlayer(t);
      await v.start();
      await v.wait(7000);
      v.replace(_PausedPlayer.item(title: 'New label'), 1);
      await t.pump();
      await v.wait(649);
      expect(v.overlay, findsNothing);
      await v.wait(1);
      expect(v.title('New label'), findsOneWidget);
      expect(v.visibility, [false]);
      await v.finish();
    },
  );

  testWidgets(
    'P274 changing the entire film does not flash replacement content while visible',
    (t) async {
      final v = _PausedPlayer(t);
      await v.start();
      await v.wait(8100);
      await v.repaint();
      expect(v.overlay, findsOneWidget);
      v.visibility.clear();
      v.replace(_PausedPlayer.item(title: 'Not yet', id: 'film-2'), 2);
      await t.pump();
      expect(v.overlay, findsNothing);
      await v.wait(8100);
      expect(v.title('Not yet'), findsOneWidget);
      await v.finish();
    },
  );
}
