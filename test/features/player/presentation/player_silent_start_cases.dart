part of 'player_nonblocking_start_test.dart';

// Keep the real PlayerRoute, PlayerScreen, controller and native open. Our
// streamer URLs are a test-only loopback endpoint and a generated local clip.
class _SilentRoutePlayback extends app_player.PlayerController {
  bool initialOpenReturned = false;
  int realZeroPositionEvents = 0;
  bool observePositionResets = false;

  @override
  Future<void> init({
    required media.Player? player,
    required MultimediaItem item,
    required String videoUrl,
    String? progressUrl,
    Episode? episode,
    StreamResult? selectedSource,
    Future<List<StreamResult>>? sourceResolution,
    bool autoSelectEpisodeSource = false,
    vv.VideoController? videoViewController,
    Future<void>? localPlaybackReady,
  }) async {
    final native = player!.platform! as media.NativePlayer;
    await native.waitForVideoControllerInitializationIfAttached;
    // The test messenger registers a Flutter texture, not a Linux GL context.
    // Use mpv's supported headless output so the fixture really decodes.
    await native.setProperty('vo', 'null');
    final positions = observePositionResets
        ? player.stream.position.listen((position) {
            if (position == Duration.zero) realZeroPositionEvents++;
          })
        : null;
    try {
      await super.init(
        player: player,
        item: item,
        videoUrl: videoUrl,
        progressUrl: progressUrl,
        episode: episode,
        selectedSource: selectedSource,
        sourceResolution: sourceResolution,
        autoSelectEpisodeSource: autoSelectEpisodeSource,
        videoViewController: videoViewController,
        localPlaybackReady: localPlaybackReady,
      );
      initialOpenReturned = true;
    } finally {
      if (positions != null) await positions.cancel();
    }
  }
}

enum ManualStartupOutcome {
  plays,
  rejected,
  back,
  replacesResume,
  episodeReplacesServer,
  episodeReplacesFailedServer,
}

class _StartupSettingsRepository extends _SettingsRepository {
  final sourcePreferenceWrites = <String>[];

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async {
    if (key.startsWith('stream_source_')) sourcePreferenceWrites.add(key);
  }
}

void registerNativeSilentStartupRouteTests({
  bool shortBookmark = false,
  bool checkIosTexture = false,
}) {
  _registerNativeStartupRouteTest(
    shortBookmark: shortBookmark,
    checkIosTexture: checkIosTexture,
  );
}

void registerNativeManualStartupRouteTest(ManualStartupOutcome outcome) {
  _registerNativeStartupRouteTest(manualOutcome: outcome);
}

enum FullscreenStartupEpisodeList { pending, failed, unavailable, becomesReady }

void registerFullscreenStartupEpisodes(FullscreenStartupEpisodeList scenario) {
  _registerNativeStartupRouteTest(fullscreenEpisodes: scenario);
}

