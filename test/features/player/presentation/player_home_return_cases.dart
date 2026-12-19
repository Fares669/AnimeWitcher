part of 'player_nonblocking_start_test.dart';

enum HomeResumeReturn {
  promotion,
  interrupted,
  explicitRestart,
  pendingPromotion,
}

class _HomeReturnCatalog extends HomeData {
  @override
  HomeState build() => const HomeSuccess({});
}

// The real notifier requests storage, then republishes the newly promoted
// record. Only persistence is synthetic; Player events drive these writes.
class _HomeReturnHistory extends _HistoryRepository {
  _HomeReturnHistory({
    required MultimediaItem item,
    required Episode episode,
    required int position,
  }) : workUrl = item.url,
       initialPosition = position,
       rows = [
         HistoryItem(
           item: item.copyWith(
             title: 'المحطة الأولى',
             url: 'fixture://neighbor',
             tmdbId: 45672,
           ),
           position: 12000,
           duration: 60000,
           timestamp: 2,
           lastEpisodeUrl: 'fixture://neighbor/1',
           episode: 1,
           season: 1,
         ),
         HistoryItem(
           item: item,
           position: position,
           duration: 60000,
           timestamp: 1,
           lastEpisodeUrl: episode.url,
           episode: episode.episode,
           season: episode.season,
           episodeTitle: episode.name,
         ),
       ];

  final String workUrl;
  final int initialPosition;
  List<HistoryItem> rows;
  final writes = <(String?, int?, int?, int)>[];

  HistoryItem get selected =>
      rows.singleWhere((row) => row.item.url == workUrl);

  HistoryItem? _entry(String url, String? mainUrl, int? season, int? episode) =>
      rows
          .where(
            (row) =>
                row.lastEpisodeUrl == url &&
                (mainUrl == null || row.item.url == mainUrl) &&
                (season == null || row.season == season) &&
                (episode == null || row.episode == episode),
          )
          .firstOrNull;

  @override
  List<HistoryItem> getContinueWatching() => rows;

  @override
  ({int position, int duration}) getEpisodeTimeline(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) {
    final row = _entry(url, mainUrl, season, episode);
    return (position: row?.position ?? 0, duration: row?.duration ?? 0);
  }

