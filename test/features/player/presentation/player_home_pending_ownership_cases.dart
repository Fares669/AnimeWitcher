part of 'player_nonblocking_start_test.dart';

class _HeldShelfFiles extends DownloadedFiles {
  final calls = <String>[];
  final gates = <Completer<File?>>[];

  @override
  Map<String, File?> build() => const {};

  @override
  Future<File?> resolveFileForTrackingUrl(
    String trackingUrl, {
    required MultimediaItem item,
    Episode? episode,
  }) {
    calls.add(trackingUrl);
    final gate = Completer<File?>();
    gates.add(gate);
    return gate.future;
  }
}

class _EmptyShelfArchive extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => const [];
}

enum _ShelfTurn {
  navigation,
  replacement,
  replacementBeforeLayout,
  removeAndRestoreBeforeLayout,
  account,
}

void registerHomePendingOwnershipTests() {
  for (final event in _ShelfTurn.values) {
    testWidgets('a retired Home resume cannot outlive ${event.name}', (
      tester,
    ) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(428, 926);
      addTearDown(tester.view.reset);
      final files = _HeldShelfFiles();
      final firstEpisode = _episode(
        7,
        dubStatus: DubStatus.subbed,
      ).copyWith(season: 2);
      final replacementEpisode = _episode(
        7,
        url: 'edition-b',
        dubStatus: DubStatus.dubbed,
      ).copyWith(season: 3);
      final item = _item([firstEpisode]);
      final history = _HomeReturnHistory(
        item: item,
        episode: firstEpisode,
        position: 42000,
      );
      // Make A the fully visible first tile for these ownership controls.
      history.rows = [history.selected, history.rows.first];
      final catalogue = _Catalog();
      final notices = NotificationService();
      final journal = _History();
      final account = _Account();
      final entries = <PlayerRouteExtra>[];
      final router = GoRouter(
        initialLocation: '/home',
        routes: [
          StatefulShellRoute(
            navigatorContainerBuilder: AppScaffold.buildBranchContainer,
            builder: (_, _, shell) => AppScaffold(navigationShell: shell),
            branches: [
              for (final dest in TaskbarDestination.values)
                StatefulShellBranch(
                  routes: [
                    if (dest == TaskbarDestination.home)
                      GoRoute(
                        path: dest.route,
                        pageBuilder: const HomeRoute().buildPage,
                      )
                    else
                      GoRoute(
                        path: dest.route,
                        builder: (_, _) => Scaffold(
                          body: Center(child: Text('Active ${dest.name}')),
                        ),
                      ),
                  ],
                ),
            ],
          ),
          GoRoute(
            path: '/player',
            builder: (_, state) {
              final extra = state.extra! as PlayerRouteExtra;
              if (!entries.contains(extra)) entries.add(extra);
              return const Scaffold(body: Text('Typed saved player'));
            },
          ),
        ],
      );
      final storage = _RowStorage()
        ..settings[FirstRunSetup.storageKey] = 'done';
      final scope = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          watchHistoryProvider.overrideWith(() => journal),
          historyRepositoryProvider.overrideWithValue(history),
          downloadedFilesProvider.overrideWith(() => files),
          downloadsProvider.overrideWith(_EmptyShelfArchive.new),
          homeDataProvider.overrideWith(_HomeReturnCatalog.new),
          homeMalRankingPageProvider.overrideWith(
            (_, _) async => const ProviderMediaPage(
              items: [],
              nextOffset: 0,
              hasMore: false,
            ),
          ),
          extensionManagerProvider.overrideWith(() => _Extensions(catalogue)),
          activeProviderProvider.overrideWithValue(catalogue),
          animeDataSourceSettingsProvider.overrideWith(_ArtworkSettings.new),
          playerSettingsProvider.overrideWith(_Settings.new),
          generalSettingsProvider.overrideWith(_Automatic.new),
          settingsRepositoryProvider.overrideWithValue(_SettingsRepository()),
          animeWitcherAccountServiceProvider.overrideWithValue(account),
          notificationServiceProvider.overrideWithValue(notices),
          deviceProfileProvider.overrideWithValue(
            const AsyncData(DeviceProfile()),
          ),
        ],
      );
      const setup = Locale('ar');
      final source = find.byWidgetPredicate(
        (w) => w is ContinueWatchingCard && w.historyItem.item.url == item.url,
        skipOffstage: false,
      );
      Future<void> frames() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump();
      }

      try {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: scope,
            child: MaterialApp.router(
              routerConfig: router,
              locale: setup,
              theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
            ),
          ),
        );
        await frames();
        final home = ModalRoute.of(tester.element(source));
        final a = tester.element(source);
        final l10n = AppLocalizations.of(a)!;
        await tester.tap(source.hitTestable());
        await frames();
        expect(files.calls, [firstEpisode.url]);
        expect(journal.openedEpisodes, isEmpty);
        switch (event) {
          case _ShelfTurn.navigation:
            Finder tab(TaskbarDestination dest) => find.descendant(
              of: find.byType(CustomBottomNavBar),
              matching: find.byTooltip(dest.label(l10n)),
            );
            await tester.tap(tab(TaskbarDestination.search));
            await frames();
            expect(find.text('Active search'), findsOneWidget);
            expect(a.mounted, isTrue);
            expect(home?.isCurrent, isTrue);
            expect(TickerMode.valuesOf(a).enabled, isFalse);
            await tester.tap(tab(TaskbarDestination.home));
            await frames();
            expect(tester.element(source), same(a));
            expect(TickerMode.valuesOf(a).enabled, isTrue);
          case _ShelfTurn.replacement:
          case _ShelfTurn.replacementBeforeLayout:
            history.rows = [
              HistoryItem(
                item: item.copyWith(
                  isDubbed: true,
                  episodes: [replacementEpisode],
                ),
                position: 34000,
                duration: 60000,
                timestamp: 3,
                lastEpisodeUrl: replacementEpisode.url,
                episode: replacementEpisode.episode,
                season: replacementEpisode.season,
                episodeTitle: replacementEpisode.name,
              ),
              history.rows.last,
            ];
            scope.read(continueWatchingProvider.notifier).refresh();
            if (event == _ShelfTurn.replacementBeforeLayout) {
              expect(a.mounted, isTrue);
              files.gates.first.complete(File('/retired-a.mkv'));
              // Resolve async work while Flutter still has A's old frame.
              await tester.idle();
              expect(a.mounted, isTrue);
              expect(journal.openedEpisodes, isEmpty);
              expect(entries, isEmpty);
            }
            await frames();
            expect(a.mounted, isFalse);
          case _ShelfTurn.removeAndRestoreBeforeLayout:
            final previous = history.rows;
            history.rows = [previous.last];
            scope.read(continueWatchingProvider.notifier).refresh();
            await tester.idle();
            expect(a.mounted, isTrue);
            history.rows = previous;
            scope.read(continueWatchingProvider.notifier).refresh();
            await tester.idle();
            expect(a.mounted, isTrue);
            await frames();
          case _ShelfTurn.account:
            scope.read(accountDataRevisionProvider.notifier).bump();
            await frames();
        }
        expect(ModalRoute.of(tester.element(source)), same(home));
        final current = history.selected.lastEpisodeUrl!;
        // A fresh user request is allowed before the retired preflight ends.
        await tester.tap(source.hitTestable());
        await frames();
        expect(files.calls, [firstEpisode.url, current]);
        if (!files.gates.first.isCompleted) {
          if (event == _ShelfTurn.account) {
            files.gates.first.completeError(StateError('Retired fixture I/O'));
          } else {
            files.gates.first.complete(File('/retired-a.mkv'));
          }
        }
        await frames();
        expect(entries, isEmpty);
        expect(journal.openedEpisodes, isEmpty);
        expect(notices.toasts, isEmpty);
        // Retiring A must not release B's deduplication slot either.
        await tester.tap(source.hitTestable());
        await frames();
        expect(files.calls, [firstEpisode.url, current]);
        files.gates.last.complete(File('/accepted-b.mkv'));
        await frames();
        expect(find.text('Typed saved player'), findsOneWidget);
        expect(entries, hasLength(1));
        expect(
          Uri.parse(entries.single.videoUrl).pathSegments.last,
          'accepted-b.mkv',
        );
        expect(entries.single.progressUrl, current);
        expect(entries.single.episode?.season, history.selected.season);
        expect(entries.single.item.isDubbed, history.selected.item.isDubbed);
        expect(journal.openedEpisodes, [current]);
        expect(catalogue.sourceRequests, isEmpty);
        expect(catalogue.extractions, isEmpty);
        expect(history.writes, isEmpty);
        expect(tester.takeException(), isNull);
      } finally {
        for (final gate in files.gates) {
          if (!gate.isCompleted) gate.complete(null);
        }
        if (!account.pending.isCompleted) account.pending.complete();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        router.dispose();
        scope.dispose();
        notices.dispose();
      }
    });
  }
}