void _registerNativeStartupRouteTest({
  bool shortBookmark = false,
  bool checkIosTexture = false,
  ManualStartupOutcome? manualOutcome,
  FullscreenStartupEpisodeList? fullscreenEpisodes,
}) {
  final manual = manualOutcome != null;
  final replacesResume = manualOutcome == ManualStartupOutcome.replacesResume;
  final episodeReplacesServer =
      manualOutcome == ManualStartupOutcome.episodeReplacesServer ||
      manualOutcome == ManualStartupOutcome.episodeReplacesFailedServer;
  final fullscreenList = fullscreenEpisodes != null;
  final failedFullscreen =
      fullscreenEpisodes == FullscreenStartupEpisodeList.failed;
  final unavailableFullscreen =
      fullscreenEpisodes == FullscreenStartupEpisodeList.unavailable;
  final exactArchive = episodeReplacesServer || fullscreenList;
  final wide =
      manualOutcome == ManualStartupOutcome.episodeReplacesFailedServer ||
      (fullscreenList && !failedFullscreen);
  final heldExtractor = (manual && !replacesResume) || fullscreenList;
  final library = Platform.environment['ANIMEWITCHER_TEST_LIBMPV'];
  testWidgets(
    checkIosTexture
        ? 'iOS Episode route presents unenhanced video with linear texture sampling'
        : fullscreenEpisodes != null
        ? switch (fullscreenEpisodes) {
            FullscreenStartupEpisodeList.pending => 'fullscreen E opens the real drawer and a saved next episode during startup',
            FullscreenStartupEpisodeList.failed => 'fullscreen touch can open another episode after a startup failure',
            FullscreenStartupEpisodeList.unavailable => 'fullscreen E cannot open an invisible episode drawer with no alternative',
            FullscreenStartupEpisodeList.becomesReady => 'the open fullscreen drawer keeps its focus when the first frame arrives',
          }
        : switch (manualOutcome) {
            ManualStartupOutcome.plays => 'manual server owns initial startup from the gear while it resolves',
            ManualStartupOutcome.rejected =>
              'a rejected manual server leaves its initial episode recoverable',
            ManualStartupOutcome.back =>
              'Back retires held automatic and manual server lookups',
            ManualStartupOutcome.replacesResume => 'a working manual server resumes while the original server has no duration',
            ManualStartupOutcome.episodeReplacesServer =>
              'the latest episode tap wins over the previous server on a phone',
            ManualStartupOutcome.episodeReplacesFailedServer => 'a departed server cannot show its error over the latest desktop episode tap',
            null =>
              shortBookmark
                  ? 'Continue Watching keeps loading on a real native zero reset and recovers'
                  : 'silent accepted automatic source falls back in the same Episode route',
          },
    (tester) async {
      final nativeTest = media.NativePlayer.test;
      media.NativePlayer.test = true;
      addTearDown(() => media.NativePlayer.test = nativeTest);
      media.MediaKit.ensureInitialized(libmpv: library);
      tester.view
        ..devicePixelRatio = checkIosTexture ? 3 : 1
        ..physicalSize = checkIosTexture
            ? const Size(1284, 2778)
            : wide
            ? const Size(1280, 800)
            : const Size(428, 926);
      addTearDown(tester.view.reset);
      final messenger = tester.binding.defaultBinaryMessenger;
      final channels = <MethodChannel>[];
      void mock(
        MethodChannel channel,
        Future<Object?> Function(MethodCall) fn,
      ) {
        channels.add(channel);
        messenger.setMockMethodCallHandler(channel, fn);
      }

      mock(const MethodChannel('VideoViewPlugin'), (call) async {
        return call.method == 'create' ? {'id': 83} : null;
      });
      mock(const MethodChannel('VideoViewPlugin/83'), (_) async => null);
      mock(
        const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
        (_) async => null,
      );
      mock(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'),
        (_) async => <String>['wifi'],
      );
      for (final name in const [
        'com.yosemiteyss.flutter_volume_controller/method',
        'com.yosemiteyss.flutter_volume_controller/event',
      ]) {
        mock(MethodChannel(name), (_) async => null);
      }
      const wakelock =
          'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
      messenger.setMockMessageHandler(
        wakelock,
        (_) async => const StandardMessageCodec().encodeMessage([null]),
      );
      const texture = MethodChannel('com.alexmercerind/media_kit_video');
      mock(texture, (call) async {
        if (call.method == 'VideoOutputManager.Create') {
          final args = call.arguments as Map<dynamic, dynamic>;
          await messenger.handlePlatformMessage(
            texture.name,
            const StandardMethodCodec().encodeMethodCall(
              MethodCall('VideoOutput.Resize', {
                'handle': int.parse(args['handle'] as String),
                'id': 117,
                'rect': {'left': 0, 'top': 0, 'width': 320, 'height': 180},
              }),
            ),
            (_) {},
          );
        }
        return null;
      });
      addTearDown(() {
        for (final channel in channels) {
          messenger.setMockMethodCallHandler(channel, null);
        }
        messenger.setMockMessageHandler(wakelock, null);
      });

      final requested = <String>[];
      final fixture = (await tester.runAsync(() async {
        await loadArabicSurfaceFonts();
        if (Platform.environment['ANIMEWITCHER_TEST_SHOTS'] != null) {
          await (FontLoader('packages/lucide_icons_flutter/Lucide200')..addFont(
                rootBundle.load(
                  'packages/lucide_icons_flutter/assets/build_font/LucideVariable-w200.ttf',
                ),
              ))
              .load();
        }
        final directory = await Directory.systemTemp.createTemp('silent-auto-');
        final server = heldExtractor
            ? null
            : await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server?.listen((request) {
          requested.add(request.uri.path);
          // Return no bytes, EOF or error until the player replaces/closes A.
        });
        final clip = await File('${directory.path}/ready.y4m').writeAsBytes([
          ...ascii.encode('YUV4MPEG2 W16 H16 F10:1 Ip A1:1 C420jpeg\n'),
          for (var i = 0; i < 600; i++) ...[
            ...ascii.encode('FRAME\n'),
            ...List.filled(256, 64 + i % 64),
            ...List.filled(128, 128),
          ],
        ]);
        final staleClip = heldExtractor
            ? await clip.copy('${directory.path}/stale.y4m')
            : null;
        return (
          server: server,
          directory: directory,
          clip: clip,
          staleClip: staleClip,
        );
      }))!;
      bool serverClosed = false;
      Future<void> closeFixtureServer() async {
        if (serverClosed) return;
        serverClosed = true;
        await fixture.server?.close(force: true);
      }

      addTearDown(() async {
        await closeFixtureServer();
        await fixture.directory.delete(recursive: true);
      });
      final a = 'http://127.0.0.1:${fixture.server?.port ?? 1}/waiting.mp4';
      final b = fixture.clip.path;
      const firstLink = 'https://catalog.test/first';
      const nextLink = 'https://catalog.test/second';
      final pendingAuto = Completer<List<StreamResult>>();
      final pendingManual = Completer<List<StreamResult>>();
      final oldChoice = StreamResult(
        url: fixture.staleClip?.path ?? a,
        source: 'First',
      );
      final newChoice = StreamResult(url: b, source: 'Second');
      final catalog = _Catalog()
        ..choices = const [
          StreamResult(
            url: firstLink,
            source: 'First',
            requiresResolution: true,
          ),
          StreamResult(
            url: nextLink,
            source: 'Second',
            requiresResolution: true,
          ),
        ]
        ..results[firstLink] = heldExtractor
            ? pendingAuto.future
            : Future.value([oldChoice])
        ..results[nextLink] = manual
            ? pendingManual.future
            : Future.value([newChoice]);
      if (episodeReplacesServer || failedFullscreen) catalog.choices = const [];
      final episode = _episode(
        7,
      ).copyWith(name: wide ? 'The Night Station' : 'وصول القطار', season: 2);
      final nextEpisode = _episode(8)
          .copyWith(name: wide ? 'Next Station' : 'المحطة التالية', season: 2);
      final item = _item([episode, if (!unavailableFullscreen) nextEpisode])
          .copyWith(title: wide ? 'City of Stars' : 'مدينة النجوم');
      final playback =
          (episodeReplacesServer
                ? _EpisodeChoicePlayback()
                : _SilentRoutePlayback())
            ..observePositionResets = shortBookmark;
      final history =
          (exactArchive
                ? _EpisodeChoiceHistory(nextEpisode)
                : _HistoryRepository())
            ..position = manual || fullscreenList
                ? 42000
                : (shortBookmark ? 4000 : 0);
      final archive = exactArchive ? _EpisodeChoiceArchive(nextEpisode) : null;
      final settings = _StartupSettingsRepository();
      final bookmark = HistoryItem(
        item: item,
        position: history.position,
        duration: 60000,
        lastEpisodeUrl: episode.url,
        season: episode.season,
        episode: episode.episode,
        timestamp: 1,
      );
      final account = _Account();
      addTearDown(() => account.pending.complete());
      final scope = ProviderContainer(
        overrides: [
          app_player.playerControllerProvider.overrideWith(() => playback),
          storageServiceProvider.overrideWithValue(_RowStorage()),
          episodeWatchRepositoryProvider.overrideWithValue(_RowWatched()),
          watchHistoryProvider.overrideWith(_History.new),
          continueWatchingProvider.overrideWith(_ContinueWatching.new),
          downloadsProvider.overrideWith(_RowDownloads.new),
          downloadedFilesProvider.overrideWith(
            () => archive ?? (_Files()..saved = false),
          ),
          logicalDownloadStoreV2Provider.overrideWithValue(
            InMemoryLogicalDownloadStoreV2(),
          ),
          extensionManagerProvider.overrideWith(() => _Extensions(catalog)),
          activeProviderProvider.overrideWithValue(catalog),
          animeDataSourceSettingsProvider.overrideWith(_ArtworkSettings.new),
          playerSettingsProvider.overrideWith(_Settings.new),
          generalSettingsProvider.overrideWith(_Automatic.new),
          settingsRepositoryProvider.overrideWithValue(settings),
          historyRepositoryProvider.overrideWithValue(history),
          animeWitcherAccountServiceProvider.overrideWithValue(account),
          deviceProfileProvider.overrideWithValue(
            const AsyncData(DeviceProfile()),
          ),
        ],
      );
      addTearDown(scope.dispose);
      const entry = ValueKey('open-silent-episode');
      const boundary = ValueKey('silent-episode-surface');
      final route = PlayerRoute(
        $extra: PlayerRouteExtra(
          item: item,
          episode: episode,
          videoUrl: episode.url,
          progressUrl: episode.url,
          autoSelectEpisodeSource: true,
        ),
      );
      PlayerRouteExtra? opened;
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (context, _) => Scaffold(
              body: Center(
                child: shortBookmark || manual || fullscreenList
                    ? SizedBox(
                        height: 190,
                        child: ContinueWatchingCard(
                          key: entry,
                          historyItem: bookmark,
                        ),
                      )
                    : TextButton(
                        key: entry,
                        onPressed: () => route.push<void>(context),
                        child: const Text('تشغيل الحلقة'),
                      ),
              ),
            ),
          ),
          GoRoute(
            path: '/player',
            pageBuilder: (context, state) {
              opened = state.extra! as PlayerRouteExtra;
              return PlayerRoute($extra: opened!).buildPage(context, state);
            },
          ),
        ],
      );
      addTearDown(router.dispose);
      Future<void> pumpBackendUntil(bool Function() condition) async {
        for (var i = 0; i < 55 && !condition(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
      }

      try {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: scope,
            child: RepaintBoundary(
              key: boundary,
              child: MaterialApp.router(
                debugShowCheckedModeBanner: false,
                routerConfig: router,
                locale: Locale(wide ? 'en' : 'ar'),
                theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(entry));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 540));
        if (fullscreenEpisodes != null) {
          expect(opened?.progressUrl, episode.url);
          expect(opened?.episode?.season, 2);
          await _exerciseFullscreenStartupEpisodes(
            tester: tester,
            scope: scope,
            playback: playback,
            catalog: catalog,
            episode: episode,
            next: nextEpisode,
            archive: archive!,
            clip: fixture.clip,
            stale: fixture.staleClip!,
            pendingAuto: pendingAuto,
            autoLink: firstLink,
            scenario: fullscreenEpisodes,
            settings: settings,
            entry: entry,
            boundary: boundary,
            pumpBackendUntil: pumpBackendUntil,
          );
          return;
        }
        if (episodeReplacesServer) {
          expect(opened?.progressUrl, episode.url);
          expect(opened?.episode?.season, 2);
          await _exerciseLatestEpisodeIntent(
            tester: tester,
            scope: scope,
            playback: playback as _EpisodeChoicePlayback,
            catalog: catalog,
            episode: episode,
            next: nextEpisode,
            archive: archive!,
            previousServer: fixture.staleClip!,
            savedNext: fixture.clip,
            manualLink: nextLink,
            pendingManual: pendingManual,
            wide: wide,
            settings: settings,
            entry: entry,
            boundary: boundary,
            pumpBackendUntil: pumpBackendUntil,
          );
          return;
        }
        if (replacesResume) {
          expect(opened?.progressUrl, episode.url);
          expect(opened?.episode?.season, 2);
          await _exerciseResumeReplacement(
            tester: tester,
            scope: scope,
            playback: playback,
            catalog: catalog,
            episode: episode,
            settings: settings,
            sourceLinks: (automatic: firstLink, manual: nextLink),
            pendingManual: pendingManual,
            autoSource: oldChoice,
            chosenSource: newChoice,
            requested: requested,
            entry: entry,
            boundary: boundary,
            pumpBackendUntil: pumpBackendUntil,
          );
          return;
        }
        if (manualOutcome != null) {
          await _exerciseManualStartup(
            tester: tester,
            scope: scope,
            playback: playback,
            catalog: catalog,
            episode: episode,
            history: history,
            settings: settings,
            openedRoute: () => opened,
            sourceLinks: (automatic: firstLink, manual: nextLink),
            pendingAuto: pendingAuto,
            pendingManual: pendingManual,
            autoSource: oldChoice,
            chosenSource: newChoice,
            outcome: manualOutcome,
            entry: entry,
            boundary: boundary,
            pumpBackendUntil: pumpBackendUntil,
          );
          return;
        }
        await pumpBackendUntil(
          () =>
              requested.isNotEmpty &&
              (shortBookmark
                  ? playback.realZeroPositionEvents > 0
                  : playback.initialOpenReturned),
        );
        final screen = tester.element(find.byType(PlayerScreen));
        final episodeRoute = ModalRoute.of(screen)!;
        expect(episodeRoute.isCurrent, isTrue);
        // Native A is requesting media but the test server has not delivered
        // one byte. Its reset is a real native event, not a decoded frame.
        expect(opened?.progressUrl, episode.url);
        expect(opened?.episode?.season, 2);
        if (shortBookmark) {
          expect(playback.realZeroPositionEvents, greaterThan(0));
          expect(playback.initialOpenReturned, isFalse);
          expect(playback.player.state.playing, isFalse);
          await tester.pump(const Duration(milliseconds: 220));
          await captureArabicSurface(
            tester,
            boundary,
            'short-resume-zero-reset',
          );
          debugPrintSynchronously(
            'SHORT_RESUME native reset events=${playback.realZeroPositionEvents} '
            'position=${playback.player.state.position.inMilliseconds} '
            'confirmed=${playback.hasConfirmedPlaybackFrame} '
            'phase=${playback.currentState.uiPhase.kind.name} '
            'buffer=${playback.player.state.buffer.inMilliseconds}',
          );
        } else {
          expect(playback.initialOpenReturned, isTrue);
        }
        expect(requested, ['/waiting.mp4']);
        expect(playback.player.state.playlist.medias.single.uri, a);
        expect(playback.player.state.position, Duration.zero);
        final confirmedAtReset = playback.hasConfirmedPlaybackFrame;
        final phaseAtReset = playback.currentState.uiPhase.kind;
        expect(playback.currentState.errorMessage, isNull);
        expect(
          find.byKey(const Key('playerSettingsButton')).hitTestable(),
          findsOneWidget,
        );
        expect(catalog.extractions, [firstLink]);
        await tester.pump(const Duration(seconds: 28));
        expect(catalog.extractions, [firstLink]);
        await tester.pump(const Duration(seconds: 3));
        await pumpBackendUntil(
          () =>
              playback.currentState.currentStream?.source == 'Second' &&
              playback.hasConfirmedPlaybackFrame,
        );
        await tester.pump(const Duration(milliseconds: 240));
        await captureArabicSurface(
          tester,
          boundary,
          shortBookmark
              ? 'short-resume-recovery-window'
              : 'silent-auto-episode',
        );
        debugPrintSynchronously(
          'SILENT_START actual route current=${episodeRoute.isCurrent} accepted=${playback.initialOpenReturned} position=${playback.player.state.position.inMilliseconds} phase=${playback.currentState.uiPhase.kind.name} source=${playback.currentState.currentStream?.source} extractions=${catalog.extractions.length}',
        );
        expect(confirmedAtReset, isFalse);
        expect(phaseAtReset, PlaybackUiPhaseKind.bufferingInitial);
        expect(catalog.sourceRequests, [episode.url]);
        expect(catalog.extractions, [firstLink, nextLink]);
        expect(playback.currentState.currentStream?.url, b);
        if (shortBookmark) {
          expect(
            playback.player.state.position.inMilliseconds,
            greaterThanOrEqualTo(3000),
            reason: 'Working source should seek to the short bookmark',
          );
        }
        expect(playback.hasConfirmedPlaybackFrame, isTrue);
        expect(playback.currentState.uiPhase.isIdle, isTrue);
        expect(
          tester
              .widget<AnimeWitcherPlayerControls>(
                find.byType(AnimeWitcherPlayerControls),
              )
              .waitingForEpisodeFrame,
          isFalse,
        );
        if (checkIosTexture) {
          // The output token is mocked, but PlayerRoute, the real MediaKit
          // decoder and its Video/FittedBox/Texture widget wiring are live.
          final textureFinder = find.byWidgetPredicate(
            (widget) => widget is Texture && widget.textureId == 117,
          );
          expect(textureFinder, findsOneWidget);
          expect(
            tester.getRect(textureFinder).width * tester.view.devicePixelRatio,
            greaterThan(320), // The 320x180 mock drawable is still retained.
          );
          expect(
            tester.widget<Texture>(textureFinder).filterQuality,
            FilterQuality.low,
          );
          final settings = scope.read(playerSettingsProvider).value!;
          expect(settings.anime4kEnabled, isFalse);
          expect(settings.adaptiveLines.name, 'off');
        }
        expect(playback.currentState.activeEpisodeUrl, episode.url);
        expect(playback.currentEpisode!.season, 2);
        expect(tester.element(find.byType(PlayerScreen)), same(screen));
        expect(episodeRoute.isCurrent, isTrue);
        expect(
          scope.read(generalSettingsProvider).autoSelectStreamSource,
          isTrue,
        );
        // A fresh user-selected episode starts another silent automatic
        // attempt on the same player. Back must retire it, not fire its backup.
        final secondA =
            'http://127.0.0.1:${fixture.server!.port}/waiting-next.mp4';
        catalog.results[firstLink] = Future.value([
          StreamResult(url: secondA, source: 'First'),
        ]);
        final nextCard = find.byWidgetPredicate(
          (widget) =>
              widget is EpisodeCard && widget.episode.url == nextEpisode.url,
        );
        await tester.tap(nextCard.hitTestable());
        await tester.pump();
        await pumpBackendUntil(
          () =>
              requested.contains('/waiting-next.mp4') &&
              playback.currentState.uiPhase.kind ==
                  PlaybackUiPhaseKind.bufferingInitial,
        );
        expect(requested, ['/waiting.mp4', '/waiting-next.mp4']);
        expect(playback.currentState.activeEpisodeUrl, nextEpisode.url);
        expect(playback.currentState.currentStream?.url, secondA);
        expect(playback.hasConfirmedPlaybackFrame, isFalse);
        expect(catalog.extractions, [firstLink, nextLink, firstLink]);
        await tester.pump(const Duration(seconds: 28));
        await tester.tap(find.byType(AppBackButton).hitTestable().first);
        await tester.pump();
        expect(playback.isDisposed, isTrue);
        // Release the synthetic peer after the actual Back retires ownership,
        // while this widget test can still pump native teardown completions.
        await tester.runAsync(closeFixtureServer);
        await pumpBackendUntil(
          () => find.byKey(entry).hitTestable().evaluate().isNotEmpty,
        );
        await tester.pump(const Duration(seconds: 4));
        expect(find.byKey(entry).hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
        expect(episodeRoute.isCurrent, isFalse);
        expect(catalog.sourceRequests, [episode.url, nextEpisode.url]);
        expect(catalog.extractions, [firstLink, nextLink, firstLink]);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        if (archive != null && !archive.lookup.isCompleted) {
          archive.lookup.complete(null);
        }
        if (!pendingAuto.isCompleted) pendingAuto.complete(const []);
        if (!pendingManual.isCompleted) pendingManual.complete(const []);
        if (fixture.server != null) await tester.runAsync(closeFixtureServer);
        await pumpBackendUntil(
          () =>
              !playback.hasInitializedPlayer ||
              (playback.player.platform! as media.NativePlayer).disposed,
        );

        // Drain the native engine's delayed mpv_terminate_destroy callback.
        await tester.pump(const Duration(seconds: 6));
        for (final pending in [...catalog.episodes, ...catalog.artwork]) {
          if (!pending.isCompleted) pending.complete(const []);
        }
        await tester.pump();
      }
    },
    skip: !Platform.isLinux || library == null,
    variant: checkIosTexture
        ? TargetPlatformVariant.only(TargetPlatform.iOS)
        : const DefaultTestVariant(),
  );
}

