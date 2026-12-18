part of 'player_nonblocking_start_test.dart';

// Keep the real PlayerRoute, PlayerScreen, controller and native open. Our
// streamer URLs are a test-only loopback endpoint and a generated local clip.
class _SilentRoutePlayback extends app_player.PlayerController {
  bool initialOpenReturned = false;
  int realZeroPositionEvents = 0;
  bool observePositionResets = false;

  @override
  Future<void> init({
    required media.Player player,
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
    final native = player.platform! as media.NativePlayer;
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

void registerNativeSilentStartupRouteTests({bool shortBookmark = false}) {
  final library = Platform.environment['ANIMEWITCHER_TEST_LIBMPV'];
  testWidgets(
    shortBookmark
        ? 'Continue Watching keeps loading on a real native zero reset and recovers'
        : 'silent accepted automatic source falls back in the same Episode route',
    (tester) async {
      final nativeTest = media.NativePlayer.test;
      media.NativePlayer.test = true;
      addTearDown(() => media.NativePlayer.test = nativeTest);
      media.MediaKit.ensureInitialized(libmpv: library);
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(428, 926);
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
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((request) {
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
        return (server: server, directory: directory, clip: clip);
      }))!;
      bool serverClosed = false;
      Future<void> closeFixtureServer() async {
        if (serverClosed) return;
        serverClosed = true;
        await fixture.server.close(force: true);
      }

      addTearDown(() async {
        await closeFixtureServer();
        await fixture.directory.delete(recursive: true);
      });
      final a = 'http://127.0.0.1:${fixture.server.port}/waiting.mp4';
      final b = fixture.clip.path;
      const firstLink = 'https://catalog.test/first';
      const nextLink = 'https://catalog.test/second';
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
        ..results[firstLink] = Future.value([
          StreamResult(url: a, source: 'First'),
        ])
        ..results[nextLink] = Future.value([
          StreamResult(url: b, source: 'Second'),
        ]);
      final episode = _episode(7).copyWith(name: 'وصول القطار', season: 2);
      final nextEpisode = _episode(8)
          .copyWith(name: 'المحطة التالية', season: 2);
      final item = _item([episode, nextEpisode])
          .copyWith(title: 'مدينة النجوم');
      final playback = _SilentRoutePlayback()
        ..observePositionResets = shortBookmark;
      final history = _HistoryRepository()..position = shortBookmark ? 4000 : 0;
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
          downloadedFilesProvider.overrideWith(() => _Files()..saved = false),
          logicalDownloadStoreV2Provider.overrideWithValue(
            InMemoryLogicalDownloadStoreV2(),
          ),
          extensionManagerProvider.overrideWith(() => _Extensions(catalog)),
          activeProviderProvider.overrideWithValue(catalog),
          animeDataSourceSettingsProvider.overrideWith(_ArtworkSettings.new),
          playerSettingsProvider.overrideWith(_Settings.new),
          generalSettingsProvider.overrideWith(_Automatic.new),
          settingsRepositoryProvider.overrideWithValue(_SettingsRepository()),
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
                child: shortBookmark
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
                locale: const Locale('ar'),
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
          await captureArabicSurface(tester, boundary, 'short-resume-zero-reset');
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
          shortBookmark ? 'short-resume-recovery-window' : 'silent-auto-episode',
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
            'http://127.0.0.1:${fixture.server.port}/waiting-next.mp4';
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
        await tester.runAsync(closeFixtureServer);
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
  );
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
