part of 'player_settings_panel_test.dart';

class _ServerSpacingSettings extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings(
    showAnime4kButton: false,
    showResize: false,
    showPlaybackSpeed: false,
  );
}

Rect _paintedChoiceBounds(WidgetTester t, Finder label) {
  final paragraph = t.renderObject<RenderParagraph>(label);
  final text = t.widget<Text>(label).data!;
  final boxes = paragraph.getBoxesForSelection(
    TextSelection(baseOffset: 0, extentOffset: text.length),
  );
  expect(boxes, isNotEmpty);
  return boxes
      .map(
        (box) => MatrixUtils.transformRect(
          paragraph.getTransformTo(null),
          box.toRect(),
        ),
      )
      .reduce((a, b) => a.expandToInclude(b));
}

Finder _serverInk(Finder label) =>
    find.ancestor(of: label, matching: find.byType(InkWell)).first;

double _rtlPlayGap(WidgetTester t, Finder label) {
  final icon = find.descendant(
    of: _serverInk(label),
    matching: find.byIcon(Icons.play_circle_outline_rounded),
  );
  final painted = _paintedChoiceBounds(t, label);
  return t.getRect(icon).left - painted.right;
}

void _registerServerIconSpacing() {
  testWidgets('phone-shaped player gear puts painted server names by Play', (
    tester,
  ) async {
    const current = StreamResult(
      url: 'fixture:pd',
      source: 'PD',
      quality: '1080p',
    );
    const mirror = StreamResult(
      url: 'fixture:mf2',
      source: 'MF2',
      quality: '1080p',
    );
    const other = StreamResult(
      url: 'fixture:st',
      source: 'ST',
      quality: '1080p',
    );
    final controller = _RouteController(initial: current);
    await _openPlayerQuality(
      tester,
      controller,
      viewport: const Size(926, 428),
      settings: _ServerSpacingSettings.new,
    );
    controller.choices.complete([current, mirror, other]);
    await tester.pumpAndSettle();
    expect(find.text('1080p'), findsOneWidget);
    expect(find.text('الجودة'), findsOneWidget);
    expect(controller.reads, 1);
    expect(find.byIcon(Icons.radio_button_checked_rounded), findsOneWidget);

    final gaps = <double>[];
    for (final name in ['PD', 'MF2', 'ST']) {
      final label = find.text(name);
      expect(Directionality.of(tester.element(label)), TextDirection.rtl);
      expect(tester.widget<Text>(label).textDirection, TextDirection.ltr);
      gaps.add(_rtlPlayGap(tester, label));
      final speech = tester.getSemantics(label).getSemanticsData();
      expect(speech.label, contains('$name, 1080p'));
      expect(speech.hasAction(ui.SemanticsAction.tap), isTrue);
    }
    debugPrint('SERVER_GAP_PHONE PD/MF2/ST=$gaps');

    // Tapping the vacant trailing side still chooses exactly the same server.
    final mirrorRow = tester.getRect(_serverInk(find.text('MF2')));
    expect(mirrorRow.height, greaterThanOrEqualTo(48));
    await tester.tapAt(Offset(mirrorRow.left + 6, mirrorRow.center.dy));
    await tester.pumpAndSettle();
    expect(controller.switched, [same(mirror)]);
    expect(tester.takeException(), isNull);
    expect(gaps, everyElement(inInclusiveRange(3.5, 6.5)));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'mixed-script duplicate names keep adjacent icons and trailing badges',
    (tester) async {
      const name = 'السيرفر العربي Anime HD';
      final chosen = <int>[];
      await tester.binding.setSurfaceSize(const Size(350, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(1.7)),
            child: child!,
          ),
          home: Scaffold(
            body: PlayerLtr(
              child: Center(
                child: PlayerSettingsPanel(
                  showAnime4k: false,
                  anime4kMode: Anime4kMode.off,
                  onAnime4kMode: (_) {},
                  showResize: false,
                  resizeIndex: 0,
                  resizeLabels: const [],
                  onResize: (_) {},
                  showSpeed: false,
                  speed: 1,
                  maxSpeed: 3,
                  onSpeed: (_) {},
                  qualityLabel: '1080p',
                  loadQualityChoices: () async => [
                    for (var i = 0; i < 2; i++)
                      PlayerPanelChoice(
                        label: name,
                        sectionLabel: '1080p',
                        selected: i == 0,
                        onTap: () => chosen.add(i),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('الجودة'));
      await tester.pumpAndSettle();
      final gaps = <double>[];
      for (var i = 0; i < 2; i++) {
        final label = find.text(name).at(i);
        await tester.ensureVisible(label);
        await tester.pumpAndSettle();
        final ink = _serverInk(label);
        final ordinal = find.descendant(
          of: ink,
          matching: find.text('${i + 1}'),
        );
        expect(tester.widget<Text>(label).textDirection, TextDirection.rtl);
        // Trailing badges retain their own part of the full-width row even
        // when this mixed-script label wraps with enlarged text.
        expect(
          tester.getRect(ordinal).right,
          lessThan(tester.getRect(label).left),
        );
        final announced = tester.getSemantics(label).getSemanticsData();
        expect(announced.label, contains('$name, ${i + 1}, 1080p'));
        expect(announced.hasAction(ui.SemanticsAction.tap), isTrue);
        gaps.add(_rtlPlayGap(tester, label));
      }
      debugPrint('SERVER_GAP_MIXED raised text=$gaps');
      expect(find.byIcon(Icons.radio_button_checked_rounded), findsOneWidget);
      expect(chosen, isEmpty);
      expect(tester.takeException(), isNull);
      expect(gaps, everyElement(inInclusiveRange(3.5, 6.5)));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
