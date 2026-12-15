part of 'player_controls_clock_test.dart';

class _ChangingCatalogue extends _NavigationController {
  bool failLoad = false;
  Episode? lastLoaded;
  Episode? previousChoice;
  Episode? storyChoice;

  @override
  Episode? get previousEpisode => previousChoice ?? super.previousEpisode;

  @override
  Episode? get nextStoryEpisodeOrNull =>
      storyChoice ?? super.nextStoryEpisodeOrNull;

  @override
  Future<void> loadEpisode(Episode ep, {StreamResult? selectedSource}) async {
    if (failLoad) throw StateError('offline:private-source');
    lastLoaded = ep;
    await super.loadEpisode(ep, selectedSource: selectedSource);
  }

  void replace(List<Episode> episodes) {
    multimediaItem = multimediaItem!.copyWith(episodes: episodes);
    publishTitle('A refreshed collection');
  }
}

void _registerEpisodeHandoffs() {
  for (final (code, scenario) in [
    ('P045', 'failed source lookup offers a clean retry'),
    ('P046', 'a lookup rejected after player disposal stays silent'),
    ('P047', 'another route above the player owns the result'),
    ('P048', 'removed previous episode cannot receive source credentials'),
    ('P049', 'reclassified filler changes the story destination'),
    ('P050', 'failed load reports only a localized playback error'),
    ('P051', 'obsolete lookup failure after a source restart is ignored'),
    ('P052', 'same URL uses the refreshed episode metadata'),
    ('P053', 'cancelling a slow source picker restores visible transport'),
  ]) {
    testWidgets('$code $scenario', (tester) async {
      final player = mk.Player(platformPlayer: _FixtureMediaKit());
      final controller = _ChangingCatalogue();
      late _ChoiceLauncher launcher;
      final visibility = <bool>[];
      const selection = StreamResult(url: 'picked:original', source: 'fixture');
      try {
        await _mount(
          tester,
          player,
          controller,
          tv: true,
          onVisibilityChanged: visibility.add,
          routeLauncher: (ref) => launcher = _ChoiceLauncher(ref),
        );
        final view = find.byType(AnimeWitcherPlayerControls);
        final context = tester.element(view);
        final container = ProviderScope.containerOf(context, listen: false);
        final messages = container.read(notificationServiceProvider);
        final l10n = AppLocalizations.of(context)!;
        tester.state<AnimeWitcherPlayerControlsState>(view).showControls();
        if (code == 'P049') controller.publishNextEpisode(true, 4);
        await tester.pumpAndSettle();
        final button = code == 'P049'
            ? find.descendant(
                of: find.byType(NextEpisodeOverlay),
                matching: find.textContaining('Journey 5'),
              )
            : find.byTooltip('السابق');
        expect(button.hitTestable(), findsOneWidget);
        visibility.clear();
        await tester.tap(button);
        await tester.pump();
        expect(launcher.returns, hasLength(1));
        final pending = launcher.returns.single;
        switch (code) {
          case 'P045':
            pending.completeError(StateError('offline:private-source'));
            await tester.pump();
            expect(messages.toasts.single.message, l10n.playbackError);
            await tester.tap(button);
            await tester.pump();
            expect(launcher.returns, hasLength(2));
            launcher.returns.last.complete(selection);
            await tester.pump();
            expect(controller.opened, [
              (_sampleEpisodes[1].url, selection.url),
            ]);
          case 'P046':
            await tester.pumpWidget(const SizedBox.shrink());
            pending.completeError(StateError('closed'));
            await tester.pump();
            expect(messages.toasts, isEmpty);
          case 'P047':
            final navigator = Navigator.of(context);
            unawaited(
              navigator.push<void>(
                MaterialPageRoute(
                  builder: (_) => const Scaffold(body: Text('Other route')),
                ),
              ),
            );
            await tester.pumpAndSettle();
            pending.complete(selection);
            await tester.pump();
            expect(controller.opened, isEmpty);
            navigator.pop();
            await tester.pumpAndSettle();
          case 'P048':
            controller.previousChoice = _sampleEpisodes[0];
            controller.replace([..._sampleEpisodes]..removeAt(1));
            await tester.pump();
            pending.complete(selection);
            await tester.pump();
            expect(controller.opened, isEmpty);
          case 'P049':
            controller.storyChoice = _sampleEpisodes[5];
            controller.replace(
              [..._sampleEpisodes]
                ..[4] = _sampleEpisodes[4].copyWith(isFiller: true),
            );
            await tester.pump();
            pending.complete(selection);
            await tester.pump();
            expect(controller.opened, isEmpty);
          case 'P050':
            controller.failLoad = true;
            pending.complete(selection);
            await tester.pump();
            expect(messages.toasts.single.message, l10n.playbackError);
            expect(controller.opened, isEmpty);
          case 'P051':
            controller.renewSource();
            await tester.pump();
            pending.completeError(StateError('stale'));
            await tester.pump();
            expect(messages.toasts, isEmpty);
          case 'P052':
            final replacement = _sampleEpisodes[1].copyWith(
              name: 'New episode title',
            );
            controller.previousChoice = replacement;
            controller.replace([..._sampleEpisodes]..[1] = replacement);
            await tester.pump();
            pending.complete(selection);
            await tester.pump();
            expect(controller.lastLoaded?.name, replacement.name);
          case 'P053':
            await tester.pump(const Duration(seconds: 5));
            pending.complete(null);
            await tester.pumpAndSettle();
            expect(button.hitTestable(), findsOneWidget);
            expect(visibility, isNot(contains(false)));
            await tester.pump(const Duration(seconds: 5));
            expect(visibility, contains(false));
        }
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 2));
        await player.dispose();
      }
    });
  }
}
