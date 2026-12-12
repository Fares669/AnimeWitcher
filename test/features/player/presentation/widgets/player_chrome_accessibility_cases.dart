part of 'player_controls_clock_test.dart';

void _registerChromeAccessibility() {
  const revealLabel = 'إظهار عناصر التحكم في المشغّل';
  const concealLabel = 'إخفاء عناصر التحكم في المشغّل';
  const pictureRegion = 'Offline fixture';
  const pauseLabel = 'إيقاف مؤقت';
  final reveal = find.semantics.byLabel(revealLabel);
  final conceal = find.semantics.byLabel(concealLabel);
  final title = find.semantics.byLabel(pictureRegion);
  final pause = find.semantics.byLabel(pauseLabel);
  final shell = find.byType(AnimeWitcherPlayerControls);

  for (final (code, situation) in [
    ('P521', 'hidden picture announces a named Reveal button'),
    ('P522', 'activating Reveal opens the controls exactly once'),
    ('P523', 'fading desktop chrome stops announcing its title immediately'),
    ('P524', 'expired TV chrome stops announcing unavailable Pause'),
    ('P525', 'visible picture no longer has an unnamed full-frame Tap'),
    ('P526', 'finger taps still show and hide the controls'),
    ('P527', 'blocking state only announces its own status'),
    ('P528', 'visible transport keeps its named Pause action'),
    ('P529', 'the named Hide action returns to a usable picture'),
    ('P530', 'overlay keeps the mounted chrome and hides the picture action'),
  ]) {
    testWidgets('$code $situation', (tester) async {
      final player = mk.Player(platformPlayer: _FixtureMediaKit());
      final controller = _Controller();
      final visibility = <bool>[];
      final handle = tester.ensureSemantics();
      try {
        await _mount(
          tester,
          player,
          controller,
          tv: code == 'P524',
          onVisibilityChanged: visibility.add,
        );
        final view = tester.state<AnimeWitcherPlayerControlsState>(shell);
        view.hideControls();
        await tester.pumpAndSettle();
        visibility.clear();

        Future<void> show() async {
          view.showControls();
          await tester.pumpAndSettle();
          expect(pause, findsOne);
        }

        void expectMidFade() {
          final opacity = find
              .descendant(
                of: find.byType(PlayerChromeFade),
                matching: find.byType(FadeTransition),
              )
              .first;
          expect(
            tester.widget<FadeTransition>(opacity).opacity.value,
            inExclusiveRange(0, 1),
          );
        }

        switch (code) {
          case 'P521':
            debugPrint('CHROME521 reveal=${reveal.evaluate().length}');
            expect(reveal, findsOne);
            final data = reveal.evaluate().single.getSemanticsData();
            expect(data.flagsCollection.isButton, isTrue);
            expect(data.hasAction(ui.SemanticsAction.tap), isTrue);
            expect(pause, findsNothing);
          case 'P522':
            if (reveal.evaluate().isNotEmpty) {
              // An already-queued duplicate belongs to the displayed Show
              // action, not the opposite action on the next visual frame.
              tester.semantics.tap(reveal);
              tester.semantics.tap(reveal);
            }
            await tester.pumpAndSettle();
            debugPrint('CHROME522 visibleEvents=$visibility');
            expect(visibility, [true]);
            expect(pause, findsOne);
            expect(reveal, findsNothing);
          case 'P523':
            await show();
            expect(title, findsOne);
            view.hideControls();
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 60));
            expect(
              tester
                  .widget<PlayerChromeFade>(find.byType(PlayerChromeFade))
                  .visible,
              isFalse,
            );
            expect(find.text(pictureRegion), findsOneWidget);
            expectMidFade();
            debugPrint('CHROME523 fadingTitle=${title.evaluate().length}');
            expect(title, findsNothing);
          case 'P524':
            await show();
            // The real three-second deadline fires before the outgoing paint
            // has faded; do not call the manual hide path for this witness.
            await tester.pump(const Duration(seconds: 3));
            await tester.pump(const Duration(milliseconds: 60));
            expect(find.byType(PlayerPlayPauseButton), findsOneWidget);
            expect(
              tester
                  .widget<PlayerChromeFade>(find.byType(PlayerChromeFade))
                  .visible,
              isFalse,
            );
            expectMidFade();
            debugPrint('CHROME524 expiredPause=${pause.evaluate().length}');
            expect(pause, findsNothing);
          case 'P525':
            await show();
            final bounds = tester.getSize(shell);
            final unnamed = find.semantics.byPredicate(
              (node) =>
                  node.rect.size == bounds &&
                  node.label.isEmpty &&
                  node.getSemanticsData().hasAction(ui.SemanticsAction.tap),
            );
            debugPrint(
              'CHROME525 unnamedFullFrameTap=${unnamed.evaluate().length}',
            );
            expect(unnamed, findsNothing);
          case 'P526':
            await tester.tapAt(_showPoint);
            await tester.pumpAndSettle();
            expect(pause, findsOne);
            await tester.tapAt(_hidePoint);
            await tester.pumpAndSettle();
            expect(pause, findsNothing);
            expect(visibility, [true, false]);
          case 'P527':
            controller.phase(
              const PlaybackUiPhase(
                kind: PlaybackUiPhaseKind.switchingEngine,
                fullscreenBlocking: true,
              ),
            );
            await tester.pump();
            final message = find.semantics.byLabel('جارٍ تبديل محرك التشغيل');
            expect(message, findsOne);
            expect(
              message.evaluate().single.flagsCollection.isLiveRegion,
              isTrue,
            );
            expect(reveal, findsNothing);
            expect(pause, findsNothing);
          case 'P528':
            await show();
            expect(reveal, findsNothing);
            expect(
              pause.evaluate().single.getSemanticsData().hasAction(
                ui.SemanticsAction.tap,
              ),
              isTrue,
            );
          case 'P529':
            await show();
            visibility.clear();
            final before = conceal.evaluate().firstOrNull;
            if (before != null) tester.semantics.tap(conceal);
            await tester.pumpAndSettle();
            debugPrint('CHROME529 visibleEvents=$visibility');
            expect(visibility, [false]);
            expect(pause, findsNothing);
            expect(reveal, findsOne);
            expect(reveal.evaluate().single.id, before?.id);
          case 'P530':
            // Supplemental retained-state check for the semantic target's
            // stable Stack slot; this is not an extra counted ledger row.
            await show();
            final fade = find.byType(PlayerChromeFade);
            final before = tester.state(fade);
            view.toggleSettingsPanel();
            await tester.pumpAndSettle();
            expect(find.byType(PlayerSettingsPanel), findsOneWidget);
            expect(tester.state(fade), same(before));
            expect(reveal, findsNothing);
            expect(conceal, findsNothing);
            view.closeSettingsPanel();
            await tester.pumpAndSettle();
            expect(tester.state(fade), same(before));
            expect(conceal, findsOne);
        }
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
        handle.dispose();
      }
    });
  }
}