Future<void> _exerciseManualStartup({
  required WidgetTester tester,
  required ProviderContainer scope,
  required _SilentRoutePlayback playback,
  required _Catalog catalog,
  required Episode episode,
  required _HistoryRepository history,
  required _StartupSettingsRepository settings,
  required PlayerRouteExtra? Function() openedRoute,
  required ({String automatic, String manual}) sourceLinks,
  required Completer<List<StreamResult>> pendingAuto,
  required Completer<List<StreamResult>> pendingManual,
  required StreamResult autoSource,
  required StreamResult chosenSource,
  required ManualStartupOutcome outcome,
  required Key entry,
  required Key boundary,
  required Future<void> Function(bool Function()) pumpBackendUntil,
}) async {
  final screenFinder = find.byType(PlayerScreen);
  final gear = find.byKey(const Key('playerSettingsButton'));
  final alternative = find.text('Second');
  await pumpBackendUntil(() => catalog.extractions.isNotEmpty);
  expect(catalog.extractions, [sourceLinks.automatic]);
  expect(catalog.sourceRequests, [episode.url]);
  final screen = tester.element(screenFinder);
  final route = ModalRoute.of(screen)!;
  final initialPreferences = scope.read(generalSettingsProvider);
  final native = playback.player;
  final openedPaths = <String>[];
  final opens = native.stream.playlist.listen((playlist) {
    if (playlist.medias.length != 1) return;
    final uri = playlist.medias.single.uri;
    if (openedPaths.isEmpty || openedPaths.last != uri) openedPaths.add(uri);
  });

  Future<void> chooseAlternate() async {
    expect(gear.hitTestable(), findsOneWidget);
    await tester.tap(gear.hitTestable());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    await pumpBackendUntil(
      () => alternative.hitTestable().evaluate().isNotEmpty,
    );
    expect(alternative.hitTestable(), findsOneWidget);
    await tester.tap(alternative.hitTestable());
    await tester.pump();
  }

  try {
    expect(openedRoute()?.progressUrl, episode.url);
    expect(openedRoute()?.episode?.season, 2);
    expect(route.isCurrent, isTrue);
    expect(native.state.playlist.medias, isEmpty);
    await chooseAlternate();
    expect(catalog.extractions, [sourceLinks.automatic, sourceLinks.manual]);
    expect(catalog.sourceRequests, [episode.url]);
    if (outcome == ManualStartupOutcome.back) {
      await tester.tap(find.byType(AppBackButton).hitTestable().first);
      await tester.pump();
      expect(playback.isDisposed, isTrue);
      pendingAuto.complete([autoSource]);
      pendingManual.complete([chosenSource]);
      await pumpBackendUntil(
        () => find.byKey(entry).hitTestable().evaluate().isNotEmpty,
      );
      await tester.pump(const Duration(milliseconds: 420));
      expect(find.byKey(entry).hitTestable(), findsOneWidget);
      expect(route.isCurrent, isFalse);
      expect(openedPaths, isEmpty);
      expect(catalog.extractions, [sourceLinks.automatic, sourceLinks.manual]);
      expect(catalog.sourceRequests, [episode.url]);
      expect(settings.sourcePreferenceWrites, isEmpty);
      expect(tester.takeException(), isNull);
      return;
    }

    if (outcome == ManualStartupOutcome.rejected) {
      pendingAuto.completeError(
        const ProviderRateLimitException('Old automatic server result'),
      );
    } else {
      pendingAuto.complete([autoSource]);
    }
    // Same visible checkpoint for stock and candidate. The earlier resolver
    // has completed; the user's choice has definitely not done so.
    for (var i = 0; i < 36; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    final stillWaiting = tester
        .widget<AnimeWitcherPlayerControls>(
          find.byType(AnimeWitcherPlayerControls),
        )
        .waitingForEpisodeFrame;
    await captureArabicSurface(
      tester,
      boundary,
      'manual-startup-${outcome.name}-pending',
    );
    debugPrintSynchronously(
      'MANUAL_STARTUP ${outcome.name} pending '
      'opened=${openedPaths.map((file) => file.split('/').last).toList()} '
      'position=${native.state.position.inMilliseconds} waiting=$stillWaiting '
      'phase=${playback.currentState.uiPhase.kind.name} '
      'error=${playback.currentState.errorMessage}',
    );
    final pending = (
      opened: List.of(openedPaths),
      position: native.state.position,
      waiting: stillWaiting,
      error: playback.currentState.errorMessage,
      phase: playback.currentState.uiPhase.kind,
      extractions: List.of(catalog.extractions),
    );
    PlaybackUiPhaseKind? rejectedPhase;
    if (outcome == ManualStartupOutcome.rejected) {
      pendingManual.complete(const []);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      rejectedPhase = playback.currentState.uiPhase.kind;
      expect(route.isCurrent, isTrue);
      expect(catalog.sourceRequests, [episode.url]);
      // No automatic resubmission. The user can retry in the same player.
      catalog.results[sourceLinks.manual] = Future.value([chosenSource]);
      await chooseAlternate();
      expect(catalog.sourceRequests, [episode.url, episode.url]);
    } else {
      pendingManual.complete([chosenSource]);
    }

    await pumpBackendUntil(
      () =>
          playback.hasConfirmedPlaybackFrame &&
          playback.currentState.currentStream?.url == chosenSource.url,
    );
    await tester.pump(const Duration(milliseconds: 150));
    debugPrintSynchronously(
      'MANUAL_STARTUP ${outcome.name} complete '
      'opened=${openedPaths.map((file) => file.split('/').last).toList()} '
      'position=${native.state.position.inMilliseconds} '
      'phase=${playback.currentState.uiPhase.kind.name}',
    );
    final resumed = native.state.position.inMilliseconds;
    await captureArabicSurface(
      tester,
      boundary,
      'manual-startup-${outcome.name}-ready',
    );
    expect(pending.opened, isEmpty);
    expect(pending.position, Duration.zero);
    expect(pending.waiting, isTrue);
    expect(pending.error, isNull);
    expect(pending.phase, PlaybackUiPhaseKind.fetchingSources);
    expect(pending.extractions, [sourceLinks.automatic, sourceLinks.manual]);
    if (outcome == ManualStartupOutcome.rejected) {
      expect(rejectedPhase, PlaybackUiPhaseKind.error);
    }
    expect(openedPaths, [chosenSource.url]);
    expect(native.state.playing, isTrue);
    expect(resumed, closeTo(history.position, 1300));
    expect(playback.hasConfirmedPlaybackFrame, isTrue);
    expect(playback.currentState.uiPhase.isIdle, isTrue);
    expect(playback.currentState.errorMessage, isNull);
    expect(playback.currentState.activeEpisodeUrl, episode.url);
    expect(playback.currentEpisode, episode);
    expect(tester.element(screenFinder), same(screen));
    expect(route.isCurrent, isTrue);
    expect(
      tester
          .widget<AnimeWitcherPlayerControls>(
            find.byType(AnimeWitcherPlayerControls),
          )
          .waitingForEpisodeFrame,
      isFalse,
    );
    expect(catalog.extractions, [
      sourceLinks.automatic,
      sourceLinks.manual,
      if (outcome == ManualStartupOutcome.rejected) sourceLinks.manual,
    ]);
    if (outcome != ManualStartupOutcome.rejected) {
      expect(catalog.sourceRequests, [episode.url]);
    }
    expect(scope.read(generalSettingsProvider), same(initialPreferences));
    expect(settings.sourcePreferenceWrites, isEmpty);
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
}

Future<void> _exerciseResumeReplacement({
  required WidgetTester tester,
  required ProviderContainer scope,
  required _SilentRoutePlayback playback,
  required _Catalog catalog,
  required Episode episode,
  required _StartupSettingsRepository settings,
  required ({String automatic, String manual}) sourceLinks,
  required Completer<List<StreamResult>> pendingManual,
  required StreamResult autoSource,
  required StreamResult chosenSource,
  required List<String> requested,
  required Key entry,
  required Key boundary,
  required Future<void> Function(bool Function()) pumpBackendUntil,
}) async {
  final screenFinder = find.byType(PlayerScreen);
  final screen = tester.element(screenFinder);
  final route = ModalRoute.of(screen)!;
  final gear = find.byKey(const Key('playerSettingsButton'));
  final alternative = find.text('Second');
  final beforePreferences = scope.read(generalSettingsProvider);

  try {
    await pumpBackendUntil(
      () =>
          requested.isNotEmpty &&
          playback.currentState.uiPhase.kind ==
              PlaybackUiPhaseKind.bufferingInitial,
    );
    final native = playback.player;
    final originalSession = playback.currentState.sourceSessionId;
    expect(requested, ['/waiting.mp4']);
    expect(native.state.playlist.medias.single.uri, autoSource.url);
    expect(native.state.duration, Duration.zero);
    expect(native.state.position, Duration.zero);
    expect(native.state.playing, isFalse);
    expect(playback.initialOpenReturned, isFalse);
    expect(
      playback.currentState.uiPhase.kind,
      PlaybackUiPhaseKind.bufferingInitial,
    );
    debugPrintSynchronously(
      'RESUME_OWNER A accepted, waiting for duration/bookmark; '
      'position=${native.state.position.inMilliseconds} duration=${native.state.duration.inMilliseconds}',
    );

    expect(gear.hitTestable(), findsOneWidget);
    await tester.tap(gear.hitTestable());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    await pumpBackendUntil(
      () => alternative.hitTestable().evaluate().isNotEmpty,
    );
    await tester.tap(alternative.hitTestable());
    await tester.pump();
    expect(catalog.extractions, [sourceLinks.automatic, sourceLinks.manual]);
    expect(catalog.sourceRequests, [episode.url]);
    expect(native.state.playlist.medias.single.uri, autoSource.url);
    pendingManual.complete([chosenSource]);

    await pumpBackendUntil(
      () => native.state.duration >= const Duration(seconds: 55),
    );
    expect(native.state.playlist.medias.single.uri, chosenSource.url);
    expect(
      native.state.duration,
      greaterThanOrEqualTo(const Duration(seconds: 55)),
    );
    expect(playback.currentState.sourceSessionId, isNot(originalSession));
    // Capture the same checkpoint after the replacement's own duration.
    for (var i = 0; i < 28; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    final controls = find.byType(AnimeWitcherPlayerControls);
    final awaiting = tester
        .widget<AnimeWitcherPlayerControls>(controls)
        .waitingForEpisodeFrame;
    final replacementPosition = native.state.position;
    final replacementPlaying = native.state.playing;
    await captureArabicSurface(tester, boundary, 'manual-resume-replacement');
    debugPrintSynchronously(
      'RESUME_OWNER B opened=${native.state.playlist.medias.single.uri.endsWith("ready.y4m")} '
      'duration=${native.state.duration.inMilliseconds} '
      'position=${replacementPosition.inMilliseconds} playing=$replacementPlaying '
      'waiting=$awaiting phase=${playback.currentState.uiPhase.kind.name}',
    );
    if (!replacementPlaying) {
      // The old wait's existing duration deadline is not a workaround.
      await tester.pump(const Duration(seconds: 9));
      debugPrintSynchronously(
        'RESUME_OWNER B after old deadline: position=${native.state.position.inMilliseconds} '
        'playing=${native.state.playing} phase=${playback.currentState.uiPhase.kind.name}',
      );
    }
    expect(replacementPlaying, isTrue);
    expect(replacementPosition.inMilliseconds, closeTo(42000, 1700));
    expect(awaiting, isFalse);
    expect(playback.hasConfirmedPlaybackFrame, isTrue);
    expect(playback.currentState.uiPhase.isIdle, isTrue);
    expect(playback.currentState.errorMessage, isNull);
    expect(playback.currentState.currentStream?.url, chosenSource.url);
    expect(playback.currentState.activeEpisodeUrl, episode.url);
    expect(playback.currentEpisode, episode);
    expect(tester.element(screenFinder), same(screen));
    expect(route.isCurrent, isTrue);
    expect(catalog.sourceRequests, [episode.url]);
    expect(catalog.extractions, [sourceLinks.automatic, sourceLinks.manual]);
    expect(scope.read(generalSettingsProvider), same(beforePreferences));
    expect(settings.sourcePreferenceWrites, isEmpty);

    final pause = find.byType(PlayerPlayPauseButton).hitTestable();
    expect(pause, findsOneWidget);
    await tester.tap(pause);
    await tester.pump();
    await pumpBackendUntil(() => !native.state.playing);
    expect(native.state.playing, isFalse);
    await tester.pump(const Duration(seconds: 9));
    expect(native.state.playing, isFalse);
    expect(playback.currentState.currentStream?.url, chosenSource.url);
    expect(catalog.extractions, [sourceLinks.automatic, sourceLinks.manual]);
    expect(tester.takeException(), isNull);
  } finally {
    if (route.isCurrent) {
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
}

typedef _SilentControls = ({
  _Catalog catalog,
  _Player player,
  _CountedNavigationController controller,
  _HistoryRepository history,
  ProviderContainer container,
});

void _silentStartupControllerCases(
  _SilentControls Function() fixture,
  Future<void> Function() startAutomatic,
  Future<File> Function(String) fixtureClip,
) {
  const links = [
    StreamResult(
      url: 'https://catalog.test/a',
      source: 'First',
      requiresResolution: true,
    ),
    StreamResult(
      url: 'https://catalog.test/b',
      source: 'Second',
      requiresResolution: true,
    ),
    StreamResult(
      url: 'https://catalog.test/c',
      source: 'Manual',
      requiresResolution: true,
    ),
  ];
  const paths = [
    'https://synthetic.test/waiting.mp4',
    'https://synthetic.test/next.mp4',
    'https://synthetic.test/manual.mp4',
  ];
  void catalogue(_Catalog catalog, {int count = 2}) {
    catalog.choices = links.take(count).toList();
    for (var i = 0; i < count; i++) {
      catalog.results[links[i].url] = Future.value([
        StreamResult(url: paths[i], source: links[i].source),
      ]);
    }
  }

  for (final chosen in [0, 1]) {
    testWidgets(
      'manual start owns pending extraction (same server=${chosen == 0})',
      (tester) async {
        final (:catalog, :player, :controller, :history, container: _) =
            fixture();
        catalogue(catalog);
        history.position = 42000;
        player.value = player.value.copyWith(
          duration: const Duration(minutes: 24),
        );
        final automatic = Completer<List<StreamResult>>();
        final manual = Completer<List<StreamResult>>();
        catalog.results[links[0].url] = automatic.future;
        catalog.results[links[1].url] = manual.future;
        final startup = startAutomatic();
        Future<bool>? choice;
        final first = StreamResult(url: paths[0], source: 'First');
        final second = StreamResult(url: paths[1], source: 'Second');
        try {
          await tester.pump();
          expect(catalog.extractions, [links[0].url]);
          expect(await controller.episodeSources(), catalog.choices);
          choice = controller.switchToSource(links[chosen]);
          await tester.pump();
          automatic.complete([first]);
          await tester.pump();
          if (chosen == 1) {
            expect(player.opened, isEmpty);
            expect(controller.currentState.errorMessage, isNull);
            manual.complete([second]);
            await tester.pump();
          }
          expect(await choice, isTrue);
          expect(player.opened, [paths[chosen]]);
          expect(player.seeks, [const Duration(seconds: 42)]);
          expect(controller.currentState.activeEpisodeUrl, 'episode-1');
          expect(catalog.sourceRequests, ['episode-1']);
          expect(catalog.extractions, [
            links[0].url,
            if (chosen == 1) links[1].url,
          ]);
        } finally {
          if (!automatic.isCompleted) automatic.complete(const []);
          if (!manual.isCompleted) manual.complete(const []);
          await tester.pump();
          await startup;
          if (choice != null) await choice;
          // Drain the fixture's provider and startup subtitle callbacks.
          await tester.pump(const Duration(seconds: 3));
        }
      },
    );
  }

  testWidgets('a retired resume seek cannot block or release the replacement', (
    tester,
  ) async {
    final (:catalog, :player, :controller, :history, container: _) = fixture();
    catalogue(catalog);
    const bookmark = Duration(seconds: 42);
    history.position = bookmark.inMilliseconds;
    player.value = player.value.copyWith(duration: const Duration(minutes: 24));
    final oldSeek = Completer<void>();
    final newSeek = Completer<void>();
    player.holdNextSeek = oldSeek;
    final start = startAutomatic();
    Future<bool>? choice;
    try {
      await tester.pump();
      expect(player.opened, [paths[0]]);
      expect(player.seeks, [bookmark]);
      expect(player.state.playing, isFalse);
      final originalSession = controller.currentState.sourceSessionId;

      player.holdNextSeek = newSeek;
      choice = controller.switchToSource(links[1]);
      await tester.pump();
      expect(player.opened, [paths[0], paths[1]]);
      expect(player.seeks, [bookmark, bookmark]);
      expect(controller.currentState.sourceSessionId, isNot(originalSession));
      expect(controller.hasConfirmedPlaybackFrame, isFalse);

      // Complete only A's old acknowledgement while B is still held. It
      // does not mutate the replacement renderer's playhead in the fixture.
      player.settleSeek = false;
      oldSeek.complete();
      await tester.pump();
      await start;
      expect(player.state.position, Duration.zero);
      expect(player.state.playing, isFalse);
      expect(controller.hasConfirmedPlaybackFrame, isFalse);
      expect(
        controller.currentState.uiPhase.kind,
        PlaybackUiPhaseKind.bufferingInitial,
      );

      player.settleSeek = true;
      newSeek.complete();
      await tester.pump();
      expect(await choice, isTrue);
      expect(player.state.playing, isTrue);
      expect(player.state.position, bookmark);
      expect(controller.currentState.currentStream?.url, paths[1]);
      expect(controller.currentState.activeEpisodeUrl, 'episode-1');
      expect(controller.currentState.uiPhase.isIdle, isTrue);
      expect(catalog.sourceRequests, ['episode-1']);
      expect(catalog.extractions, [links[0].url, links[1].url]);
    } finally {
      if (!oldSeek.isCompleted) oldSeek.complete();
      if (!newSeek.isCompleted) newSeek.complete();
      await tester.pump();
      await start;
      if (choice != null) await choice;
      await tester.pump(const Duration(seconds: 3));
    }
  });

  testWidgets('a slow automatic open keeps making progress past the deadline', (
    tester,
  ) async {
    final (:catalog, :player, :controller, history: _, container: _) =
        fixture();
    catalogue(catalog);
    await startAutomatic();
    await tester.pump(const Duration(seconds: 28));
    expect(player.opened, [paths.first]);
    expect(controller.hasConfirmedPlaybackFrame, isFalse);
    // Real demuxer buffer-position growth, not a duplicate buffering flag or
    // an open return. The actual playback timeline is still at zero.
    player.value = player.value.copyWith(buffer: const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 4));
    expect(catalog.extractions, [links.first.url]);
    expect(controller.hasConfirmedPlaybackFrame, isFalse);
    player.advance(const Duration(milliseconds: 100));
    await tester.pump();
    await tester.pump(const Duration(seconds: 45));
    expect(controller.hasConfirmedPlaybackFrame, isTrue);
    expect(controller.currentState.currentStream?.url, paths.first);
    expect(catalog.sourceRequests, ['episode-1']);
    expect(catalog.extractions, [links.first.url]);
    expect(player.opened, [paths.first]);
  });

  testWidgets('the automatic silence window starts after accepted open', (
    tester,
  ) async {
    final (:catalog, :player, :controller, history: _, container: _) =
        fixture();
    catalogue(catalog);
    final open = Completer<void>();
    player.pendingOpen = open;
    final start = startAutomatic();
    try {
      await tester.pump();
      expect(player.opened, [paths.first]);
      await tester.pump(const Duration(seconds: 32));
      expect(catalog.extractions, [links.first.url]);
      player.pendingOpen = null;
      open.complete();
      await start;
      await tester.pump(const Duration(seconds: 28));
      expect(catalog.extractions, [links.first.url]);
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(catalog.extractions, [links[0].url, links[1].url]);
      expect(player.opened, [paths[0], paths[1]]);
      expect(controller.currentState.activeEpisodeUrl, 'episode-1');
      await tester.pump(const Duration(seconds: 3));
    } finally {
      player.pendingOpen = null;
      if (!open.isCompleted) open.complete();
      await start;
    }
  });

  testWidgets(
    'silent fallback preserves seek and rejects retired source events',
    (tester) async {
      final (:catalog, :player, :controller, :history, container: _) =
          fixture();
      catalogue(catalog);
      final backup = Completer<List<StreamResult>>();
      catalog.results[links[1].url] = backup.future;
      history.position = 42000;
      player.value = player.value.copyWith(
        duration: const Duration(minutes: 24),
      );
      player.settleSeek = false;
      final start = startAutomatic();
      try {
        await tester.pump();
        await tester.pump(const Duration(seconds: 4));
        expect(player.opened, [paths[0]]);
        expect(player.seeks, [const Duration(seconds: 42)]);
        expect(controller.hasConfirmedPlaybackFrame, isFalse);
        await tester.pump(const Duration(seconds: 28));
        expect(catalog.extractions, [links[0].url, links[1].url]);
        final backupSession = controller.currentState.sourceSessionId;
        // A late shared backend event still belongs to A while the B link is
        // resolving. There is no legitimate replacement presenter yet.
        player.advance(const Duration(milliseconds: 400));
        player.errors.add('Late synthetic event from A');
        await tester.pump();
        expect(controller.hasConfirmedPlaybackFrame, isFalse);
        expect(controller.currentState.sourceSessionId, backupSession);
        expect(
          controller.currentState.uiPhase.kind,
          PlaybackUiPhaseKind.fetchingSources,
        );
        player.settleSeek = true;
        backup.complete([StreamResult(url: paths[1], source: 'Second')]);
        await tester.pump();
        expect(player.opened, [paths[0], paths[1]]);
        expect(player.seeks, List.filled(2, const Duration(seconds: 42)));
        expect(player.value.position, const Duration(seconds: 42));
        expect(controller.currentState.activeEpisodeUrl, 'episode-1');
        expect(controller.hasConfirmedPlaybackFrame, isTrue);
        expect(controller.currentState.currentStream?.refreshUrl, links[1].url);
        expect(catalog.sourceRequests, ['episode-1']);
      } finally {
        if (!backup.isCompleted) backup.complete(const []);
        await tester.pump(const Duration(seconds: 9));
        await start;
      }
    },
  );

  testWidgets('a manual choice before timeout owns the unresolved startup', (
    tester,
  ) async {
    final (:catalog, :player, :controller, history: _, :container) = fixture();
    catalogue(catalog, count: 3);
    final manual = Completer<List<StreamResult>>();
    catalog.results[links[2].url] = manual.future;
    await startAutomatic();
    await tester.pump(const Duration(seconds: 29));
    final choice = controller.switchToSource(links[2]);
    try {
      await tester.pump(const Duration(seconds: 10));
      expect(catalog.extractions, [links[0].url, links[2].url]);
      expect(player.opened, [paths[0]]);
      expect(controller.currentState.errorMessage, isNull);
      manual.complete([StreamResult(url: paths[2], source: 'Manual')]);
      await tester.pump();
      expect(await choice, isTrue);
      player.advance(const Duration(milliseconds: 100));
      await tester.pump();
      expect(player.opened, [paths[0], paths[2]]);
      expect(catalog.sourceRequests, ['episode-1']);
      final settings = container.read(generalSettingsProvider);
      expect(settings.autoSelectStreamSource, isTrue);
      expect(settings.streamServerPriority, ['First', 'Second']);
      await tester.pump(const Duration(seconds: 3));
    } finally {
      if (!manual.isCompleted) manual.complete(const []);
      await choice;
    }
  });

  for (final cause in ['pause', 'background', 'offline']) {
    testWidgets('silence excludes $cause time and gets a fresh active window', (
      tester,
    ) async {
      final (:catalog, :player, :controller, history: _, container: _) =
          fixture();
      catalogue(catalog);
      await startAutomatic();
      await tester.pump(const Duration(seconds: 29));
      Future<void> notifyConnectivity(String value) async {
        final done = Completer<void>();
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'dev.fluttercommunity.plus/connectivity_status',
          const StandardMethodCodec().encodeSuccessEnvelope([value]),
          (_) => done.complete(),
        );
        await done.future;
        await tester.pump();
      }

      switch (cause) {
        case 'pause':
          await controller.pause();
        case 'background':
          controller.setAppBackgrounded(true);
        case 'offline':
          await notifyConnectivity('none');
      }
      await tester.pump(const Duration(seconds: 40));
      expect(catalog.extractions, [links[0].url]);
      expect(controller.currentState.errorMessage, isNull);
      switch (cause) {
        case 'pause':
          await controller.play();
        case 'background':
          controller.setAppBackgrounded(false);
        case 'offline':
          await notifyConnectivity('wifi');
      }
      await tester.pump(const Duration(seconds: 29));
      expect(catalog.extractions, [links[0].url]);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(player.opened, [paths[0], paths[1]]);
      expect(catalog.extractions, [links[0].url, links[1].url]);
      await tester.pump(const Duration(seconds: 3));
    });
  }

  for (final kind in ['local', 'live', 'explicit']) {
    testWidgets('$kind opening never probes a server because of silence', (
      tester,
    ) async {
      final (:catalog, :player, :controller, history: _, container: _) =
          fixture();
      catalogue(catalog);
      final episode = _episode(1);
      String actual = paths.first;
      if (kind == 'local') {
        final file = (await tester.runAsync(() => fixtureClip('not-remote')))!;
        actual = file.path;
        catalog.results[links.first.url] = Future.value([
          StreamResult(url: actual, source: 'First'),
        ]);
      }
      final start = controller.init(
        player: player,
        item: _item(
          [episode],
          type: kind == 'live'
              ? MultimediaContentType.livestream
              : MultimediaContentType.anime,
        ),
        videoUrl: episode.url,
        episode: episode,
        autoSelectEpisodeSource: kind != 'explicit',
        selectedSource: kind == 'explicit'
            ? StreamResult(url: actual, source: 'Selected')
            : null,
      );
      for (var i = 0; i < 12 && player.opened.isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(player.opened, [actual]);
      await start;
      await tester.pump(const Duration(seconds: 65));
      expect(player.opened, [actual]);
      expect(catalog.extractions, [if (kind != 'explicit') links.first.url]);
      expect(controller.currentState.errorMessage, isNull);
    });
  }

  testWidgets('the silent fallback still respects terminal provider limits', (
    tester,
  ) async {
    final (:catalog, :player, :controller, history: _, container: _) =
        fixture();
    catalogue(catalog, count: 3);
    final rejected = Completer<List<StreamResult>>();
    catalog.results[links[1].url] = rejected.future;
    await startAutomatic();
    await tester.pump(const Duration(seconds: 31));
    expect(catalog.extractions, [links[0].url, links[1].url]);
    rejected.completeError(
      const ProviderRateLimitException('fixture rate limit'),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 33));
    expect(catalog.extractions, [links[0].url, links[1].url]);
    expect(player.opened, [paths[0]]);
    expect(controller.currentState.errorMessage, 'fixture rate limit');
    expect(controller.canChooseEpisodeSource, isTrue);
    // Reading the provider can schedule Riverpod's zero-delay disposal.
    await tester.pump(const Duration(milliseconds: 1));
  });
}
