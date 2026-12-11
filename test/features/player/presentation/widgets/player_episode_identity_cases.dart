part of 'player_controls_clock_test.dart';

// Use the same neighbor functions as the live player. Only the media backend,
// file and source I/O are fake; every action enters via the visible controls.
class _SharedLinkController extends _ChangingCatalogue {
  Episode? nextChoice;
  bool useNavigation = false;

  Episode? neighbor(int offset) => adjacentEpisode(
    episodes: multimediaItem!.episodes,
    currentEpisode: currentEpisode,
    currentEpisodeUrl: currentEpisodeUrl!,
    offset: offset,
  );
  @override
  Episode? get previousEpisode =>
      useNavigation ? neighbor(-1) : super.previousEpisode;
  @override
  Episode? get nextEpisode =>
      useNavigation ? neighbor(1) : nextChoice ?? super.nextEpisode;
  @override
  Episode? get nextStoryEpisodeOrNull => useNavigation
      ? nextStoryEpisode(
          episodes: multimediaItem!.episodes,
          currentEpisode: currentEpisode,
          currentEpisodeUrl: currentEpisodeUrl!,
        )
      : super.nextStoryEpisodeOrNull;
}

void _registerIdentityHandoffs() {
  for (final (code, scenario) in [
    ('P157', 'previous can be tapped from a later season with a recycled link'),
    (
      'P158',
      'Next resolves the current season instead of an older linked episode',
    ),
    ('P159', 'a filler prompt targets the story after the active repeated URL'),
    ('P160', 'the last aliased episode has no phantom Next button'),
    (
      'P161',
      'switching between aliases in one catalogue invalidates cached neighbors',
    ),
    ('P162', 'a replacement season cannot consume a previous-episode source'),
    ('P163', 'a renumbered Next on the same link drops the older choice'),
    (
      'P164',
      'a changed story target sharing a link cannot inherit the selected source',
    ),
    ('P165', 'a removed target no longer reports a late picker failure'),
    (
      'P166',
      'an active-episode change masked by a common URL retires the picker',
    ),
    (
      'P167',
      'a metadata-only current-episode clone does not invalidate a choice',
    ),
    ('P168', 'opposite directions sharing a URL must not be coalesced'),
  ]) {
    testWidgets('$code $scenario', (t) async {
      final player = mk.Player(platformPlayer: _FixtureMediaKit());
      final c = _SharedLinkController();
      final old = _sampleEpisodes[0];
      final prior = _sampleEpisodes[1];
      final current = _sampleEpisodes[2].copyWith(url: old.url, season: 2);
      final filler = _sampleEpisodes[3].copyWith(season: 2);
      final story = _sampleEpisodes[4].copyWith(season: 2);
      if (const {'P157', 'P158', 'P159', 'P160', 'P161'}.contains(code)) {
        c.useNavigation = true;
        c.currentEpisode = code == 'P161' ? old : current;
        c.multimediaItem = c.multimediaItem!.copyWith(
          episodes: [
            old,
            prior,
            current,
            if (code != 'P160') ...[filler, story],
          ],
        );
      }
      if (code == 'P166' || code == 'P167') c.previousChoice = prior;
      if (code == 'P168') {
        c.nextChoice = prior.copyWith(episode: 4);
      }
      late _ChoiceLauncher launcher;
      const selection = StreamResult(url: 'picked:fresh', source: 'fixture');
      try {
        await _mount(
          t,
          player,
          c,
          tv: true,
          routeLauncher: (ref) => launcher = _ChoiceLauncher(ref),
        );
        final view = find.byType(AnimeWitcherPlayerControls);
        final context = t.element(view);
        final container = ProviderScope.containerOf(context, listen: false);
        final l10n = AppLocalizations.of(context)!;
        final messages = container.read(notificationServiceProvider);
        t.state<AnimeWitcherPlayerControlsState>(view).showControls();
        if (code == 'P159' || code == 'P164') c.publishNextEpisode(true, 4);
        if (code == 'P166' || code == 'P167') {
          c.changeEpisode(_sampleEpisodes[2]);
        }
        await t.pumpAndSettle();
        final previous = find.byTooltip('السابق');
        final next = find.byTooltip(l10n.next);
        final skip = find.descendant(
          of: find.byType(NextEpisodeOverlay),
          matching: find.textContaining('Journey 5'),
        );
        if (code == 'P160') {
          expect(next, findsNothing);
          expect(previous.hitTestable(), findsOneWidget);
          return;
        }
        if (code == 'P161') {
          expect(previous, findsNothing);
          c.changeEpisode(current);
          c.publishTitle('Second season');
          await t.pumpAndSettle();
        }
        final button = switch (code) {
          'P158' || 'P163' => next,
          'P159' || 'P164' => skip,
          _ => previous,
        };
        expect(button.hitTestable(), findsOneWidget);
        await t.tap(button);
        if (code == 'P168') await t.tap(next.hitTestable());
        await t.pump();
        if (code == 'P168') {
          expect(launcher.returns, hasLength(2));
          launcher.returns.last.complete(selection);
          await t.pump();
          launcher.returns.first.complete(
            const StreamResult(url: 'picked:stale', source: 'fixture'),
          );
          await t.pump();
          expect(c.opened, [(prior.url, selection.url)]);
          return;
        }
        final destination = switch (code) {
          'P158' || 'P163' => filler,
          'P159' || 'P164' => story,
          _ => prior,
        };
        expect(launcher.episodes, [destination.url]);
        final result = launcher.returns.single;
        switch (code) {
          case 'P162':
            c.previousChoice = prior.copyWith(season: 2);
          case 'P163':
            c.nextChoice = _sampleEpisodes[3].copyWith(episode: 40);
          case 'P164':
            c.storyChoice = story;
          case 'P165':
            c.previousChoice = _sampleEpisodes[0];
            result.completeError(StateError('stale-local-request'));
            await t.pump();
            expect(messages.toasts, isEmpty);
            expect(c.opened, isEmpty);
            return;
          case 'P166':
            c.changeEpisode(_sampleEpisodes[2].copyWith(season: 2));
          case 'P167':
            c.changeEpisode(_sampleEpisodes[2].copyWith(name: 'Retitled'));
        }
        await t.pump();
        result.complete(selection);
        await t.pumpAndSettle();
        if (const {'P162', 'P163', 'P164', 'P166'}.contains(code)) {
          expect(c.opened, isEmpty);
        } else {
          expect(c.opened, [(destination.url, selection.url)]);
        }
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox.shrink());
        await t.pump(const Duration(seconds: 2));
        await player.dispose();
      }
    });
  }
}
