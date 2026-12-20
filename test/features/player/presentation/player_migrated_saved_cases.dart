part of 'player_nonblocking_start_test.dart';

class _MigratedStorage extends _RowStorage {
  final sidecars = <String, Map<String, dynamic>>{};

  @override
  Future<Map<String, Map<String, dynamic>>> getAllDownloadMetadata() async =>
      Map.of(sidecars);
}

class _MigratedPaths extends PathProviderPlatform {
  _MigratedPaths(this.root);

  final String root;

  @override
  Future<String?> getApplicationSupportPath() async => root;
  @override
  Future<String?> getApplicationDocumentsPath() async => root;
  @override
  Future<String?> getTemporaryPath() async => root;
}

class _ArchiveNoTransport implements BackgroundDownloaderGateway {
  int starts = 0;
  final removals = <String>[];

  @override
  Future<void> initialize() async {}
  @override
  Future<List<DownloadTransportHandle>> rehydrate() async => const [];
  @override
  Future<DownloadTransportHandle?> attach(String taskId) async => null;
  @override
  Future<void> removeTracking(String taskId) async => removals.add(taskId);
  @override
  Future<DownloadTransportHandle> start(DownloadTaskSpecV2 spec) async {
    starts++;
    throw StateError('A saved episode must not start a download');
  }
}

class _MigratedHistoryRepository extends _HistoryRepository {
  _MigratedHistoryRepository(this.episodeUrl);
  final String episodeUrl;
  final reads = <String>[];

  @override
  int getEpisodePosition(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) {
    reads.add(url);
    return url == episodeUrl && season == 1 && episode == 2 ? 4000 : 0;
  }
}

class _HeldPlaybackArchiveRead extends Fake implements LogicalDownloadStoreV2 {
  _HeldPlaybackArchiveRead(this.store);

  final LogicalDownloadStoreV2 store;
  Completer<void>? nextLookup;
  int reads = 0;
  bool entered = false;

  @override
  Future<List<LogicalDownloadRecordV2>> all() async {
    reads++;
    final hold = nextLookup;
    if (hold != null) {
      nextLookup = null;
      entered = true;
      await hold.future;
    }
    return store.all();
  }

  @override
  Future<LogicalDownloadRecordV2?> get(DownloadLogicalId id) => store.get(id);
}

enum ArchiveSelectionDuringLookup { holdWithTouch, clearWithKeyboard }

class _ObservedArchiveFiles extends DownloadedFiles {
  final resolved = <(String?, String?)>[];

  @override
  Future<File?> resolveFile(
    MultimediaItem item, {
    Episode? episode,
    String? logicalId,
  }) async {
    final file = await super.resolveFile(
      item,
      episode: episode,
      logicalId: logicalId,
    );
    resolved.add((logicalId, file?.path));
    return file;
  }
}

