import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/player/presentation/episode_navigation.dart';
import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/player_platform_service.dart';
import 'package:animewitcher/features/player/presentation/widgets/animewitcher_player_controls.dart';
import 'package:animewitcher/features/player/presentation/widgets/next_episode_overlay.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_side_panel.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' as mk;

import '../../../../support/offline_episode_journey.dart';

class _DrawerCatalogue extends ListBase<Episode> {
  _DrawerCatalogue(this.source);
  final List<Episode> source;
  int reads = 0;

  @override
  int get length => source.length;

  @override
  set length(int value) => throw UnsupportedError('Episode snapshot');

  @override
  Episode operator [](int index) {
    reads++;
    return source[index];
  }

  @override
  void operator []=(int index, Episode value) =>
      throw UnsupportedError('Episode snapshot');
}

class _DrawerShow extends MultimediaItem {
  _DrawerShow(this.episodes)
    : super(
        title: 'Local drawer fixture',
        url: 'local-drawer-fixture',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
      );

  @override
  final List<Episode> episodes;
}

class _FixtureBackend extends mk.PlatformPlayer {
  _FixtureBackend() : super(configuration: const mk.PlayerConfiguration()) {
    state = state.copyWith(
      playing: true,
      position: const Duration(seconds: 30),
      duration: const Duration(minutes: 24),
    );
  }
}

class _Player extends PlayerController {
  _Player(this.item, this.activeEpisode);
  final MultimediaItem item;
  final Episode activeEpisode;
  final startedEpisodes = <(Episode, StreamResult?)>[];

  @override
  Future<void> loadEpisode(
    Episode episode, {
    StreamResult? selectedSource,
  }) async {
    startedEpisodes.add((episode, selectedSource));
  }

  @override
  PlayerState build() => PlayerState(
    activeEpisodeUrl: activeEpisode.url,
    uiPhase: const PlaybackUiPhase(kind: PlaybackUiPhaseKind.idle),
  );

  @override
  MultimediaItem get multimediaItem => item;
  @override
  Episode get currentEpisode => activeEpisode;

  @override
  bool get hasEpisodePicker => true;

  @override
  Future<double> getVolumeLevel() async => 0.5;
}

class _Settings extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings();
}

class _Details extends DetailsController {
  int starts = 0;

  @override
  DetailsState build(String itemUrl) {
    starts++;
    return const DetailsState();
  }
}

class _Downloads extends DownloadsNotifier {
  int starts = 0;

  @override
  Future<List<DownloadItem>> build() async {
    starts++;
    return const [];
  }
}

class _Files extends DownloadedFiles {
  int checks = 0;
  final selected = <Episode?>[];
  final localSource = Completer<File?>();

  @override
  Future<void> checkFile(MultimediaItem item, {Episode? episode}) async {
    checks++;
  }

  @override
  Future<File?> resolveFile(
    MultimediaItem item, {
    Episode? episode,
    String? logicalId,
  }) {
    selected.add(episode);
    return localSource.future;
  }
}

class _History extends Fake implements HistoryRepository {
  int positions = 0;
  int durations = 0;
  int timelines = 0;
  int get total => positions + durations + timelines;

  @override
  ({int position, int duration}) getEpisodeTimeline(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) {
    timelines++;
    return (position: episode == 1 ? 25 : 0, duration: 100);
  }

  @override
  int getEpisodePosition(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) {
    positions++;
    return episode == 1 ? 25 : 0;
  }

  @override
  int getEpisodeDuration(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) {
    durations++;
    return 100;
  }
}

class _Watched extends Fake implements EpisodeWatchRepository {
  int reads = 0;
  bool firstWatched = false;
  bool allWatched = false;

  @override
  bool isWatched(String mainUrl, Episode episode) {
    reads++;
    return allWatched ||
        (firstWatched && episode.season == 1 && episode.episode == 1);
  }
}

class _NavigationPlayer extends _Player {
  _NavigationPlayer(super.item, super.activeEpisode);

