part of 'player_nonblocking_start_test.dart';

// Keep the real file resolver and verifier. Count the playback lookup
// separately from the player's ordinary Downloads/episode catalogue reads.
class _ShelfPlaybackArchiveFiles extends DownloadedFiles {
  final preflights = <(String, String, int?, int?, DubStatus?)>[];
  final acceptedFiles = <String?>[];
  final directLookups = <String>[];

  @override
  Future<File?> resolveFileForTrackingUrl(
    String trackingUrl, {
    required MultimediaItem item,
    Episode? episode,
  }) async {
    preflights.add((
      item.url,
      trackingUrl,
      episode?.season,
      episode?.episode,
      episode?.dubStatus,
    ));
    final file = await super.resolveFileForTrackingUrl(
      trackingUrl,
      item: item,
      episode: episode,
    );
    acceptedFiles.add(file?.path);
    return file;
  }

  @override
  Future<File?> resolveFile(
    MultimediaItem item, {
    Episode? episode,
    String? logicalId,
  }) {
    directLookups.add(episode?.url ?? item.url);
    return super.resolveFile(item, episode: episode, logicalId: logicalId);
  }
}

void _fillHomePendingRail(_HomeReturnHistory history) {
  final selected = history.selected;
  final items = [
    for (var i = 0; i < 16; i++)
      HistoryItem(
        item: selected.item.copyWith(
          title: 'المحطة ${i + 1}',
          url: 'fixture://station/$i',
          tmdbId: 45690 + i,
        ),
        position: 10000,
        duration: 60000,
        timestamp: i < 10 ? 41 - i : 39 - i,
        lastEpisodeUrl: 'fixture://station/$i/1',
        episode: 1,
        season: 1,
      ),
  ];
  history.rows = [
    ...items.take(10),
    HistoryItem(
      item: selected.item,
      position: selected.position,
      duration: selected.duration,
      timestamp: 30,
      lastEpisodeUrl: selected.lastEpisodeUrl,
      episode: selected.episode,
      season: selected.season,
      episodeTitle: selected.episodeTitle,
    ),
    ...items.skip(10),
  ];
}

Future<void> _exerciseNativeHomePendingOpen(
  WidgetTester tester, {
  required Key boundary,
  required _HomeReturnHistory history,
  required ContinueWatchingNotifier resume,
  required _History journal,
  required List<PlayerRouteExtra> entries,
  required _SilentRoutePlayback Function() playback,
  required Episode expectedEpisode,
  required String expectedFile,
  required String? Function() physicalPath,
  required bool Function() ready,
  required Future<void> Function(String, bool Function()) waitFor,
  required _HeldPlaybackArchiveRead playbackStore,
  required _ShelfPlaybackArchiveFiles archiveFiles,
  required Completer<void> holdLookup,
  required NotificationService notices,
}) async {
  final rail = find.byType(PagedRail);
  final player = find.byType(PlayerScreen);
  final work = find.byWidgetPredicate(
    (widget) =>
        widget is ContinueWatchingCard &&
        widget.historyItem.item.url == history.workUrl,
    skipOffstage: false,
  );
  await waitFor(
    'Real Home Continue Watching shelf',
    () => rail.evaluate().isNotEmpty,
  );
  final shelf = tester.widget<PagedRail>(rail);
  final scroller = shelf.controller!;
  final position = scroller.position;
  position.jumpTo(shelf.itemExtent * 10);
  await waitFor(
    'Episode 7 enters the Home viewport',
    () => work.hitTestable().evaluate().isNotEmpty,
  );
  await tester.pump(const Duration(milliseconds: 350));
  final original = tester.element(work);
  final home = ModalRoute.of(original);
  final offset = position.pixels;
  final selected = history.selected;
  final initialReads = playbackStore.reads;
  playbackStore.nextLookup = holdLookup;
  await tester.tap(work.hitTestable());
  await waitFor(
    'First exact archive lookup is waiting',
    () => playbackStore.entered,
  );
  expect(playbackStore.reads, initialReads + 1);
  final exactPreflight = (
    history.workUrl,
    expectedEpisode.url,
    2,
    7,
    DubStatus.subbed,
  );
  expect(archiveFiles.preflights, [exactPreflight]);
  expect(archiveFiles.acceptedFiles, isEmpty);
  expect(entries, isEmpty);
  expect(journal.openedEpisodes, isEmpty);

  // Simulate the same episode's newly synced progress through the real
  // history notifier. The rail naturally evicts A after promotion; the test
  // does not change routing, remove A, or manually detach its widget.
  await resume.saveProgress(
    selected.item,
    selected.position,
    selected.duration,
    lastEpisodeUrl: selected.lastEpisodeUrl,
    season: selected.season,
    episode: selected.episode,
    episodeTitle: selected.episodeTitle,
  );
  await waitFor(
    'Promoted A is outside the actual rail cache',
    () => !original.mounted,
  );
  expect(work, findsNothing);
  expect(history.rows.first.item.url, history.workUrl);
  expect(history.rows.first.lastEpisodeUrl, expectedEpisode.url);
  expect(ModalRoute.of(tester.element(rail)), same(home));
  expect(home?.isCurrent, isTrue);
  expect(scroller.position, same(position));
  expect(scroller.offset, offset);
  expect(playbackStore.reads, initialReads + 1);
  expect(journal.openedEpisodes, isEmpty);

  holdLookup.complete();
  int? firstReadyPosition;
  for (var i = 0; i < 100; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 16));
    if (firstReadyPosition == null && ready()) {
      firstReadyPosition = playback().player.state.position.inMilliseconds;
    }
  }
  await captureArabicSurface(tester, boundary, 'home-pending-saved-open');
  debugPrintSynchronously(
    'HOME_PENDING_OPEN oldMounted=${original.mounted} stillSaved=${history.rows.first.item.url} '
    'initialOffset=$offset openCount=${entries.length} archiveReads=${playbackStore.reads - initialReads} '
    'history=${journal.openedEpisodes} player=${player.evaluate().isNotEmpty}',
  );
  expect(archiveFiles.preflights, [exactPreflight]);
  expect(archiveFiles.acceptedFiles, [expectedFile]);
  expect(archiveFiles.directLookups, isEmpty);
  debugPrintSynchronously(
    'HOME_PENDING_PREFLIGHT exact=$exactPreflight accepted=1 rechecks=0',
  );
  expect(entries, hasLength(1));
  expect(entries.single.item.url, history.workUrl);
  expect(entries.single.episode, expectedEpisode);
  expect(entries.single.episode?.dubStatus, DubStatus.subbed);
  expect(entries.single.progressUrl, expectedEpisode.url);
  expect(physicalPath(), expectedFile);
  expect(ready(), isTrue);
  expect(firstReadyPosition, inInclusiveRange(42000, 45000));
  expect(journal.openedEpisodes, [expectedEpisode.url]);
  expect(notices.toasts, isEmpty);
  final playRoute = ModalRoute.of(tester.element(player))!;
  expect(CardFlight.isFlightRoute(playRoute), isFalse);

  await tester.tap(find.byType(AppBackButton).hitTestable().first);
  await waitFor(
    'Back returns to the same shelf',
    () => player.evaluate().isEmpty,
  );
  await tester.pump(const Duration(milliseconds: 450));
  expect(ModalRoute.of(tester.element(rail)), same(home));
  expect(scroller.position, same(position));
  expect(scroller.offset, offset);
  expect(work, findsNothing);
}
