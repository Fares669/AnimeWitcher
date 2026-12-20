part of 'player_settings_panel_test.dart';

// These cases intentionally exercise the desktop transport, not a mock of it.
class _WindowController extends _RouteController {
  _WindowController(this.series);

  final bool series;
  final seeks = <Duration>[];
  final volumes = <double>[];
  int toggles = 0;

  // A real series can only report a picker after it owns a multimedia item.
  late final _show = MultimediaItem(
    title: 'اختبار المشغّل',
    url: 'fixture-show',
    posterUrl: '',
    contentType: MultimediaContentType.series,
    episodes: [
      for (final number in [1, 2])
        Episode(
          name: 'Episode $number',
          url: 'fixture-episode-$number',
          episode: number,
          season: 1,
        ),
    ],
  );

  @override
  MultimediaItem? get multimediaItem => series ? _show : null;

  @override
  bool get hasEpisodePicker => series;

  @override
  Episode? get currentEpisode => null;

  @override
  Future<void> seekRelative(Duration amount, {bool fast = false}) async {
    seeks.add(amount);
  }

  @override
  Future<void> togglePlayPause() async {
    toggles++;
  }

  @override
  Future<double> setVolumeLevel(double value) async {
    volumes.add(value);
    return value;
  }
}

class _WindowSurface extends _CompactGear {
  _WindowSurface(super.t);
  late _WindowController controls;
  final settings = find.byKey(const ValueKey('playerSettingsButton'));
  final volume = find.descendant(
    of: find.byType(PlayerVolumeControl),
    matching: find.byWidgetPredicate(
      (w) => w is GestureDetector && w.onHorizontalDragUpdate != null,
    ),
  );
  final rewind = find.byTooltip('إرجاع 10 ثوانٍ');
  final advance = find.byTooltip('تقديم 10 ثوانٍ');
  final episodes = find.byTooltip('الحلقات');
  final fullscreen = find.byTooltip('ملء الشاشة');

  Future<void> open(
    double width, {
    double height = 640,
    double scale = 1,
    bool series = false,
    EdgeInsets insets = EdgeInsets.zero,
  }) async {
    session = controls = _WindowController(series);
    await _openPlayerQuality(
      t,
      session,
      viewport: Size(width, height),
      openGear: false,
      openChoices: false,
      theme: ThemeData(
        fontFamily: 'PlaybackReadex',
        platform: TargetPlatform.linux,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xff24354b),
      ),
      overlay: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(scale),
          viewPadding: insets,
          padding: insets,
        ),
        child: RepaintBoundary(key: capture, child: child),
      ),
    );
  }
}