  Episode? _selected;
  Episode get _anchor => _selected ?? activeEpisode;

  @override
  Episode get currentEpisode => _anchor;

  @override
  String get currentEpisodeUrl => _anchor.url;

  @override
  bool get isSeries => true;

  // Preserve the normal controller contract while supplying a local route
  // fixture instead of needing to load a provider or decoder.
  @override
  Episode? get previousEpisode => adjacentEpisode(
    episodes: item.episodes,
    currentEpisode: currentEpisode,
    currentEpisodeUrl: currentEpisodeUrl,
    offset: -1,
  );

  @override
  Episode? get nextEpisode => adjacentEpisode(
    episodes: item.episodes,
    currentEpisode: currentEpisode,
    currentEpisodeUrl: currentEpisodeUrl,
    offset: 1,
  );

  @override
  Episode? get nextStoryEpisodeOrNull => nextStoryEpisode(
    episodes: item.episodes,
    currentEpisode: currentEpisode,
    currentEpisodeUrl: currentEpisodeUrl,
  );

  void showFillerPrompt() {
    state = state.copyWith(
      showNextEpisodeOverlay: true,
      nextEpisodeTitle: 'Next filler',
    );
  }

  void select(Episode episode) {
    _selected = episode;
    state = state.copyWith(activeEpisodeUrl: episode.url);
  }
}

