part of 'player_nonblocking_start_test.dart';

Future<void> _exerciseFullscreenStartupEpisodes({
  required WidgetTester tester,
  required ProviderContainer scope,
  required _SilentRoutePlayback playback,
  required _Catalog catalog,
  required Episode episode,
  required Episode next,
  required _EpisodeChoiceArchive archive,
  required File clip,
  required File stale,
  required Completer<List<StreamResult>> pendingAuto,
  required String autoLink,
  required FullscreenStartupEpisodeList scenario,
  required _StartupSettingsRepository settings,
  required Key entry,
  required Key boundary,
  required Future<void> Function(bool Function()) pumpBackendUntil,
}) async {
  final failed = scenario == FullscreenStartupEpisodeList.failed;
  final unavailable = scenario == FullscreenStartupEpisodeList.unavailable;
  final becomesReady = scenario == FullscreenStartupEpisodeList.becomesReady;
  final name = scenario.name;
  final screenFinder = find.byType(PlayerScreen);
  final screen = tester.element(screenFinder);
  final route = ModalRoute.of(screen)!;
  final controls = find.byType(AnimeWitcherPlayerControls);
  final routeBack = find.byKey(entry).hitTestable();
  final gear = find.byKey(const Key('playerSettingsButton')).hitTestable();
  final expand = find.byKey(const Key('episode-fullscreen')).hitTestable();
  final episodesLabel = failed ? 'الحلقات' : 'Episodes';
  final episodesAction = find
      .byWidgetPredicate(
        (widget) =>
            widget is PlayerIconButton && widget.tooltip == episodesLabel,
      )
      .hitTestable();
  final drawer = find.byType(PlayerEpisodesPanel).hitTestable();
  final shot = 'episode-fullscreen-$name';
  final preferences = scope.read(generalSettingsProvider);
  final journal = scope.read(watchHistoryProvider.notifier) as _History;
  bool expanded() =>
      tester.widget<AnimeWitcherPlayerControls>(controls).episodeFullscreen;

  await pumpBackendUntil(
    () =>
        playback.hasInitializedPlayer &&
        (failed
            ? playback.currentState.errorMessage != null
            : catalog.extractions.contains(autoLink)),
  );
  expect(playback.hasInitializedPlayer, isTrue);
  final openedPaths = <String>[];
  final opens = playback.player.stream.playlist.listen((playlist) {
    if (playlist.medias.length != 1) return;
    final path = playlist.medias.single.uri;
    if (openedPaths.isEmpty || openedPaths.last != path) openedPaths.add(path);
  });
  addTearDown(() => unawaited(opens.cancel()));
  expect(playback.currentEpisode, episode);
  expect(playback.hasConfirmedPlaybackFrame, isFalse);
  expect(playback.currentState.uiPhase.fullscreenBlocking, isTrue);
  expect(catalog.sourceRequests, [episode.url]);
  expect(catalog.extractions, failed ? isEmpty : [autoLink]);
  expect(gear, findsOneWidget);
  expect(expand, findsOneWidget);
  expect(episodesAction, findsNothing, reason: 'inline uses the in-page list');
  if (failed) {
    await tester.tap(expand);
  } else {
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_root');
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
  }
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 540));
  expect(expanded(), isTrue);
  expect(route.isCurrent, isTrue);
  expect(gear, findsOneWidget);
  expect(expand, findsOneWidget);
  await captureArabicSurface(tester, boundary, '$shot-startup');

  if (!failed) {
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_root');
    await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 360));
    final shown = playback.currentState.showEpisodeList;
    final painted = drawer.evaluate().isNotEmpty;
    final focus = FocusManager.instance.primaryFocus?.debugLabel;
    await captureArabicSurface(tester, boundary, '$shot-key-pressed');

    if (becomesReady) {
      final shownPanel = tester.element(drawer);
      final panelFocus = FocusManager.instance.primaryFocus;
      pendingAuto.complete([StreamResult(url: clip.path, source: 'First')]);
      await pumpBackendUntil(
        () =>
            playback.hasConfirmedPlaybackFrame &&
            playback.player.state.position.inMilliseconds >= 41500,
      );
      expect(playback.hasConfirmedPlaybackFrame, isTrue);
      expect(playback.player.state.playing, isTrue);
      expect(openedPaths, [clip.path]);
      expect(drawer, findsOneWidget);
      expect(tester.element(drawer), same(shownPanel));
      expect(FocusManager.instance.primaryFocus, same(panelFocus));
      expect(route.isCurrent, isTrue);
      expect(archive.requests, isEmpty);
      expect(
        tester
            .widget<AnimeWitcherPlayerControls>(controls)
            .waitingForEpisodeFrame,
        isFalse,
      );
      final transportFade = find.ancestor(
        of: find.byType(PlayerPlayPauseButton),
        matching: find.byType(PlayerChromeFade),
      );
      expect(transportFade, findsAtLeastNWidgets(1));
      expect(
        tester
            .widgetList<PlayerChromeFade>(transportFade)
            .every((fade) => !fade.visible),
        isTrue,
        reason: 'first duration must not reveal transport behind the drawer',
      );
      await captureArabicSurface(tester, boundary, '$shot-still-open');
    } else if (painted) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<PlayerEpisodesPanel>(),
        isNotNull,
        reason: 'Tab must stay in the visible drawer',
      );
    }

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    if (unavailable) {
      await pumpBackendUntil(() => routeBack.evaluate().isNotEmpty);
      await tester.pump(const Duration(milliseconds: 420));
    } else {
      await tester.pump(const Duration(milliseconds: 360));
    }
    final stillCurrent = route.isCurrent;
    debugPrintSynchronously(
      'FULLSCREEN_EPISODES scenario=$name flag=$shown '
      'drawer=$painted focus=$focus afterFirstBackCurrent=$stillCurrent',
    );
    expect(catalog.sourceRequests, [episode.url]);
    expect(catalog.extractions, [autoLink]);
    expect(archive.requests, isEmpty);
    expect(journal.openedEpisodes, [episode.url]);
    if (unavailable) {
      if (!pendingAuto.isCompleted) pendingAuto.complete(const []);
      expect(shown, isFalse, reason: 'no invisible modal may own Back');
      expect(painted, isFalse);
      expect(routeBack, findsOneWidget);
      expect(route.isCurrent, isFalse);
      return;
    }
    expect(shown, isTrue);
    expect(painted, isTrue, reason: 'E must open a visible drawer');
    expect(focus, startsWith('episodes_panel_'));
    expect(
      route.isCurrent,
      isTrue,
      reason: 'first Escape only closes the drawer',
    );
    expect(playback.currentState.showEpisodeList, isFalse);
    expect(expanded(), isTrue);
    expect(drawer, findsNothing);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_root');
    if (becomesReady) {
      final chromeSettings = scope.read(playerSettingsProvider.notifier);
      await chromeSettings.setShowEpisodes(false);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
      await tester.pump();
      expect(playback.currentState.showEpisodeList, isFalse);
      expect(episodesAction, findsNothing);
      expect(drawer, findsNothing);
      expect(catalog.sourceRequests, [episode.url]);
      await chromeSettings.setShowEpisodes(true);
      await tester.pump();
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
  } else {
    final count = episodesAction.evaluate().length;
    debugPrintSynchronously(
      'FULLSCREEN_EPISODES scenario=failed phoneAction=$count',
    );
    expect(
      episodesAction,
      findsOneWidget,
      reason: 'startup must offer the episode picker',
    );
    await tester.tap(episodesAction);
  }

  await tester.pump();
  await tester.pump(const Duration(milliseconds: 360));
  expect(drawer, findsOneWidget);
  if (becomesReady) {
    final close = MaterialLocalizations.of(tester.element(drawer))
        .closeButtonTooltip;
    await tester.tap(
      find
          .descendant(of: drawer, matching: find.byTooltip(close))
          .hitTestable(),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 360));
    expect(drawer, findsNothing);
    expect(openedPaths, [clip.path]);
    expect(playback.currentEpisode, episode);
    expect(catalog.sourceRequests, [episode.url]);
    expect(catalog.extractions, [autoLink]);
    expect(archive.requests, isEmpty);
    expect(journal.openedEpisodes, [episode.url]);
    await tester.tap(find.byType(AppBackButton).hitTestable().first);
    await tester.pump();
    await pumpBackendUntil(() => routeBack.evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 420));
    expect(routeBack, findsOneWidget);
    expect(route.isCurrent, isFalse);
    expect(tester.takeException(), isNull);
    return;
  }
  if (failed) {
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 360));
    expect(route.isCurrent, isTrue);
    expect(expanded(), isTrue);
    expect(drawer, findsNothing);
    await tester.tap(episodesAction);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 360));
    expect(drawer, findsOneWidget);
  }
  final alternate = find
      .descendant(of: drawer, matching: find.text(next.name))
      .hitTestable();
  expect(alternate, findsOneWidget);
  expect(
    FocusManager.instance.primaryFocus?.debugLabel,
    startsWith('episodes_panel_'),
  );
  expect(
    archive.requests,
    isEmpty,
    reason: 'opening the list must not open a file',
  );
  expect(catalog.sourceRequests, [episode.url]);
  expect(catalog.extractions, failed ? isEmpty : [autoLink]);
  await captureArabicSurface(tester, boundary, '$shot-drawer');
  await tester.tap(alternate);
  await tester.pump();
  expect(archive.requests, [next]);
  expect(playback.currentEpisode, episode);
  expect(archive.lookup.isCompleted, isFalse);
  archive.lookup.complete(clip);
  await pumpBackendUntil(
    () =>
        playback.currentEpisode == next &&
        playback.hasConfirmedPlaybackFrame &&
        playback.player.state.position.inMilliseconds >= 11500,
  );
  if (!pendingAuto.isCompleted) {
    pendingAuto.complete([StreamResult(url: stale.path, source: 'First')]);
  }
  await tester.pump(const Duration(milliseconds: 420));
  expect(playback.currentEpisode, next);
  expect(playback.hasConfirmedPlaybackFrame, isTrue);
  expect(playback.player.state.playlist.medias.single.uri, clip.path);
  expect(openedPaths, [
    clip.path,
  ], reason: 'no retired A or duplicate B may open');
  expect(
    playback.player.state.position.inMilliseconds,
    closeTo(_EpisodeChoiceHistory.nextPosition, 1700),
  );
  expect(catalog.sourceRequests, [episode.url]);
  expect(catalog.extractions, failed ? isEmpty : [autoLink]);
  expect(journal.openedEpisodes, [episode.url, next.url]);
  expect(settings.sourcePreferenceWrites, isEmpty);
  expect(scope.read(generalSettingsProvider), same(preferences));
  expect(tester.element(screenFinder), same(screen));
  expect(expanded(), isTrue);
  expect(route.isCurrent, isTrue);
  expect(drawer, findsNothing);
  await captureArabicSurface(tester, boundary, '$shot-ready');

  await tester.tap(find.byType(AppBackButton).hitTestable().first);
  await tester.pump();
  await pumpBackendUntil(() => routeBack.evaluate().isNotEmpty);
  await tester.pump(const Duration(milliseconds: 420));
  expect(routeBack, findsOneWidget);
  expect(route.isCurrent, isFalse);
  expect(tester.takeException(), isNull);
}
