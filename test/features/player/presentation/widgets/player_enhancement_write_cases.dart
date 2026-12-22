part of 'player_controls_clock_test.dart';

// The real notifier saves to a repository before publishing the chosen
// value. Resolve that write by hand, never from a real storage backend.
class _SlowEnhancements extends _Settings {
  final levels = <AdaptiveLines>[];
  final modes = <Anime4kMode>[];
  final firstLine = Completer<void>();
  final firstMode = Completer<void>();

  @override
  Future<void> setAdaptiveLines(AdaptiveLines value) async {
    levels.add(value);
    if (levels.length == 1) await firstLine.future;
    await super.setAdaptiveLines(value);
  }

  @override
  Future<void> setAnime4kMode(Anime4kMode mode) async {
    modes.add(mode);
    if (modes.length == 1) await firstMode.future;
    await super.setAnime4kMode(mode);
  }
}

void _registerEnhancementWrites() {
  for (final (code, scenario) in [
    ('P100', 'a short mode chip accepts a tap near its upper edge'),
    ('P101', 'the system motion setting stops animated pill repaints'),
    ('P102', 'selecting the already stored line setting avoids a write'),
    ('P103', 'tapping the same pending line level does not duplicate work'),
    ('P104', 'returning to Off supersedes a slower first level'),
    ('P105', 'an intermediate slider choice does not reach storage'),
    ('P106', 'an outdated failed choice does not show a stale warning'),
    ('P107', 'the current failed choice can be retried by selecting it again'),
    ('P108', 'a pending base mode never delays independent line strength'),
    ('P109', 'a mode change can finish while a line choice is pending'),
  ]) {
    testWidgets('$code $scenario', (tester) async {
      await tester.binding.setSurfaceSize(const Size(844, 390));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      if (code == 'P101') {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
      }
      final player = mk.Player(platformPlayer: _FixtureMediaKit());
      final settings = _SlowEnhancements();
      try {
        await _mount(
          tester,
          player,
          _Controller(),
          settings: settings,
          showFeedback: code == 'P106' || code == 'P107',
        );
        await tester.tapAt(const Offset(160, 154));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('playerSettingsButton')),
        );
        await tester.pumpAndSettle();
        final panel = find.byType(PlayerSettingsPanel);
        final prefs = ProviderScope.containerOf(
          tester.element(panel),
          listen: false,
        );
        PlayerSettings current() =>
            prefs.read(playerSettingsProvider).requireValue;
        Finder line(AdaptiveLines level) =>
            find.descendant(of: panel, matching: find.byKey(ValueKey(level)));
        Finder mode(Anime4kMode value) =>
            find.descendant(of: panel, matching: find.byKey(ValueKey(value)));
        Future<void> choose(Finder option) async {
          await tester.ensureVisible(option);
          await tester.pumpAndSettle();
          await tester.tap(option.hitTestable());
          await tester.pumpAndSettle();
        }

        final strong = line(AdaptiveLines.strong);
        final light = line(AdaptiveLines.light);
        final b = mode(Anime4kMode.b);
        final feedback = find.descendant(
          of: find.byType(M3ToastOverlay),
          matching: find.text('تعذّر حفظ اختيارك.'),
        );
        switch (code) {
          case 'P100':
            await tester.ensureVisible(b);
            await tester.pumpAndSettle();
            final rect = tester.getRect(b);
            debugPrint('P100 area=$rect');
            await tester.tapAt(rect.center - const Offset(0, 21));
            await tester.pumpAndSettle();
            expect(settings.modes, [Anime4kMode.b]);
            expect(rect.shortestSide, greaterThanOrEqualTo(44));
            settings.firstMode.complete();
            await tester.pumpAndSettle();
            expect(current().anime4kEnabled, isTrue);
          case 'P101':
            final pills = find.descendant(
              of: panel,
              matching: find.byType(AnimatedContainer),
            );
            final animated = tester
                .widgetList<AnimatedContainer>(pills)
                .where((pill) => pill.duration != Duration.zero);
            expect(animated, isEmpty);
          case 'P102':
            await choose(line(AdaptiveLines.off));
            expect(settings.levels, isEmpty);
          case 'P103':
            await choose(strong);
            await choose(strong);
            settings.firstLine.complete();
            await tester.pumpAndSettle();
            expect(settings.levels, [AdaptiveLines.strong]);
            expect(current().adaptiveLines, AdaptiveLines.strong);
          case 'P104':
            await choose(strong);
            await choose(line(AdaptiveLines.off));
            settings.firstLine.complete();
            await tester.pumpAndSettle();
            expect(current().adaptiveLines, AdaptiveLines.off);
            expect(settings.levels, [AdaptiveLines.strong, AdaptiveLines.off]);
          case 'P105':
            await choose(strong);
            await choose(line(AdaptiveLines.medium));
            await choose(light);
            settings.firstLine.complete();
            await tester.pumpAndSettle();
            expect(settings.levels, [
              AdaptiveLines.strong,
              AdaptiveLines.light,
            ]);
            expect(current().adaptiveLines, AdaptiveLines.light);
          case 'P106':
            await choose(strong);
            await choose(light);
            settings.firstLine.completeError(StateError('superseded'));
            await tester.pumpAndSettle();
            expect(current().adaptiveLines, AdaptiveLines.light);
            expect(feedback, findsNothing);
            expect(prefs.read(notificationServiceProvider).toasts, isEmpty);
          case 'P107':
            await choose(strong);
            settings.firstLine.completeError(StateError('retry'));
            await tester.pumpAndSettle();
            expect(feedback, findsOneWidget);
            final warning = prefs
                .read(notificationServiceProvider)
                .toasts
                .single;
            expect(warning.type, ToastType.error);
            expect(find.byType(SnackBar), findsNothing);
            expect(current().adaptiveLines, AdaptiveLines.off);
            expect(settings.levels, [AdaptiveLines.strong]);
            await tester.pump(warning.duration);
            await tester.pumpAndSettle();
            expect(feedback, findsNothing);
            await choose(strong);
            expect(current().adaptiveLines, AdaptiveLines.strong);
            expect(settings.levels, [
              AdaptiveLines.strong,
              AdaptiveLines.strong,
            ]);
          case 'P108':
            await choose(b);
            await choose(light);
            settings.firstLine.complete();
            await tester.pumpAndSettle();
            expect(current().adaptiveLines, AdaptiveLines.light);
            expect(current().anime4kEnabled, isFalse);
            settings.firstMode.complete();
            await tester.pumpAndSettle();
            expect(current().anime4kMode, Anime4kMode.b);
            expect(current().adaptiveLines, AdaptiveLines.light);
          case 'P109':
            await choose(strong);
            await choose(b);
            settings.firstMode.complete();
            await tester.pumpAndSettle();
            expect(current().anime4kMode, Anime4kMode.b);
            expect(current().adaptiveLines, AdaptiveLines.off);
            settings.firstLine.complete();
            await tester.pumpAndSettle();
            expect(current().adaptiveLines, AdaptiveLines.strong);
        }
        expect(tester.takeException(), isNull);
      } finally {
        if (!settings.firstLine.isCompleted) settings.firstLine.complete();
        if (!settings.firstMode.isCompleted) settings.firstMode.complete();
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
      }
    });
  }
}