void main() {
  registerOfflineDrawerLayoutTests();
  testWidgets(
    '183 choosing another local episode supersedes an earlier slow file lookup',
    exerciseLatestOfflineEpisode,
  );
  testWidgets(
    '184 exiting the player before downloaded file resolution never starts playback',
    exerciseLeavePendingOfflineEpisode,
  );

  testWidgets('watched drawer rows skip stale progress storage reads', (
    tester,
  ) async {
    final episodes = [
      for (var i = 1; i <= 4; i++)
        Episode(
          name: 'Local episode $i',
          url: 'local-watched:$i',
          season: 1,
          episode: i,
        ),
    ];
    final show = _DrawerShow(episodes);
    final watched = _Watched()..allWatched = true;
    final history = _History();
    final container = ProviderContainer(
      overrides: [
        playerControllerProvider.overrideWith(
          () => _Player(show, episodes.first),
        ),
        detailsControllerProvider(detailsControllerKey(show))
            .overrideWith(_Details.new),
        downloadsProvider.overrideWith(_Downloads.new),
        downloadedFilesProvider.overrideWith(_Files.new),
        historyRepositoryProvider.overrideWithValue(history),
        episodeWatchRepositoryProvider.overrideWithValue(watched),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: PlayerEpisodesPanel(item: show, onClose: () {}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final progress = find.byWidgetPredicate(
      (w) => w is LinearProgressIndicator && w.value == 1,
    );
    expect(progress, findsNWidgets(4));
    debugPrint('PLAYBACK0846_WATCHED_HISTORY_READS ${history.total}');
    expect(history.total, 0);

    final beforeRows = watched.reads;
    watched.allWatched = false;
    container.read(episodeWatchRevisionProvider.notifier).bump();
    await tester.pumpAndSettle();
    expect(progress, findsNothing);
    expect(
      find.byWidgetPredicate(
        (w) => w is LinearProgressIndicator && w.value == .25,
      ),
      findsOneWidget,
    );
    final reads = history.total;
    final rows = watched.reads - beforeRows;
    debugPrint('PLAYBACK0925_DRAWER_TIMELINE_READS $reads rows=$rows');
    await tester.pumpWidget(const SizedBox.shrink());
    expect(rows, greaterThan(0));
    expect(reads, rows);
  });

  testWidgets('same-dub episode change reuses sorted drawer rows', (
    tester,
  ) async {
    final episodes = [
      for (var i = 1; i <= 1200; i++)
        Episode(
          name: 'Local episode $i',
          url: 'local-dub-switch:$i',
          season: 1,
          episode: i,
          dubStatus: i == 1200 ? DubStatus.dubbed : DubStatus.subbed,
        ),
    ];
    final catalogue = _DrawerCatalogue(episodes);
    final show = _DrawerShow(catalogue);
    final controller = _NavigationPlayer(show, episodes.first);
    final container = ProviderContainer(
      overrides: [
        playerControllerProvider.overrideWith(() => controller),
        detailsControllerProvider(detailsControllerKey(show))
            .overrideWith(_Details.new),
        downloadsProvider.overrideWith(_Downloads.new),
        downloadedFilesProvider.overrideWith(_Files.new),
        historyRepositoryProvider.overrideWithValue(_History()),
        episodeWatchRepositoryProvider.overrideWithValue(_Watched()),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: PlayerEpisodesPanel(item: show, onClose: () {}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Local episode 1'), findsOneWidget);
    expect(find.text('Local episode 2'), findsOneWidget);
    catalogue.reads = 0;
    controller.select(episodes[1]);
    await tester.pumpAndSettle();
    expect(find.text('Local episode 2'), findsOneWidget);
    debugPrint('PLAYBACK0852_SAME_DUB_CATALOGUE_READS ${catalogue.reads}');
    // The active episode already identifies its audio edition. Moving
    // through this cached list must not scan the provider catalogue again.
    expect(catalogue.reads, 0);
    final activeRow = find.ancestor(
      of: find.text('Local episode 2'),
      matching: find.byType(AnimatedContainer),
    ).first;
    expect(
      find.descendant(
        of: activeRow,
        matching: find.byIcon(Icons.play_arrow_rounded),
      ),
      findsOneWidget,
    );

    controller.select(episodes.last);
    await tester.pumpAndSettle();
    expect(find.text('Local episode 2'), findsNothing);
    expect(find.text('Local episode 1200'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('watch revisions do not project the full episode drawer again', (
    tester,
  ) async {
    final episodes = <Episode>[
      for (var i = 1; i <= 1200; i++)
        Episode(
          name: 'Local episode $i',
          url: 'local-drawer:$i',
          season: 1,
          episode: i,
        ),
    ];
    final catalogue = _DrawerCatalogue(episodes);
    final show = _DrawerShow(catalogue);
    final watched = _Watched();
    final container = ProviderContainer(
      overrides: [
        playerControllerProvider.overrideWith(
          () => _Player(show, episodes.first),
        ),
        detailsControllerProvider(detailsControllerKey(show))
            .overrideWith(_Details.new),
        downloadsProvider.overrideWith(_Downloads.new),
        downloadedFilesProvider.overrideWith(_Files.new),
        historyRepositoryProvider.overrideWithValue(_History()),
        episodeWatchRepositoryProvider.overrideWithValue(watched),
      ],
    );
    addTearDown(container.dispose);
    final currentCatalogue = ValueNotifier<List<Episode>>(catalogue);
    addTearDown(currentCatalogue.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: ValueListenableBuilder<List<Episode>>(
              valueListenable: currentCatalogue,
              builder: (context, episodes, _) => PlayerEpisodesPanel(
                item: _DrawerShow(episodes),
                onClose: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Local episode 1'), findsOneWidget);
    expect(catalogue.reads, greaterThan(0));
    catalogue.reads = 0;
    for (var i = 0; i < 10; i++) {
      watched.firstWatched = i.isEven;
      container.read(episodeWatchRevisionProvider.notifier).bump();
      await tester.pump();
      expect(
        find.byWidgetPredicate(
          (w) => w is LinearProgressIndicator && w.value == 1,
        ),
        watched.firstWatched ? findsOneWidget : findsNothing,
      );
    }
    debugPrint(
      'METRIC playback_episode_drawer_catalogue_reads=${catalogue.reads}',
    );
    expect(catalogue.reads, 0);

    final replacement = _DrawerCatalogue([
      Episode(
        name: 'Refreshed episode',
        url: episodes.first.url,
        season: 1,
        episode: 1,
      ),
      ...episodes.skip(1),
    ]);
    currentCatalogue.value = replacement;
    await tester.pump();
    expect(replacement.reads, greaterThan(0));
    expect(find.text('Refreshed episode'), findsOneWidget);
    expect(find.text('Local episode 1'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('player chrome refreshes neighbors and its filler prompt', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messenger = tester.binding.defaultBinaryMessenger;
    for (final channel in const [
      MethodChannel('com.yosemiteyss.flutter_volume_controller/method'),
      MethodChannel('com.yosemiteyss.flutter_volume_controller/event'),
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }

    final source = [
      for (var i = 0; i < 1200; i++)
        Episode(
          name: 'Story $i',
          url: 'local-nav:$i',
          episode: i,
          dubStatus: i.isEven ? DubStatus.subbed : DubStatus.dubbed,
          isFiller: i > 1000 && i < 1120,
        ),
    ];
    final show = MultimediaItem(
      title: 'Navigation fixture',
      url: 'local-navigation-fixture',
      posterUrl: '',
      contentType: MultimediaContentType.series,
      episodes: source,
    );
    final controller = _NavigationPlayer(show, source[1000]);
    final player = mk.Player(platformPlayer: _FixtureBackend());
    final history = _History();
    final watched = _Watched();
    final chromeVisibility = <bool>[];
    final controlsKey = GlobalKey<AnimeWitcherPlayerControlsState>();
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            deviceProfileProvider.overrideWithValue(
              const AsyncData(DeviceProfile(isTv: true)),
            ),
            playerControllerProvider.overrideWith(() => controller),
            playerSettingsProvider.overrideWith(_Settings.new),
            detailsControllerProvider(show.url).overrideWith(_Details.new),
            downloadsProvider.overrideWith(_Downloads.new),
            downloadedFilesProvider.overrideWith(_Files.new),
            historyRepositoryProvider.overrideWithValue(history),
            episodeWatchRepositoryProvider.overrideWithValue(watched),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: AnimeWitcherPlayerControls(
                key: controlsKey,
                player: player,
                platformService: PlayerPlatformService(nativePip: false),
                onVisibilityChanged: chromeVisibility.add,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final l10n = AppLocalizations.of(controlsKey.currentContext!)!;
      expect(find.byTooltip('السابق'), findsOneWidget);
      expect(find.byTooltip(l10n.next), findsOneWidget);
      final initialDuration = player.state.duration;

      final priorChromeChanges = chromeVisibility.length;
      for (var i = 0; i < 12; i++) {
        await tester.tapAt(Offset(i.isEven ? 390 : 850, 330));
        await tester.pumpAndSettle();
      }
      expect(chromeVisibility.length - priorChromeChanges, 12);
      expect(chromeVisibility.last, isTrue);
      expect(player.state.duration, initialDuration);

      final prompt = find.byType(NextEpisodeOverlay);
      expect(prompt, findsNothing);
      controller.showFillerPrompt();
      await tester.pumpAndSettle();
      expect(prompt, findsOneWidget);
      final overlay = tester.widget<NextEpisodeOverlay>(prompt);
      expect(overlay.nextEpisodeIsFiller, isTrue);
      expect(overlay.skipFillerLabel, 'الحلقة 1120');
      controller.dismissNextEpisodeOverlay();
      await tester.pumpAndSettle();
      expect(prompt, findsNothing);
      controller.select(source[1198]);
      await tester.pumpAndSettle();
      expect(find.byTooltip('السابق'), findsOneWidget);
      expect(find.byTooltip(l10n.next), findsNothing);
      controller.select(source.first);
      await tester.pumpAndSettle();
      expect(find.byTooltip('السابق'), findsNothing);
      expect(find.byTooltip(l10n.next), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('917 drawer width is bounded by the actual player region', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const viewport = Key('nested-player');
    const card = Key('drawer-body');
    var dismissed = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 240,
              height: 330,
              key: viewport,
              child: PlayerSidePanel(
                isVisible: true,
                onDismiss: () => dismissed++,
                child: const ColoredBox(key: card, color: Colors.black),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final frame = tester.getRect(find.byKey(viewport));
    final panel = tester.getRect(find.byKey(card));
    expect(panel.left, greaterThan(frame.left));
    expect(panel.right, frame.right);
    await tester.tapAt(frame.centerLeft + const Offset(3, 0));
    expect(dismissed, 1);
  });

  testWidgets('918 reduce motion snaps episode drawer fully open and shut', (
    tester,
  ) async {
    final visible = ValueNotifier(false);
    addTearDown(visible.dispose);
    final widget = MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: ValueListenableBuilder<bool>(
              valueListenable: visible,
              builder: (_, value, _) => PlayerSidePanel(
                isVisible: value,
                onDismiss: () => visible.value = false,
                child: const ColoredBox(color: Colors.black),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpWidget(widget);
    final overflow = find.byType(OverflowBox);
    expect(tester.getSize(overflow).width, 0);
    visible.value = true;
    await tester.pump();
    expect(tester.getSize(overflow).width, greaterThan(250));
    visible.value = false;
    await tester.pump();
    expect(tester.getSize(overflow).width, 0);
  });

  for (final anchorInViewport in [true, false]) {
    testWidgets(
      anchorInViewport
          ? 'player projects only laid-out drawer rows when its anchor is visible'
          : '919 remote episode can be reached without materializing the catalogue',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final messenger = tester.binding.defaultBinaryMessenger;
        for (final channel in const [
          MethodChannel('com.yosemiteyss.flutter_volume_controller/method'),
          MethodChannel('com.yosemiteyss.flutter_volume_controller/event'),
        ]) {
          messenger.setMockMethodCallHandler(channel, (_) async => null);
          addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        }

        const showUrl = 'https://fixture.test/long-series';
        final show = MultimediaItem(
          title: 'Long series',
          url: showUrl,
          posterUrl: '',
          contentType: MultimediaContentType.anime,
          episodes: [
            for (var season = 1; season <= 3; season++)
              for (var episode = 1; episode <= 400; episode++)
                Episode(
                  name: 'Story $season-$episode',
                  url: '$showUrl/$season/$episode',
                  season: season,
                  episode: episode,
                ),
          ],
        );
        final history = _History();
        final watched = _Watched();
        final details = _Details();
        final downloads = _Downloads();
        final files = _Files();
        final controller = _Player(
          show,
          anchorInViewport ? show.episodes!.first : show.episodes!.last,
        );
        final player = mk.Player(platformPlayer: _FixtureBackend());
        final container = ProviderContainer(
          overrides: [
            deviceProfileProvider.overrideWithValue(
              const AsyncData(DeviceProfile(isTv: true)),
            ),
            playerControllerProvider.overrideWith(() => controller),
            playerSettingsProvider.overrideWith(_Settings.new),
            detailsControllerProvider(detailsControllerKey(show))
                .overrideWith(() => details),
            downloadsProvider.overrideWith(() => downloads),
            downloadedFilesProvider.overrideWith(() => files),
            historyRepositoryProvider.overrideWithValue(history),
            episodeWatchRepositoryProvider.overrideWithValue(watched),
          ],
        );
        addTearDown(container.dispose);
        final controlsKey = GlobalKey<AnimeWitcherPlayerControlsState>();
        final navigator = GlobalKey<NavigatorState>();
        final chromeVisibility = <bool>[];
        const open = Key('open-drawer-player-fixture');
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              navigatorKey: navigator,
              locale: const Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: TextButton(
                  key: open,
                  onPressed: () => navigator.currentState!.push(
                    MaterialPageRoute<void>(
                      builder: (_) => Scaffold(
                        body: AnimeWitcherPlayerControls(
                          key: controlsKey,
                          player: player,
                          platformService: PlayerPlatformService(
                            nativePip: false,
                          ),
                          onVisibilityChanged: chromeVisibility.add,
                          onBackPointer: () => navigator.currentState!.pop(),
                        ),
                      ),
                    ),
                  ),
                  child: const Text('Open fixture'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(open));
        await tester.pumpAndSettle();
        final panel = find.byType(PlayerEpisodesPanel);
        final shell = find.byType(PlayerSidePanel);
        final slide = find.descendant(
          of: shell,
          matching: find.byType(OverflowBox),
        );
        double slideWidth() => tester.getSize(slide).width;

        // The shell exists at width zero to keep the opening slide. The
        // never-opened drawer must not touch the catalog's panel providers or
        // project any history/download row before it is revealed.
        expect(shell, findsOneWidget);
        expect(slideWidth(), 0);
        expect(panel, findsNothing);
        expect(
          (
            details.starts,
            downloads.starts,
            files.checks,
            watched.reads,
            history.total,
          ),
          (0, 0, 0, 0, 0),
        );

        // A tap over the closed drawer still reaches the player chrome.
        await tester.tapAt(const Offset(1050, 360));
        await tester.pumpAndSettle();
        expect(chromeVisibility.last, isFalse);
        // A different tap position avoids the player's double-tap gesture.
        await tester.tapAt(const Offset(1190, 360));
        await tester.pumpAndSettle();
        expect(chromeVisibility.last, isTrue);

        final beforeAccountRevision = watched.reads;
        container.read(accountDataRevisionProvider.notifier).bump();
        await tester.pump();
        expect(watched.reads, beforeAccountRevision);
        expect(details.starts, 0);
        expect(downloads.starts, 0);
        expect(files.checks, 0);

        final l10n = AppLocalizations.of(controlsKey.currentContext!)!;
        final beforeOpen = watched.reads;
        await tester.tap(find.byTooltip(l10n.episodes));
        await tester.pump();
        final mountedPanel = find.byType(
          PlayerEpisodesPanel,
          skipOffstage: false,
        );
        expect(mountedPanel, findsOneWidget);
        expect(panel, findsNothing, reason: 'zero-width drawer stays offstage');
        final openingElement = tester.element(mountedPanel);
        expect(slideWidth(), 0);
        await tester.pump(const Duration(milliseconds: 80));
        expect(slideWidth(), inExclusiveRange(0, 437.5));
        await tester.pumpAndSettle();
        expect(slideWidth(), 437.5);
        expect(
          container.read(playerControllerProvider).showEpisodeList,
          isTrue,
        );
        expect(details.starts, 1);
        expect(downloads.starts, 1);
        expect(files.checks, greaterThan(0));
        expect(panel, findsOneWidget);
        expect(find.text(l10n.seasonWithNumber(1)), findsOneWidget);
        expect(find.text('Story 1-1'), findsOneWidget);
        expect(find.text('Story 1-2'), findsOneWidget);
        expect(find.text('Story 3-400'), findsNothing);
        expect(watched.reads - beforeOpen, inInclusiveRange(1, 80));
        expect(history.total, watched.reads);
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          anchorInViewport
              ? 'episodes_panel_anchor'
              : isNot('episodes_panel_anchor'),
        );
        final currentProgress = find.byWidgetPredicate(
          (widget) => widget is LinearProgressIndicator && widget.value == .25,
        );
        expect(currentProgress, findsOneWidget);

        // Focus still traverses within the open drawer. Watch/history updates are
        // visible in the row instead of requiring a close/reopen.
        if (anchorInViewport) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pumpAndSettle();
          expect(
            FocusManager.instance.primaryFocus?.debugLabel,
            isNot('episodes_panel_anchor'),
          );
        }
        final beforeRevision = watched.reads;
        watched.firstWatched = true;
        container.read(episodeWatchRevisionProvider.notifier).bump();
        await tester.pumpAndSettle();
        expect(currentProgress, findsNothing);
        expect(
          find.byWidgetPredicate(
            (widget) => widget is LinearProgressIndicator && widget.value == 1,
          ),
          findsOneWidget,
        );
        expect(watched.reads - beforeRevision, inInclusiveRange(1, 40));

        // Scrolling eagerly projected every off-screen row before; it now creates
        // the actual entering rows on demand. The same close/reopen focus path
        // retains the already rendered list and returns to the current episode.
        final list = find.descendant(
          of: find.byType(PlayerEpisodesPanel),
          matching: find.byType(ListView),
        );
        final scroll = find.descendant(
          of: list,
          matching: find.byType(Scrollable),
        );
        double scrollOffset() =>
            tester.state<ScrollableState>(scroll).position.pixels;
        await tester.drag(list, const Offset(0, -250));
        await tester.pumpAndSettle();
        final previousOffset = scrollOffset();
        expect(previousOffset, greaterThan(0));
        final close = MaterialLocalizations.of(controlsKey.currentContext!)
            .closeButtonTooltip;
        await tester.tap(find.byTooltip(close));
        await tester.pumpAndSettle();
        expect(
          container.read(playerControllerProvider).showEpisodeList,
          isFalse,
        );
        final beforeClosedRevisions = watched.reads;
        for (var i = 0; i < 10; i++) {
          watched.firstWatched = i.isEven;
          container.read(episodeWatchRevisionProvider.notifier).bump();
          container.read(accountDataRevisionProvider.notifier).bump();
          await tester.pump();
        }
        final hiddenReads = watched.reads - beforeClosedRevisions;
        debugPrint('METRIC playback_closed_drawer_history_reads=$hiddenReads');
        expect(hiddenReads, 0);
        await tester.tap(find.byTooltip(l10n.episodes));
        await tester.pumpAndSettle();
        expect(
          container.read(playerControllerProvider).showEpisodeList,
          isTrue,
        );
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          anchorInViewport
              ? 'episodes_panel_anchor'
              : isNot('episodes_panel_anchor'),
        );
        // Without a mounted anchor, retain the scroll position on reopening.
        if (!anchorInViewport) expect(scrollOffset(), previousOffset);
        expect(tester.element(panel), same(openingElement));

        if (anchorInViewport) {
          expect(currentProgress, findsOneWidget);
          final next = show.episodes![1];
          await tester.tap(find.text(next.name));
          await tester.pumpAndSettle();
          expect(
            container.read(playerControllerProvider).showEpisodeList,
            isFalse,
          );
          expect(panel, findsNothing, reason: 'closed drawer stays offstage');
          expect(tester.element(mountedPanel), same(openingElement));
          expect(files.selected, [next]);
          expect(controller.startedEpisodes, isEmpty);
          // The actual playback launcher finishes a local source only after
          // the side panel has closed. It must still use this row's episode.
          files.localSource.complete(File('/fixture/c15-local-episode.mp4'));
          await tester.pumpAndSettle();
          expect(controller.startedEpisodes.single.$1, same(next));
          expect(controller.startedEpisodes.single.$2?.source, 'محلي');
        } else {
          final beforeJump = watched.reads;
          final jump = find.byTooltip('انتقل إلى الحلقة الحالية');
          expect(jump, findsOneWidget);
          await tester.tap(jump);
          await tester.pumpAndSettle();
          expect(find.text('Story 3-400').hitTestable(), findsOneWidget);
          expect(find.text('Story 3-399').hitTestable(), findsOneWidget);
          expect(find.text('Story 1-1'), findsNothing);
          expect(
            FocusManager.instance.primaryFocus?.debugLabel,
            'episodes_panel_anchor',
          );
          expect(watched.reads - beforeJump, inInclusiveRange(1, 80));
          controlsKey.currentState!.closeActivePanel();
          await tester.pumpAndSettle();
        }
        expect(chromeVisibility.last, isTrue);
        await tester.tap(find.byType(AppBackButton).hitTestable());
        await tester.pumpAndSettle();
        expect(find.byKey(open), findsOneWidget);
        expect(shell, findsNothing);
        expect(openingElement.mounted, isFalse);
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          isNot('episodes_panel_anchor'),
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
        expect(tester.takeException(), isNull);
      },
    );
  }
}
