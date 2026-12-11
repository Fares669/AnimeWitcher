part of 'player_controls_clock_test.dart';

void _registerLoadingJourneys() {
  for (final (caseId, condition) in [
    (34, 'accessible loading status'),
    (35, 'phase changes in place'),
    (36, 'error stops spinning with Back available'),
    (37, 'remote activates Back during loading'),
    (38, 'remote returns to Play after loading'),
    (39, 'runtime buffering keeps the visible transport'),
    (40, 'hidden transport stays hidden across loading'),
    (41, 'large text status clears the header and cutouts'),
    (42, 'reduce motion does not spin indefinitely'),
    (43, 'a blocking transition interrupts held picture input'),
    (44, 'a numeric shortcut cannot jump a still-opening source'),
  ]) {
    testWidgets('P0$caseId player $condition', (tester) async {
      final source = _FixtureMediaKit();
      final player = mk.Player(platformPlayer: source);
      final controller = _Controller();
      final root = FocusNode(debugLabel: 'loading test root');
      final controls = find.byType(AnimeWitcherPlayerControls);
      final bar = find.byType(PlayerBottomBar);
      final back = find.byType(AppBackButton);
      final spinner = find.byType(CircularProgressIndicator);
      final opening = find.text('جارٍ فتح مصدر التشغيل');
      var backActions = 0;
      if (caseId == 42) {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
      }
      if (caseId == 41) {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(480, 280);
        tester.view.viewPadding = const FakeViewPadding(
          top: 22,
          bottom: 16,
          left: 18,
          right: 12,
        );
        tester.view.padding = tester.view.viewPadding;
        tester.platformDispatcher.textScaleFactorTestValue = 2.4;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetViewPadding);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      }
      try {
        await _mount(
          tester,
          player,
          controller,
          tv: caseId < 41,
          rootFocus: root,
          onBack: () => backActions++,
        );
        if (caseId == 41) {
          controller.publishTitle(
            'تفاصيل المصدر الذي يتغير بينما ينتظر المشاهد بداية الحلقة',
          );
        }
        final view = tester.state<AnimeWitcherPlayerControlsState>(controls);
        if (caseId == 40) {
          view.hideControls();
          await tester.pump(const Duration(milliseconds: 350));
        }
        final play = find.byType(PlayerPlayPauseButton);
        FocusNode? playFocus() =>
            tester.widget<PlayerPlayPauseButton>(play).focusNode;
        if (caseId == 39) {
          final playNode = playFocus();
          expect(playNode?.hasPrimaryFocus, isTrue);
          controller.phase(
            const PlaybackUiPhase(kind: PlaybackUiPhaseKind.bufferingRuntime),
          );
          await tester.pump();
          expect(playFocus(), same(playNode));
          expect(playNode?.hasPrimaryFocus, isTrue);
          expect(opening, findsNothing);
          expect(bar.hitTestable(), findsOneWidget);
          return;
        }

        final container = ProviderScope.containerOf(
          tester.element(controls),
          listen: false,
        );
        if (caseId == 43) {
          container.read(playerGestureHandlerProvider.notifier).isDesktop =
              false;
          final input = await tester.startGesture(const Offset(165, 205));
          await input.moveBy(const Offset(30, 0));
          await tester.pump();
          await input.moveBy(const Offset(40, 0));
          await tester.pump();
          expect(
            container.read(playerGestureHandlerProvider).swipeSeekValue,
            isNotNull,
          );
          controller.phase(
            const PlaybackUiPhase(
              kind: PlaybackUiPhaseKind.switchingEngine,
              fullscreenBlocking: true,
            ),
          );
          await tester.pump();
          await input.cancel();
          await tester.pump();
          controller.phase(const PlaybackUiPhase.idle());
          await tester.pump();
          expect(
            container.read(playerGestureHandlerProvider).swipeSeekValue,
            isNull,
          );
          expect(controller.seeks, isEmpty);
          return;
        }
        controller.phase(
          const PlaybackUiPhase(
            kind: PlaybackUiPhaseKind.openingSource,
            fullscreenBlocking: true,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        switch (caseId) {
          case 34:
            final labeled = find.bySemanticsLabel('جارٍ فتح مصدر التشغيل');
            expect(labeled, findsOneWidget);
            final node = tester.getSemantics(labeled);
            expect(node.flagsCollection.isLiveRegion, isTrue);
            expect(node.getSemanticsData().value, isEmpty);
          case 35:
            final before = tester.state(spinner);
            expect(opening, findsOneWidget);
            controller.phase(
              const PlaybackUiPhase(
                kind: PlaybackUiPhaseKind.switchingEngine,
                fullscreenBlocking: true,
              ),
            );
            await tester.pump();
            expect(opening, findsNothing);
            expect(find.text('جارٍ تبديل محرك التشغيل'), findsOneWidget);
            expect(tester.state(spinner), same(before));
          case 36:
            controller.phase(
              const PlaybackUiPhase(
                kind: PlaybackUiPhaseKind.error,
                fullscreenBlocking: true,
              ),
            );
            await tester.pump();
            expect(spinner, findsNothing);
            expect(find.text('تعذّر تشغيل المصدر'), findsOneWidget);
            await tester.tap(back);
            expect(backActions, 1);
          case 37:
            expect(
              tester.widget<AppBackButton>(back).focusNode?.hasPrimaryFocus,
              isTrue,
            );
            await tester.sendKeyEvent(LogicalKeyboardKey.enter);
            expect(backActions, 1);
          case 38:
            await tester.pump(const Duration(seconds: 5));
            controller.phase(const PlaybackUiPhase.idle());
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 220));
            expect(bar.hitTestable(), findsOneWidget);
            expect(playFocus()?.hasPrimaryFocus, isTrue);
          case 40:
            controller.phase(const PlaybackUiPhase.idle());
            await tester.pump(const Duration(milliseconds: 250));
            expect(bar.hitTestable(), findsNothing);
            expect(root.hasPrimaryFocus, isTrue);
          case 42:
            expect(spinner, findsNothing);
            expect(opening, findsOneWidget);
            expect(tester.binding.hasScheduledFrame, isFalse);
          case 44:
            view.seekToFraction(.5);
            await tester.pump();
            expect(controller.seeks, isEmpty);
            controller.phase(const PlaybackUiPhase.idle());
            await tester.pump();
            view.seekToFraction(.5);
            expect(controller.seeks, [const Duration(seconds: 9)]);
          case 41:
            expect(opening, findsOneWidget);
            final statusRect = tester.getRect(opening);
            final headerRect = tester.getRect(find.byType(PlayerTopBar));
            expect(statusRect.top, greaterThan(headerRect.bottom));
            expect(statusRect.bottom, lessThanOrEqualTo(280 - 16));
            expect(tester.getRect(back).top, greaterThanOrEqualTo(22));
            expect(tester.takeException(), isNull);
        }
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        root.dispose();
        await player.dispose();
      }
    });
  }
}