  @override
  int getEpisodePosition(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => _entry(url, mainUrl, season, episode)?.position ?? 0;

  @override
  int getEpisodeDuration(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => _entry(url, mainUrl, season, episode)?.duration ?? 0;

  @override
  Future<void> saveContinueWatchingProgress(
    MultimediaItem item,
    int position,
    int duration, {
    String? lastStreamUrl,
    String? lastEpisodeUrl,
    int? season,
    int? episode,
    String? episodeTitle,
    String? episodeServerName,
    String? episodeServerNumber,
    String? episodePosterUrl,
  }) async {
    writes.add((lastEpisodeUrl, season, episode, position));
    rows = [
      HistoryItem(
        item: item,
        position: position,
        duration: duration,
        timestamp: (rows.firstOrNull?.timestamp ?? 0) + 1,
        lastStreamUrl: lastStreamUrl,
        lastEpisodeUrl: lastEpisodeUrl,
        season: season,
        episode: episode,
        episodeTitle: episodeTitle,
        episodeServerName: episodeServerName,
        episodeServerNumber: episodeServerNumber,
        episodePosterUrl: episodePosterUrl,
      ),
      ...rows.where((row) => row.item.url != item.url),
    ];
  }
}

// Keep the real paused decoder, with a known duration. Hold only the return
// from the recovery pause, immediately before the native resume seek.
class _HoldNativeStartupResume extends _SilentRoutePlayback {
  final awaitingSeek = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> pause({
    bool onlyWhileBackgrounded = false,
    bool forRecovery = false,
  }) async {
    await super.pause(
      onlyWhileBackgrounded: onlyWhileBackgrounded,
      forRecovery: forRecovery,
    );
    if (forRecovery && !awaitingSeek.isCompleted) {
      awaitingSeek.complete();
      await release.future;
    }
  }
}

Future<void> _exerciseNativeHomeReturn(
  WidgetTester tester, {
  required Key boundary,
  required _HomeReturnHistory history,
  required _History journal,
  required List<PlayerRouteExtra> entries,
  required _SilentRoutePlayback Function() playback,
  required Episode expectedEpisode,
  required String expectedFile,
  required String? Function() physicalPath,
  required bool Function() ready,
  required Future<void> Function(String, bool Function()) waitFor,
  required NotificationService notices,
  _HoldNativeStartupResume? startup,
  required bool explicitRestart,
}) async {
  Finder card(String url) => find.byWidgetPredicate(
    (w) => w is ContinueWatchingCard && w.historyItem.item.url == url,
    skipOffstage: false,
  );
  Finder face(String url) => find.descendant(
    of: card(url),
    matching: find.byType(CardFlightSource, skipOffstage: false),
    skipOffstage: false,
  );
  final work = card(history.workUrl);
  final source = face(history.workUrl);
  final neighbor = face('fixture://neighbor');
  final rail = find.byType(PagedRail);
  final screen = Offset.zero & const Size(428, 926);
  final player = find.byType(PlayerScreen);
  final lift = find.byKey(const ValueKey('card-flight-lift'));
  final clip = find.byKey(const ValueKey('card-flight-clip'));
  Rect? currentClip() => clip.evaluate().isEmpty
      ? null
      : tester
            .widget<ClipRRect>(clip)
            .clipper
            ?.getClip(tester.getSize(clip))
            .outerRect;

  await waitFor('Home resume shelf', () => source.evaluate().isNotEmpty);
  await tester.pump(const Duration(milliseconds: 300));
  final sourceNode = tester.renderObject<RenderOpacity>(source);
  final neighborNode = tester.renderObject<RenderOpacity>(neighbor);
  final scroller = tester.widget<PagedRail>(rail).controller!;
  final position = scroller.position;
  final offset = position.pixels;
  final original = tester.getRect(source).intersect(screen);
  final firstSlot = tester.getRect(neighbor).intersect(screen);
  final homeRoute = ModalRoute.of(tester.element(work));
  expect(original.center.dx, lessThan(firstSlot.center.dx));
  expect(history.selected.position, history.initialPosition);
  if (startup != null) {
    await captureArabicSurface(tester, boundary, 'resume-before-opening');
  }
  await tester.tapAt(original.center);
  await waitFor('Exact typed PlayerRoute', () => player.evaluate().isNotEmpty);
  expect(entries.single.episode, expectedEpisode);
  expect(entries.single.progressUrl, expectedEpisode.url);
  expect(journal.openedEpisodes, [expectedEpisode.url]);
  await waitFor(
    'Typed Player opening fully settles',
    () => ModalRoute.of(tester.element(player))?.animation?.isCompleted == true,
  );

  if (startup != null) {
    await waitFor(
      'Real paused file before resume seek',
      () =>
          startup.awaitingSeek.isCompleted &&
          physicalPath() == expectedFile &&
          playback().player.state.duration >= const Duration(seconds: 30),
    );
    final clock = playback().player.state;
    expect(clock.position, Duration.zero);
    expect(clock.playing, isFalse);
    expect(playback().hasConfirmedPlaybackFrame, isFalse);
    await captureArabicSurface(tester, boundary, 'resume-held-before-seek');
  } else {
    await waitFor(
      'Native playback promotes the same work in storage',
      () =>
          ready() &&
          history.rows.first.item.url == history.workUrl &&
          history.selected.position >= history.initialPosition,
    );
    await tester.pump(const Duration(milliseconds: 270));
    expect(physicalPath(), expectedFile);
    // The covered Home viewport may not lay out the newly written order
    // until Back starts revealing it. Test the landing, not hidden bounds.
    debugPrintSynchronously(
      'HOME_COVERED_PROMOTION repositoryFirst=${history.rows.first.item.url} '
      'coveredX=${tester.getRect(source).intersect(screen).center.dx}',
    );
    if (explicitRestart) {
      final owner = find.descendant(
        of: player,
        matching: find.byWidgetPredicate(
          (w) => w is Focus && w.focusNode?.debugLabel == 'player_root',
        ),
      );
      tester.widget<Focus>(owner).focusNode!.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await waitFor('Player is paused', () => !playback().isPlaying);
      expect(playback().player.state.position.inMilliseconds, greaterThan(0));
      await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
      await waitFor(
        'Actual zero key seeks to the start',
        () => playback().player.state.position == Duration.zero,
      );
    }
  }

  final back = find.byType(AppBackButton).hitTestable();
  await waitFor(
    'Actual player Back available',
    () => back.evaluate().isNotEmpty,
  );
  final writesBeforeBack = List.of(history.writes);
  await tester.tap(back.first);
  final samples = <Rect>[];
  var lifted = false;
  var capturedBorrow = false;
  for (var i = 0; i < 45; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 12)),
    );
    await tester.pump(const Duration(milliseconds: 12));
    final sampled = currentClip();
    if (sampled != null && player.evaluate().isNotEmpty) samples.add(sampled);
    if (lift.evaluate().isNotEmpty) {
      lifted = true;
      if (startup == null) {
        expect(sourceNode.opacity, 0);
        expect(neighborNode.opacity, 1);
        if (!capturedBorrow && !explicitRestart) {
          capturedBorrow = true;
          await captureArabicSurface(
            tester,
            boundary,
            'native-continue-watching-borrowed',
          );
        }
      }
    }
    if (player.evaluate().isEmpty) break;
  }
  await waitFor('Back restores Home', () => player.evaluate().isEmpty);
  await tester.pump(const Duration(milliseconds: 160));
  expect(ModalRoute.of(tester.element(work)), same(homeRoute));
  expect(scroller.position, same(position));
  expect(scroller.offset, offset);
  expect(entries, hasLength(1));
  expect(journal.openedEpisodes, [expectedEpisode.url]);
  expect(notices.toasts, isEmpty);

  if (startup != null) {
    startup.release.complete();
    await tester.pump();
    await captureArabicSurface(tester, boundary, 'resume-after-unplayed-back');
    debugPrintSynchronously(
      'HOME_UNPLAYED_BACK clock=0 duration=60000 '
      'original=${history.initialPosition} '
      'bookmark=${history.selected.position} '
      'beforeBack=$writesBeforeBack writes=${history.writes}',
    );
    expect(history.selected.position, history.initialPosition);
    expect(history.writes, isEmpty);
    expect(
      tester.widget<ContinueWatchingCard>(work).historyItem.position,
      history.initialPosition,
    );
    final bar = find.descendant(
      of: work,
      matching: find.byType(LinearProgressIndicator),
      skipOffstage: false,
    );
    expect(
      tester.widget<LinearProgressIndicator>(bar).value,
      closeTo(.7, .001),
    );
    expect(tester.getRect(source).intersect(screen), original);

    // Reopen by the same real card. The retired seek must not complete on
    // the new route or prevent this deliberate attempt from starting.
    await tester.tapAt(original.center);
    await waitFor('Reopen keeps canonical saved position', () => ready());
    final resumed = playback().player.state.position.inMilliseconds;
    debugPrintSynchronously('HOME_REOPEN_SAVED_POSITION clock=$resumed');
    expect(resumed, inInclusiveRange(history.initialPosition, 45000));
    expect(entries, hasLength(2));
    expect(entries.last.episode, expectedEpisode);
    expect(entries.last.progressUrl, expectedEpisode.url);
    expect(physicalPath(), expectedFile);
    return;
  }

  if (explicitRestart) {
    debugPrintSynchronously('HOME_USER_ZERO_RESTART writes=${history.writes}');
    expect(history.selected.position, 0);
    expect(history.writes.last, (
      expectedEpisode.url,
      expectedEpisode.season,
      expectedEpisode.episode,
      0,
    ));
    return;
  }

  debugPrintSynchronously(
    'HOME_REVERSE_GEOMETRY from=$original intended=$firstSlot '
    'landed=${tester.getRect(source).intersect(screen)} lifted=$lifted '
    'samples=$samples',
  );
  expect(samples.length, greaterThan(8));
  expect(lifted, isTrue);
  expect(samples.last.center.dx, closeTo(firstSlot.center.dx, 5));
  expect(samples.last.center.dy, closeTo(firstSlot.center.dy, 5));
  expect(tester.getRect(source).intersect(screen), firstSlot);
  expect(tester.renderObject(source), same(sourceNode));
  expect(sourceNode.opacity, 1);
  expect(neighborNode.opacity, 1);
  expect(history.writes, isNotEmpty);
  expect(
    history.writes.every(
      (write) =>
          (write.$1, write.$2, write.$3) ==
          (
            expectedEpisode.url,
            expectedEpisode.season,
            expectedEpisode.episode,
          ),
    ),
    isTrue,
  );
  await captureArabicSurface(
    tester,
    boundary,
    'native-continue-watching-landing',
  );
  debugPrintSynchronously(
    'HOME_ACTUAL_PROMOTION_PATH exact=true originX=${original.center.dx} '
    'landingX=${samples.last.center.dx} promotedX=${firstSlot.center.dx} '
    'offset=$offset entries=${entries.length} lift=$lifted',
  );
}