/// Real DownloadsScreen and its V2 projection route into the real PlayerScreen.
/// Only OS services, account and catalogue calls are synthetic.
void registerMigratedSavedEpisodeRouteTest({
  bool leaveCompletedDuringLookup = false,
  HomeResumeReturn? homeReturn,
  ArchiveSelectionDuringLookup? archiveSelection,
}) {
  final selectionOpen = archiveSelection != null;
  final keyboard =
      archiveSelection == ArchiveSelectionDuringLookup.clearWithKeyboard;
  final library = Platform.environment['ANIMEWITCHER_TEST_LIBMPV'];
  testWidgets(
    switch (homeReturn) {
      HomeResumeReturn.promotion =>
        'real playback progress promotes the home card and Back lands on it',
      HomeResumeReturn.interrupted =>
        'Back from a paused startup keeps the saved Continue Watching position',
      HomeResumeReturn.explicitRestart =>
        'an explicit seek to zero after playback still saves the start',
      HomeResumeReturn.pendingPromotion =>
        'saved Play survives same-home promotion beyond the built rail',
      null => switch (archiveSelection) {
        ArchiveSelectionDuringLookup.holdWithTouch =>
          'Completed selection stays visible when an older saved open finishes',
        ArchiveSelectionDuringLookup.clearWithKeyboard => 'clearing Completed keyboard selection cannot revive an older saved open',
        null =>
          leaveCompletedDuringLookup
              ? 'leaving Completed retires a pending saved video open'
              : 'Completed and the episode page resolve the same migrated episode offline',
      },
    },
    (tester) async {
      final nativeTest = media.NativePlayer.test;
      media.NativePlayer.test = true;
      addTearDown(() => media.NativePlayer.test = nativeTest);
      media.MediaKit.ensureInitialized(libmpv: library);
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = keyboard
            ? const Size(1040, 800)
            : selectionOpen
            ? const Size(390, 844)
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
        return call.method == 'create' ? {'id': 87} : null;
      });
      mock(const MethodChannel('VideoViewPlugin/87'), (_) async => null);
      mock(
        const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
        (_) async => null,
      );
      mock(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'),
        (_) async => <String>['none'],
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
                'id': 119,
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

      final folder = (await tester.runAsync(() async {
        await loadArabicSurfaceFonts();
        if (Platform.environment['ANIMEWITCHER_TEST_SHOTS'] != null) {
          await (FontLoader('packages/lucide_icons_flutter/Lucide200')..addFont(
                rootBundle.load(
                  'packages/lucide_icons_flutter/assets/build_font/LucideVariable-w200.ttf',
                ),
              ))
              .load();
        }
        return Directory.systemTemp.createTemp('aw-migrated-episode-');
      }))!;
      final oldPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _MigratedPaths(folder.path);
      addTearDown(() => PathProviderPlatform.instance = oldPaths);
      addTearDown(() => folder.delete(recursive: true));

      final source = _Catalog();
      final pendingPromotion = homeReturn == HomeResumeReturn.pendingPromotion;
      final first = pendingPromotion
          ? _episode(6).copyWith(
              season: 2,
              name: 'الرحلة الأولى',
              dubStatus: DubStatus.subbed,
            )
          : _episode(1).copyWith(name: 'الرحلة الأولى');
      final next = pendingPromotion
          ? _episode(7).copyWith(
              season: 2,
              name: 'وصول القطار',
              dubStatus: DubStatus.subbed,
            )
          : _episode(2).copyWith(name: 'وصول القطار');
      final savedKey = homeReturn == null
          ? 'catalog-before-migration/2'
          : next.url;
      final work = _item([first, next])
          .copyWith(title: 'مدينة النجوم', tmdbId: 45671);
      final storage = _MigratedStorage()
        ..settings['player_skip_segments'] = false;
      final store = InMemoryLogicalDownloadStoreV2();
      final playbackStore = _HeldPlaybackArchiveRead(store);
      final observedFiles = selectionOpen ? _ObservedArchiveFiles() : null;
      final pendingFiles = pendingPromotion
          ? _ShelfPlaybackArchiveFiles()
          : null;
      final holdLookup = Completer<void>();
      final gateway = _ArchiveNoTransport();
      final resolver = StaticSourceResolverV2();
      final manager = DownloadManagerV2(
        store: store,
        gateway: gateway,
        sourceResolver: resolver,
      );
      final records = <LogicalDownloadRecordV2>[];
      final originalBytes = <List<int>>[];
      await tester.runAsync(() async {
        for (final (index, episode) in [first, next].indexed) {
          final bytes = [
            ...ascii.encode('YUV4MPEG2 W16 H16 F10:1 Ip A1:1 C420jpeg\n'),
            for (var i = 0; i < 600; i++) ...[
              ...ascii.encode('FRAME\n'),
              ...List.filled(256, 45 + index * 75 + i % 20),
              ...List.filled(128, 128),
            ],
          ];
          final file = await File('${folder.path}/saved-$index.y4m')
              .writeAsBytes(bytes);
          final unit = index == 0 ? episode.url : savedKey;
          final mediaId = work.tmdbId.toString();
          final logical = logicalDownloadIdFor(
            animeId: mediaId,
            episodeKey: unit,
            variantKey: 'fixture',
            providerId: work.provider,
          );
          final record = LogicalDownloadRecordV2(
            schemaVersion: kLogicalDownloadSchemaVersionV2,
            logicalId: logical,
            mediaId: mediaId,
            unitKey: unit,
            variantKey: 'fixture',
            generation: 1,
            taskId: taskIdForGeneration(logical, 1),
            intent: DownloadUserIntent.active,
            destinationPath: file.path,
            sourceDescriptor: {'providerId': work.provider},
            updatedAtMillis: index + 1,
            expectedBytes: bytes.length,
            completedAtMillis: index + 1,
          );
          await store.put(record);
          storage.sidecars[logical.value] = {
            'logicalId': logical.value,
            'trackingUrl': unit,
            'timestamp': index + 1,
            'item': work.toJson(),
            'episode': episode.toJson(),
          };
          originalBytes.add(bytes);
          records.add(record);
        }
      });
      final journal = _History();
      final history = _MigratedHistoryRepository(next.url);
      final homeHistory = homeReturn == null
          ? null
          : _HomeReturnHistory(
              item: work,
              episode: next,
              position:
                  homeReturn == HomeResumeReturn.interrupted || pendingPromotion
                  ? 42000
                  : 4000,
            );
      if (pendingPromotion) _fillHomePendingRail(homeHistory!);
      final startup = homeReturn == HomeResumeReturn.interrupted
          ? _HoldNativeStartupResume()
          : null;
      final bookmarks = _ContinueWatching();
      final notices = NotificationService();
      final account = _Account();
      final holdJournal = Completer<void>();
      final scope = ProviderContainer(
        overrides: [
          app_player.playerControllerProvider.overrideWith(
            () => startup ?? _SilentRoutePlayback(),
          ),
          storageServiceProvider.overrideWithValue(storage),
          if (pendingFiles != null)
            downloadedFilesProvider.overrideWith(() => pendingFiles)
          else if (observedFiles != null)
            downloadedFilesProvider.overrideWith(() => observedFiles),
          episodeWatchRepositoryProvider.overrideWithValue(_RowWatched()),
          watchHistoryProvider.overrideWith(() => journal),
          if (homeReturn == null)
            continueWatchingProvider.overrideWith(() => bookmarks)
          else ...[
            homeDataProvider.overrideWith(_HomeReturnCatalog.new),
            homeMalRankingPageProvider.overrideWith(
              (_, _) async => const ProviderMediaPage(
                items: [],
                nextOffset: 0,
                hasMore: false,
              ),
            ),
          ],
          downloadManagerV2Provider.overrideWithValue(manager),
          logicalDownloadStoreV2Provider.overrideWithValue(
            leaveCompletedDuringLookup || pendingPromotion || selectionOpen
                ? playbackStore
                : store,
          ),
          extensionManagerProvider.overrideWith(() => _Extensions(source)),
          activeProviderProvider.overrideWithValue(source),
          animeDataSourceSettingsProvider.overrideWith(_ArtworkSettings.new),
          playerSettingsProvider.overrideWith(_Settings.new),
          generalSettingsProvider.overrideWith(_Automatic.new),
          settingsRepositoryProvider.overrideWithValue(_SettingsRepository()),
          historyRepositoryProvider.overrideWithValue(homeHistory ?? history),
          animeWitcherAccountServiceProvider.overrideWithValue(account),
          notificationServiceProvider.overrideWithValue(notices),
          deviceProfileProvider.overrideWithValue(
            const AsyncData(DeviceProfile()),
          ),
        ],
      );
      const boundary = ValueKey('migrated-saved-episode-surface');
      final entries = <PlayerRouteExtra>[];
      final router = GoRouter(
        routes: [
          if (homeReturn == null)
            GoRoute(path: '/', builder: (_, _) => const DownloadsScreen())
          else
            GoRoute(path: '/', pageBuilder: const HomeRoute().buildPage),
          GoRoute(
            path: '/player',
            pageBuilder: (context, state) {
              final extra = state.extra! as PlayerRouteExtra;
              if (!entries.contains(extra)) entries.add(extra);
              return PlayerRoute($extra: extra).buildPage(context, state);
            },
          ),
        ],
      );
      Future<void> waitFor(String stage, bool Function() condition) async {
        for (var i = 0; i < 150; i++) {
          if (condition()) return;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        fail(
          '$stage not reached: entries=${entries.length}, '
          'sources=${source.sourceRequests}, extractions=${source.extractions}',
        );
      }

      final playerFinder = find.byType(PlayerScreen);
      _SilentRoutePlayback playback() =>
          scope.read(app_player.playerControllerProvider.notifier)
              as _SilentRoutePlayback;
      bool playable(Episode episode) =>
          playerFinder.evaluate().isNotEmpty &&
          playback().currentEpisode == episode &&
          playback().hasConfirmedPlaybackFrame;
      String physicalPath(String uri) =>
          uri.startsWith('file:') ? Uri.parse(uri).toFilePath() : uri;
      String? backendPath() {
        final media = playback().player.state.playlist.medias;
        return media.length == 1 ? physicalPath(media.single.uri) : null;
      }

      bool settled(Episode episode, int fileIndex) {
        if (!playable(episode)) return false;
        final player = playback();
        final clock = player.player.state;
        return backendPath() == records[fileIndex].destinationPath &&
            player.currentState.uiPhase.isIdle &&
            clock.position > Duration.zero &&
            clock.duration >= const Duration(seconds: 30);
      }

      Finder archive(Episode episode) => find.byWidgetPredicate(
        (w) => w is CompletedDownloadEpisodeCard && w.item.episode == episode,
      );

      try {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: scope,
            child: RepaintBoundary(
              key: boundary,
              child: MaterialApp.router(
                debugShowCheckedModeBanner: false,
                routerConfig: router,
                locale: keyboard ? const Locale('en') : const Locale('ar'),
                theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
              ),
            ),
          ),
        );
        if (pendingPromotion) {
          await _exerciseNativeHomePendingOpen(
            tester,
            boundary: boundary,
            history: homeHistory!,
            resume: scope.read(continueWatchingProvider.notifier),
            journal: journal,
            entries: entries,
            playback: playback,
            expectedEpisode: next,
            expectedFile: records[1].destinationPath,
            physicalPath: backendPath,
            ready: () => settled(next, 1),
            waitFor: waitFor,
            playbackStore: playbackStore,
            archiveFiles: pendingFiles!,
            holdLookup: holdLookup,
            notices: notices,
          );
          expect(source.sourceRequests, isEmpty);
          expect(source.extractions, isEmpty);
          expect(resolver.calls, 0);
          expect(tester.takeException(), isNull);
          return;
        }
        if (homeReturn != null) {
          await _exerciseNativeHomeReturn(
            tester,
            boundary: boundary,
            history: homeHistory!,
            journal: journal,
            entries: entries,
            playback: playback,
            expectedEpisode: next,
            expectedFile: records[1].destinationPath,
            physicalPath: backendPath,
            ready: () => settled(next, 1),
            waitFor: waitFor,
            startup: startup,
            notices: notices,
            explicitRestart: homeReturn == HomeResumeReturn.explicitRestart,
          );
          expect(source.sourceRequests, isEmpty);
          expect(source.extractions, isEmpty);
          expect(resolver.calls, 0);
          expect(tester.takeException(), isNull);
          return;
        }

        final l10n = AppLocalizations.of(
          tester.element(find.byType(DownloadsScreen)),
        )!;
        await tester.tap(find.text(l10n.downloadsTabCompleted).hitTestable());
        await waitFor(
          'Completed series',
          () => find.text(work.title).hitTestable().evaluate().isNotEmpty,
        );
        final projected = scope.read(downloadsProvider).requireValue;
        final savedB = projected.singleWhere((row) => row.episode == next);
        expect(savedB.status, TaskStatus.complete);
        expect(savedB.trackingUrl, savedKey);
        expect(savedB.logicalId, records[1].logicalId.value);
        await tester.tap(find.text(work.title).hitTestable());
        await tester.pump(const Duration(milliseconds: 300));
        await waitFor(
          'Expanded Completed B',
          () => archive(next).hitTestable().evaluate().isNotEmpty,
        );
        if (selectionOpen) {
          final oldRow = archive(first).hitTestable();
          final newRow = archive(next).hitTestable();
          expect(oldRow, findsOneWidget);
          expect(newRow, findsOneWidget);
          final originalElement = tester.element(oldRow);
          final originalRoute = ModalRoute.of(originalElement);
          final controller = tester
              .widget<TabBarView>(find.byType(TabBarView))
              .controller!;
          final removals = List.of(gateway.removals);
          final readsBefore = playbackStore.reads;
          final oldIdentity = records[0].logicalId.value;
          final oldPath = records[0].destinationPath;
          final dock = find.byKey(const ValueKey('downloads-selection-bar'));
          final clear = find.byKey(const ValueKey('downloads-clear-selection'));
          playbackStore.nextLookup = holdLookup;
          await tester.tap(oldRow);
          await waitFor('Pending playback lookup', () => playbackStore.entered);
          expect(playbackStore.reads - readsBefore, 1);
          expect(entries, isEmpty);
          expect(journal.openedEpisodes, isEmpty);

          if (keyboard) {
            final focus = tester
                .widget<CompletedDownloadEpisodeCard>(newRow)
                .focusNode!;
            for (var i = 0; i < 24 && !focus.hasPrimaryFocus; i++) {
              await tester.sendKeyEvent(LogicalKeyboardKey.tab);
              await tester.pump();
            }
            expect(focus.hasPrimaryFocus, isTrue);
            await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
            await tester.pumpAndSettle();
            expect(focus.hasPrimaryFocus, isTrue);
          } else {
            await tester.longPress(newRow);
            await tester.pumpAndSettle();
          }
          expect(dock, findsOneWidget);
          expect(clear.hitTestable(), findsOneWidget);
          expect(
            find.text(keyboard ? '1 selected' : '1 محدد').hitTestable(),
            findsOneWidget,
          );
          expect(
            tester.widget<CompletedDownloadEpisodeCard>(oldRow).selected,
            isFalse,
          );
          expect(
            tester.widget<CompletedDownloadEpisodeCard>(newRow).selected,
            isTrue,
          );
          expect(ModalRoute.of(tester.element(newRow)), same(originalRoute));
          expect(holdLookup.isCompleted, isFalse);
          if (keyboard) {
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
            await tester.pumpAndSettle();
            expect(dock, findsNothing);
          }
          expect(controller.index, 1);
          expect(originalRoute?.isCurrent, isTrue);
          expect(tester.element(oldRow), same(originalElement));
          expect(notices.toasts, isEmpty);
          final shot = keyboard
              ? 'archive-selection-wide'
              : 'archive-selection-phone';
          await captureArabicSurface(tester, boundary, '$shot-held');

          holdLookup.complete();
          await waitFor(
            'Older request completed real verification of A',
            () => observedFiles!.resolved.contains((oldIdentity, oldPath)),
          );
          await tester.pump(const Duration(milliseconds: 520));
          if (entries.isNotEmpty) {
            await waitFor(
              'Incorrectly opened Player route',
              () => keyboard
                  ? playerFinder.hitTestable().evaluate().isNotEmpty
                  : settled(first, 0),
            );
          }
          await captureArabicSurface(tester, boundary, '$shot-released');
          debugPrintSynchronously(
            'ARCHIVE_SELECTION_PLAYBACK keyboard=$keyboard '
            'actualValidPath=${observedFiles!.resolved.length} '
            'originCurrent=${originalRoute?.isCurrent} '
            'dock=${dock.evaluate().length} pushes=${entries.length} '
            'history=${journal.openedEpisodes} errors=${notices.toasts.length}',
          );
          expect(
            entries,
            isEmpty,
            reason: 'New selection owns the unchanged archive visit',
          );
          expect(journal.openedEpisodes, isEmpty);
          expect(notices.toasts, isEmpty);
          expect(bookmarks.savedLastEpisodeUrl, isNull);
          expect(originalRoute?.isCurrent, isTrue);
          expect(tester.element(oldRow), same(originalElement));
          expect(playerFinder, findsNothing);
          expect(controller.index, 1);
          if (!keyboard) {
            expect(dock, findsOneWidget);
            expect(
              tester.widget<CompletedDownloadEpisodeCard>(newRow).selected,
              isTrue,
            );
            await tester.tap(clear.hitTestable());
            await tester.pumpAndSettle();
          }
          expect(dock, findsNothing);
          expect(
            tester.widget<CompletedDownloadEpisodeCard>(newRow).selected,
            isFalse,
          );

          await tester.tap(newRow);
          await waitFor(
            'Fresh tap plays exact B offline',
            () => settled(next, 1),
          );
          expect(entries.single.episode, next);
          expect(entries.single.progressUrl, next.url);
          expect(backendPath(), records[1].destinationPath);
          expect(
            playback().player.state.position.inMilliseconds,
            inInclusiveRange(4000, 7999),
          );
          expect(journal.openedEpisodes, [next.url]);
          expect(history.reads, contains(next.url));
          expect(history.reads, isNot(contains(savedKey)));
          expect(source.sourceRequests, isEmpty);
          expect(source.extractions, isEmpty);
          expect(gateway.starts, 0);
          expect(gateway.removals, removals);
          expect(resolver.calls, 0);
          expect(notices.toasts, isEmpty);
          for (final (index, record) in records.indexed) {
            expect(
              (await store.get(record.logicalId))?.toJson(),
              record.toJson(),
            );
            final bytes = await tester.runAsync(
              () => File(record.destinationPath).readAsBytes(),
            );
            expect(bytes, originalBytes[index]);
          }
          await tester.tap(find.byType(AppBackButton).hitTestable().first);
          await waitFor(
            'Back to expanded Completed',
            () => newRow.evaluate().isNotEmpty,
          );
          expect(controller.index, 1);
          expect(originalRoute?.isCurrent, isTrue);
          expect(tester.takeException(), isNull);
          return;
        }
        if (leaveCompletedDuringLookup) {
          final controller = tester
              .widget<TabBarView>(find.byType(TabBarView))
              .controller!;
          final outgoing = tester.element(archive(next).hitTestable());
          final origin = ModalRoute.of(outgoing);
          final trackingBaseline = List.of(gateway.removals);
          final readsBefore = playbackStore.reads;
          playbackStore.nextLookup = holdLookup;
          await tester.tap(archive(next).hitTestable());
          await waitFor('Pending playback lookup', () => playbackStore.entered);
          expect(entries, isEmpty);
          expect(journal.openedEpisodes, isEmpty);
          expect(playbackStore.reads - readsBefore, 1);

          await tester.tap(find.text(l10n.downloads).hitTestable());
          await tester.pump(const Duration(milliseconds: 16));
          expect(controller.index, 0);
          expect(outgoing.mounted, isTrue);
          expect(origin?.isCurrent, isTrue);
          holdLookup.complete();

          // Let the real byte verifier respond without completing the
          // TabBarView slide first. Otherwise row disposal can mask the bug.
          for (var i = 0; i < 35; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 12)),
            );
            await tester.pump();
            if (entries.isNotEmpty) break;
          }
          await tester.pump(const Duration(milliseconds: 520));
          await tester.pump();
          if (entries.isNotEmpty) {
            // Obtain the same ordinary settled presentation for the stock shot.
            await waitFor('Late stock player', () => settled(next, 1));
          }
          await captureArabicSurface(
            tester,
            boundary,
            'downloads-late-open-after-tab-switch',
          );
          debugPrintSynchronously(
            'ARCHIVE_TAB_SWITCH outgoingUsableAtRelease=true '
            'selected=Active fileReads=${playbackStore.reads - readsBefore} '
            'playerPushes=${entries.length} history=${journal.openedEpisodes} '
            'errors=${notices.toasts.length}',
          );
          expect(entries, isEmpty);
          expect(journal.openedEpisodes, isEmpty);
          expect(bookmarks.savedLastEpisodeUrl, isNull);
          expect(notices.toasts, isEmpty);
          expect(playerFinder, findsNothing);
          expect(controller.index, 0);
          expect(gateway.removals, trackingBaseline);

          await tester.tap(find.text(l10n.downloadsTabCompleted).hitTestable());
          await waitFor(
            'Returned to the same expanded archive',
            () => archive(next).hitTestable().evaluate().isNotEmpty,
          );
          await tester.tap(archive(next).hitTestable());
          await waitFor(
            'Deliberate retry plays only the exact saved episode',
            () => settled(next, 1),
          );
          final resumedMs = playback().player.state.position.inMilliseconds;
          debugPrintSynchronously(
            'ARCHIVE_DELIBERATE_OPEN pushes=${entries.length} '
            'savedFile=${backendPath() == records[1].destinationPath} '
            'canonical=${entries.single.progressUrl} firstReadyMs=$resumedMs '
            'history=${journal.openedEpisodes}',
          );
          expect(backendPath(), records[1].destinationPath);
          expect(entries.single.episode, next);
          expect(entries.single.progressUrl, next.url);
          expect(resumedMs, inInclusiveRange(4000, 7999));
          expect(history.reads, contains(next.url));
          expect(history.reads, isNot(contains(savedKey)));
          expect(journal.openedEpisodes, [next.url]);
          expect(source.sourceRequests, isEmpty);
          expect(source.extractions, isEmpty);
          expect(gateway.removals, trackingBaseline);
          expect(resolver.calls, 0);
          await captureArabicSurface(
            tester,
            boundary,
            'downloads-deliberate-open',
          );
          await tester.tap(find.byType(AppBackButton).hitTestable().first);
          await waitFor(
            'Back to expanded Completed',
            () => archive(next).hitTestable().evaluate().isNotEmpty,
          );
          expect(controller.index, 1);
          expect(tester.takeException(), isNull);
          return;
        }

        await tester.tap(archive(next).hitTestable());
        await waitFor(
          'Completed B plays real local bytes',
          () => settled(next, 1),
        );
        expect(backendPath(), records[1].destinationPath);
        expect(entries.single.progressUrl, next.url);
        expect(entries.single.episode, next);
        expect(source.sourceRequests, isEmpty);
        expect(source.extractions, isEmpty);

        await tester.tap(find.byType(AppBackButton).hitTestable().first);
        await waitFor(
          'Back to expanded Completed',
          () => archive(first).hitTestable().evaluate().isNotEmpty,
        );
        await tester.tap(archive(first).hitTestable());
        await waitFor('Completed A plays', () => settled(first, 0));
        expect(entries, hasLength(2));
        expect(backendPath(), records[0].destinationPath);
        // Startup clears two stale transport entries for already-complete
        // files. Opening B must not perform any additional cleanup.
        final trackingAtA = List.of(gateway.removals);
        final screen = tester.element(playerFinder);
        final activeRoute = ModalRoute.of(screen);
        final nextCard = find.byWidgetPredicate(
          (w) => w is EpisodeCard && w.episode == next,
        );
        await waitFor(
          'Next episode card',
          () => nextCard.evaluate().isNotEmpty,
        );
        await tester.ensureVisible(nextCard);
        await tester.pump(const Duration(milliseconds: 220));
        journal.pendingOpenWrite = holdJournal.future;
        await tester.tap(nextCard.hitTestable());
        await waitFor(
          'Next either plays B or reaches network fallback',
          () =>
              settled(next, 1) ||
              source.sourceRequests.isNotEmpty ||
              source.extractions.isNotEmpty ||
              notices.toasts.isNotEmpty,
        );
        await tester.pump(const Duration(milliseconds: 220));
        await captureArabicSurface(tester, boundary, 'migrated-saved-next');
        debugPrintSynchronously(
          'MIGRATED_SAVED_NEXT directB=${entries.first.videoUrl} '
          'actual=${playback().currentEpisode?.url} '
          'path=${backendPath()} requests=${source.sourceRequests} '
          'extractions=${source.extractions} journal=${journal.openedEpisodes}',
        );
        expect(playable(next), isTrue);
        expect(backendPath(), records[1].destinationPath);
        expect(playback().currentState.activeEpisodeUrl, next.url);
        expect(playback().currentEpisode?.season, next.season);
        expect(settled(next, 1), isTrue);
        expect(
          tester
              .widget<AnimeWitcherPlayerControls>(
                find.byType(AnimeWitcherPlayerControls),
              )
              .waitingForEpisodeFrame,
          isFalse,
        );
        expect(history.reads, contains(next.url));
        expect(history.reads, isNot(contains(savedKey)));
        expect(journal.openedEpisodes, [next.url, first.url, next.url]);
        expect(holdJournal.isCompleted, isFalse);
        expect(tester.element(playerFinder), same(screen));
        expect(activeRoute?.isCurrent, isTrue);
        expect(entries, hasLength(2));
        expect(source.sourceRequests, isEmpty);
        expect(source.extractions, isEmpty);
        expect(notices.toasts, isEmpty);
        playback().saveProgress();
        expect(bookmarks.savedLastEpisodeUrl, next.url);
        expect(bookmarks.savedSeason, next.season);
        expect(bookmarks.savedEpisode, next.episode);
        expect(gateway.starts, 0);
        expect(gateway.removals, trackingAtA);
        expect(resolver.calls, 0);
        for (final (index, record) in records.indexed) {
          expect(
            (await store.get(record.logicalId))?.toJson(),
            record.toJson(),
          );
          final bytes = await tester.runAsync(
            () => File(record.destinationPath).readAsBytes(),
          );
          expect(bytes, originalBytes[index]);
        }
        expect(tester.takeException(), isNull);
      } finally {
        if (!holdLookup.isCompleted) holdLookup.complete();
        if ((homeReturn != null ||
                leaveCompletedDuringLookup ||
                selectionOpen) &&
            playerFinder.hitTestable().evaluate().isNotEmpty) {
          final back = find.byType(AppBackButton).hitTestable();
          if (back.evaluate().isNotEmpty) {
            await tester.tap(back.first);
            for (var i = 0; i < 15; i++) {
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 12)),
              );
              await tester.pump(const Duration(milliseconds: 40));
            }
          }
        }
        if (startup != null && !startup.release.isCompleted) {
          startup.release.complete();
        }
        holdJournal.complete();
        if (!account.pending.isCompleted) account.pending.complete();
        for (final pending in [...source.episodes, ...source.artwork]) {
          if (!pending.isCompleted) pending.complete(const []);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 6));
        router.dispose();
        scope.dispose();
        notices.dispose();
        await tester.runAsync(manager.dispose);
        if (homeReturn != null) {
          // MediaKit's teardown starts its five-second shutdown timer
          // after native work returns, potentially after the first pump.
          for (var i = 0; i < 4; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 35)),
            );
            await tester.pump(const Duration(seconds: 6));
          }
        }
      }
    },
    skip: !Platform.isLinux || library == null,
  );
}