void _registerWindowControls() {
  testWidgets('P247 every action fits at the desktop minimum window size', (
    t,
  ) async {
    final g = _WindowSurface(t);
    await g.open(360, series: true);
    final rect = t.getRect(g.fullscreen);
    debugPrint('P247 fullscreen=$rect');
    expect(rect.right, lessThanOrEqualTo(360));
    await g.finish();
  });

  testWidgets('P248 click on the narrow settings icon opens gear, never seek', (
    t,
  ) async {
    final g = _WindowSurface(t);
    await g.open(410);
    debugPrint(
      'P248 settings=${t.getRect(g.settings)} forward=${t.getRect(g.advance)}',
    );
    await g.snapshot('window');
    await t.tapAt(t.getCenter(g.settings));
    await t.pumpAndSettle();
    expect(g.controls.seeks, isEmpty);
    expect(g.panel, findsOneWidget);
    await g.finish();
  });

  testWidgets('P249 high-volume track click cannot be claimed by rewind', (
    t,
  ) async {
    final g = _WindowSurface(t);
    await g.open(444);
    final rect = t.getRect(g.volume);
    await t.tapAt(Offset(rect.right - 5, rect.center.dy));
    await t.pumpAndSettle();
    debugPrint(
      'P249 volume=$rect writes=${g.controls.volumes} seek=${g.controls.seeks}',
    );
    expect(g.controls.seeks, isEmpty);
    expect(g.controls.volumes, [closeTo(.954, .02)]);
    await g.finish();
  });

  testWidgets('P250 the episode picker has its own pointer target', (t) async {
    final g = _WindowSurface(t);
    await g.open(520, series: true);
    final rect = t.getRect(g.episodes);
    debugPrint('P250 episodes=$rect forward=${t.getRect(g.advance)}');
    expect(g.episodes.hitTestable(), findsOneWidget);
    expect(rect.overlaps(t.getRect(g.advance)), isFalse);
    await g.finish();
  });

  testWidgets('P251 settings remains reachable across live window resizing', (
    t,
  ) async {
    final g = _WindowSurface(t);
    await g.open(1000);
    final focus = Focus.of(
      t.element(
        find.descendant(of: g.settings, matching: find.byType(Icon)).first,
      ),
    );
    focus.requestFocus();
    await t.pumpAndSettle();
    expect(focus.hasPrimaryFocus, isTrue);
    await t.binding.setSurfaceSize(const Size(420, 640));
    await t.pumpAndSettle();
    expect(focus.hasPrimaryFocus, isTrue);
    expect(g.settings.hitTestable(), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(g.panel, findsOneWidget);
    await g.finish();
  });

  testWidgets('P252 large mute key hint is not covered by the rewind control', (
    t,
  ) async {
    final g = _WindowSurface(t);
    await g.open(592, scale: 2.5);
    final hint = t.getRect(find.text('M'));
    debugPrint('P252 mute=$hint rewind=${t.getRect(g.rewind)}');
    expect(hint.overlaps(t.getRect(g.rewind)), isFalse);
    await g.finish();
  });

  testWidgets(
    'P253 transport stays centered on a wide window with three actions',
    (t) async {
      final g = _WindowSurface(t);
      await g.open(1120, series: true);
      expect(
        (t.getCenter(g.advance).dx + t.getCenter(g.rewind).dx) / 2,
        closeTo(560, 1),
      );
      expect(t.getRect(g.volume).overlaps(t.getRect(g.rewind)), isFalse);
      expect(g.episodes.hitTestable(), findsOneWidget);
      await g.finish();
    },
  );

  testWidgets(
    'P254 lower action row leaves both safe insets when width shrinks',
    (t) async {
      final g = _WindowSurface(t);
      await g.open(
        456,
        series: true,
        insets: const EdgeInsets.only(left: 46, right: 50),
      );
      final rect = t.getRect(g.fullscreen);
      debugPrint('P254 fullscreen=$rect safeEnd=406');
      expect(rect.right, lessThanOrEqualTo(406));
      expect(t.getRect(g.volume).left, greaterThanOrEqualTo(46));
      expect(g.fullscreen.hitTestable(), findsOneWidget);
      await g.finish();
    },
  );
  testWidgets(
    'P255 seek shortcut hints are visible and spoken with a font missing arrows',
    (t) async {
      final g = _WindowSurface(t);
      await g.open(960);
      for (final (key, label) in [
        ('←', 'السهم الأيسر'),
        ('→', 'السهم الأيمن'),
      ]) {
        final hint = find.byWidgetPredicate(
          (w) => w is PlayerKeyHint && w.keyName == key,
        );
        expect(hint, findsOneWidget);
        final arrow = find.descendant(of: hint, matching: find.byType(Icon));
        expect(arrow, findsOneWidget);
        expect(t.getSemantics(arrow).getSemanticsData().label, label);
        expect(t.widget<Icon>(arrow).textDirection, TextDirection.ltr);
      }
      await g.finish();
    },
  );

  testWidgets('P256 short desktop at enlarged text retains both seek actions', (
    t,
  ) async {
    final g = _WindowSurface(t);
    await g.open(520, height: 280, scale: 2.15);
    await t.tap(g.advance);
    await t.pumpAndSettle();
    await t.tap(g.rewind);
    await t.pumpAndSettle();
    expect(g.controls.seeks, [
      const Duration(seconds: 10),
      const Duration(seconds: -10),
    ]);
    expect(g.controls.volumes, isEmpty);
    await g.finish();
  });

  testWidgets(
    'P257 phone landscape-sized desktop keeps the volume keyboard path',
    (t) async {
      final g = _WindowSurface(t);
      await g.open(640, height: 320, scale: 2.35);
      final track = Focus.of(t.element(g.volume));
      track.requestFocus();
      await t.pumpAndSettle();
      expect(track.hasPrimaryFocus, isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pumpAndSettle();
      expect(g.controls.volumes, [closeTo(.30, .01)]);
      expect(g.controls.seeks, isEmpty);
      await g.finish();
    },
  );
}
