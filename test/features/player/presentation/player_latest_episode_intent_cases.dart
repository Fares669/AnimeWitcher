part of 'player_nonblocking_start_test.dart';

class _EpisodeChoicePlayback extends _SilentRoutePlayback {
  final manualResults = <bool>[];

  @override
  Future<bool> switchToSource(StreamResult source) async {
    final switched = await super.switchToSource(source);
    manualResults.add(switched);
    return switched;
  }
}

class _EpisodeChoiceArchive extends _Files {
  _EpisodeChoiceArchive(this.next) {
    saved = false;
  }

  final Episode next;
  final lookup = Completer<File?>();
  final requests = <Episode>[];

  @override
  Future<File?> resolveEpisodeFileForPlayback(
    MultimediaItem item, {
    Episode? episode,
  }) {
    if (!samePlaybackEpisode(episode, next)) {
      return super.resolveEpisodeFileForPlayback(item, episode: episode);
    }
    requests.add(episode!);
    return lookup.future;
  }
}

class _EpisodeChoiceHistory extends _HistoryRepository {
  _EpisodeChoiceHistory(this.next);

  final Episode next;
  static const nextPosition = 12000;

  @override
  int getEpisodePosition(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => url == next.url && season == next.season && episode == next.episode
      ? nextPosition
      : position;

  @override
  ({int position, int duration}) getEpisodeTimeline(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => (
    position: getEpisodePosition(
      url,
      mainUrl: mainUrl,
      season: season,
      episode: episode,
    ),
    duration: 60000,
  );
}

Future<void> _exerciseLatestEpisodeIntent({
  required WidgetTester tester,
  required ProviderContainer scope,
  required _EpisodeChoicePlayback playback,
  required _Catalog catalog,
  required Episode episode,
  required Episode next,
  required _EpisodeChoiceArchive archive,
  required File previousServer,
  required File savedNext,
  required String manualLink,
  required Completer<List<StreamResult>> pendingManual,
  required bool wide,
  required _StartupSettingsRepository settings,
  required Key entry,
  required Key boundary,
  required Future<void> Function(bool Function()) pumpBackendUntil,
}) async {
  final screenFinder = find.byType(PlayerScreen);
  final screen = tester.element(screenFinder);
  final route = ModalRoute.of(screen)!;
  await pumpBackendUntil(
    () =>
        playback.hasInitializedPlayer &&
        playback.currentState.errorMessage != null,
  );
  final startupError = playback.currentState.errorMessage;
  expect(startupError, isNotNull);
  expect(find.text(startupError!).hitTestable(), findsOneWidget);
  final native = playback.player;
  final preferences = scope.read(generalSettingsProvider);
  final journal = scope.read(watchHistoryProvider.notifier) as _History;
  final openedPaths = <String>[];
  final opens = native.stream.playlist.listen((playlist) {
    if (playlist.medias.length != 1) return;
    final uri = playlist.medias.single.uri;
    if (openedPaths.isEmpty || openedPaths.last != uri) openedPaths.add(uri);
  });
  final shot = 'episode-latest-choice-${wide ? 'wide' : 'phone'}';

  try {
    expect(catalog.sourceRequests, [episode.url]);
    expect(catalog.extractions, isEmpty);
    expect(journal.openedEpisodes, [episode.url]);
    expect(route.isCurrent, isTrue);
    expect(native.state.playlist.medias, isEmpty);
    catalog.choices = [
      StreamResult(url: manualLink, source: 'Second', requiresResolution: true),
    ];
    final gear = find.byKey(const Key('playerSettingsButton')).hitTestable();
    expect(gear, findsOneWidget);
    await tester.tap(gear);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    final server = find.text('Second').hitTestable();
    await pumpBackendUntil(() => server.evaluate().isNotEmpty);
    expect(server, findsOneWidget);
    await tester.tap(server);
    await tester.pump();
    expect(catalog.extractions, [manualLink]);
    expect(catalog.sourceRequests, [episode.url, episode.url]);
    expect(pendingManual.isCompleted, isFalse);

    final card = find
        .byWidgetPredicate(
          (widget) =>
              widget is EpisodeCard &&
              samePlaybackEpisode(widget.episode, next),
        )
        .hitTestable();
    expect(card, findsOneWidget);
    await tester.tap(card);
    await tester.pump();
    expect(archive.requests, [next]);
    expect(archive.lookup.isCompleted, isFalse);
    expect(playback.currentEpisode, episode);
    if (wide) {
      pendingManual.completeError(StateError('fixture server refused'));
    } else {
      pendingManual.complete([
        StreamResult(url: previousServer.path, source: 'Second'),
      ]);
    }
    await pumpBackendUntil(() => playback.manualResults.length == 1);
    expect(playback.manualResults, hasLength(1));
    expect(archive.lookup.isCompleted, isFalse);
    await tester.pump(const Duration(milliseconds: 240));
    final pendingOpen = List.of(openedPaths);
    final pendingGesture = scope.read(playerGestureHandlerProvider);
    final staleError =
        pendingGesture.showOSD &&
        pendingGesture.osdLabel ==
            (wide
                ? 'This source could not be played'
                : 'تعذر تشغيل هذا المصدر');
    await captureArabicSurface(tester, boundary, '$shot-pending');

    archive.lookup.complete(savedNext);
    await pumpBackendUntil(
      () =>
          playback.hasConfirmedPlaybackFrame &&
          playback.currentEpisode == next &&
          native.state.position.inMilliseconds >= 11500,
    );
    await tester.pump(const Duration(milliseconds: 240));
    await captureArabicSurface(tester, boundary, '$shot-ready');
    final resumed = native.state.position.inMilliseconds;
    debugPrintSynchronously(
      'LATEST_EPISODE wide=$wide oldResult=${playback.manualResults.single} '
      'openedBeforeLookup=${pendingOpen.map((p) => p.split('/').last).toList()} '
      'oldError=$staleError active=${playback.currentEpisode?.url} '
      'opened=${openedPaths.map((p) => p.split('/').last).toList()} '
      'position=$resumed journal=${journal.openedEpisodes}',
    );

    expect(pendingOpen, isEmpty);
    expect(staleError, isFalse);
    expect(archive.requests, [next]);
    expect(playback.currentEpisode, next);
    expect(playback.currentState.activeEpisodeUrl, next.url);
    expect(tester.widget<EpisodeCard>(card).isCurrent, isTrue);
    final heading = find.descendant(
      of: find.byKey(const Key('watch-episode-heading')),
      matching: find.text(
        wide ? 'Episode 8: Next Station' : 'حلقة 8: المحطة التالية',
      ),
    );
    expect(heading.hitTestable(), findsOneWidget);
    expect(openedPaths, [savedNext.path]);
    expect(playback.hasConfirmedPlaybackFrame, isTrue);
    expect(native.state.playing, isTrue);
    expect(resumed, closeTo(_EpisodeChoiceHistory.nextPosition, 1400));
    expect(journal.openedEpisodes, [episode.url, next.url]);
    expect(catalog.sourceRequests, [episode.url, episode.url]);
    expect(catalog.extractions, [manualLink]);
    expect(scope.read(generalSettingsProvider), same(preferences));
    expect(settings.sourcePreferenceWrites, isEmpty);
    expect(tester.element(screenFinder), same(screen));
    expect(route.isCurrent, isTrue);
    expect(tester.takeException(), isNull);
  } finally {
    unawaited(opens.cancel());
    if (route.isCurrent &&
        find.byType(AppBackButton).hitTestable().evaluate().isNotEmpty) {
      await tester.tap(find.byType(AppBackButton).hitTestable().first);
      await tester.pump();
      await pumpBackendUntil(
        () => find.byKey(entry).hitTestable().evaluate().isNotEmpty,
      );
      await tester.pump(const Duration(milliseconds: 420));
    }
  }
  expect(find.byKey(entry).hitTestable(), findsOneWidget);
  expect(route.isCurrent, isFalse);
  final watched =
      scope.read(continueWatchingProvider.notifier) as _ContinueWatching;
  expect(watched.savedLastEpisodeUrl, next.url);
  expect(watched.savedSeason, next.season);
  expect(watched.savedEpisode, next.episode);
}
