import 'dart:io';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/download_progress_data.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_card.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/memory_storage_service.dart';

class _Storage extends MemoryStorageService {
  @override
  String? getString(String key) => null;
  @override
  List<Map<String, dynamic>> getWatchHistory() => [];
  @override
  int getEpisodePosition(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;
  @override
  int getEpisodeDuration(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;
}

class _Files extends DownloadedFiles {
  int checks = 0;
  @override
  Map<String, File?> build() => {};
  @override
  Future<void> checkFile(MultimediaItem item, {Episode? episode}) async {
    checks++;
  }

  void publish(String key, File? file) => state = {...state, key: file};
}

class _Downloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => [];
  void publish(DownloadItem active) => state = AsyncData([active]);
}

final _testProgressProvider =
    NotifierProvider<_ProgressState, Map<String, DownloadProgressData>>(
      _ProgressState.new,
    );

class _ProgressState extends Notifier<Map<String, DownloadProgressData>> {
  @override
  Map<String, DownloadProgressData> build() => const {};

  void publish({
    required String key,
    required String taskId,
    required double progress,
    TaskStatus status = TaskStatus.running,
  }) {
    state = {
      ...state,
      key: DownloadProgressData(
        taskId: taskId,
        progress: progress,
        status: status,
      ),
    };
  }
}

class _History extends WatchHistory {
  @override
  List<HistoryItem> build() => [];
}

class _Details extends DetailsController {
  @override
  DetailsState build(String itemUrl) => const DetailsState();
}

class _CountedMarks extends EpisodeWatchRepository {
  _CountedMarks(super.storage, super.history, super.account, super.onChange);

  final reads = <String, int>{};

  @override
  bool? getExplicitState(String mainUrl, Episode episode) {
    reads.update(episode.url, (count) => count + 1, ifAbsent: () => 1);
    return switch (episode.url) {
      'e1' => true,
      'e2' => false,
      _ => null,
    };
  }
}

void main() {
  testWidgets('stable episode labels survive live watch updates and invalidate individually',
      (tester) async {
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(_Storage()),
        downloadsProvider.overrideWith(_Downloads.new),
        watchHistoryProvider.overrideWith(_History.new),
        downloadedFilesProvider.overrideWith(_Files.new),
        detailsControllerProvider.overrideWith2((_) => _Details()),
      ],
    );
    addTearDown(container.dispose);
    final show = MultimediaItem(title: 'Anime', url: 'show://labels', posterUrl: '');
    const url = 'episode://stable';
    final rows = [
      Episode(name: 'رحلة البداية', url: url, episode: 2),
      Episode(name: 'الفصل الثاني', url: url, episode: 2),
      Episode(
        name: 'الفصل الثاني',
        url: url,
        episode: 2,
        serverName: '  الحلقة ٠٢ / النسخة الثانية  ',
      ),
      Episode(name: 'الفصل الثاني', url: url, episode: 2),
      Episode(name: 'الفصل الثاني', url: url, episode: 7),
      Episode(name: 'الفصل الثاني', url: url, episode: 7, isFinal: true),
      Episode(name: 'Episode 7', url: url, episode: 7, isFinal: true),
    ];
    final current = ValueNotifier<int>(0);
    addTearDown(current.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: ValueListenableBuilder<int>(
              valueListenable: current,
              builder: (_, index, _) =>
                  EpisodeCard(episode: rows[index], parentItem: show),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('رحلة البداية'), findsOneWidget);
    expect(find.text('حلقة 2'), findsOneWidget);
    var bodies = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is EpisodeCard) bodies++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    debugPrintSynchronously('DETAILS0250 HOT_BEGIN');
    for (var index = 0; index < 8; index++) {
      container.read(episodeWatchRevisionProvider.notifier).bump();
      await tester.pumpAndSettle();
    }
    debugPrintSynchronously('DETAILS0250 HOT_END');
    expect(bodies, 8);
    debugOnRebuildDirtyWidget = null;
    expect(find.text('رحلة البداية'), findsOneWidget);
    expect(find.text('حلقة 2'), findsOneWidget);
    final labels = [
      ('حلقة 2', 'الفصل الثاني'),
      ('  الحلقة ٠٢ / النسخة الثانية  ', 'الفصل الثاني'),
      ('حلقة 2', 'الفصل الثاني'),
      ('حلقة 7', 'الفصل الثاني'),
      ('حلقة 7 والأخيرة', 'الفصل الثاني'),
      ('حلقة 7 والأخيرة', null),
    ];
    for (var index = 0; index < labels.length; index++) {
      current.value = index + 1;
      await tester.pumpAndSettle();
      final (primary, secondary) = labels[index];
      expect(find.text(primary), findsOneWidget);
      expect(find.text('رحلة البداية'), findsNothing);
      if (secondary != null) {
        expect(find.text(secondary), findsOneWidget);
      } else {
        expect(find.text('الفصل الثاني'), findsNothing);
        expect(find.text('Episode 7'), findsNothing);
      }
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('the existing card displays a native AniZip alias only in English', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(_Storage()),
        downloadsProvider.overrideWith(_Downloads.new),
        watchHistoryProvider.overrideWith(_History.new),
        downloadedFilesProvider.overrideWith(_Files.new),
        detailsControllerProvider.overrideWith2((_) => _Details()),
      ],
    );
    addTearDown(container.dispose);
    final locale = ValueNotifier(const Locale('ar'));
    addTearDown(locale.dispose);
    final show = MultimediaItem(title: 'Anime', url: 'show://labels', posterUrl: '');
    final episode = Episode(
      name: 'رحلة البداية',
      url: 'episode://stable-alias',
      episode: 2,
      aniZipEnglishTitle: 'The First Journey',
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: ValueListenableBuilder<Locale>(
          valueListenable: locale,
          builder: (_, value, page) => MaterialApp(
            locale: value,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: page,
          ),
          child: Scaffold(
            body: EpisodeCard(episode: episode, parentItem: show),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final card = tester.element(find.byType(EpisodeCard));
    expect(find.text('رحلة البداية'), findsOneWidget);
    expect(find.text('The First Journey'), findsNothing);
    locale.value = const Locale('en');
    await tester.pumpAndSettle();
    expect(tester.element(find.byType(EpisodeCard)), same(card));
    expect(find.text('Episode 2'), findsOneWidget);
    expect(find.text('The First Journey'), findsOneWidget);
    expect(find.text('رحلة البداية'), findsNothing);
    locale.value = const Locale('ar');
    await tester.pumpAndSettle();
    expect(tester.element(find.byType(EpisodeCard)), same(card));
    expect(find.text('حلقة 2'), findsOneWidget);
    expect(find.text('رحلة البداية'), findsOneWidget);
    expect(episode.url, 'episode://stable-alias');
    expect(tester.takeException(), isNull);
  });

  testWidgets('stable watch redraws reuse scoped downloaded-file keys', (
    tester,
  ) async {
    final storage = _Storage();
    final files = _Files();
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        downloadsProvider.overrideWith(_Downloads.new),
        watchHistoryProvider.overrideWith(_History.new),
        downloadedFilesProvider.overrideWith(() => files),
        detailsControllerProvider.overrideWith2((_) => _Details()),
        episodeWatchRepositoryProvider.overrideWith(
          (ref) => _CountedMarks(
            storage,
            ref.watch(historyRepositoryProvider),
            ref.watch(animeWitcherAccountServiceProvider),
            () {},
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    final item = MultimediaItem(
      title: 'Anime',
      url: 'show://extension',
      provider: 'fictional.extension',
      posterUrl: '',
    );
    final episode = Episode(
      name: 'First',
      url: ' raw|episode://1 ',
      season: 1,
      episode: 1,
    );
    final key = downloadedFileKey(item, episode: episode);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: EpisodeCard(episode: episode, parentItem: item),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final print = debugPrint;
    var builds = 0;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message == 'DETAILS0216_FILE_KEY') builds++;
    };
    try {
      for (var i = 0; i < 8; i++) {
        container.read(episodeWatchRevisionProvider.notifier).bump();
        await tester.pumpAndSettle();
      }
    } finally {
      debugPrint = print;
    }
    if (const bool.fromEnvironment('AW_CYCLE0216_INSTRUMENTED')) {
      const stock = bool.fromEnvironment('AW_CYCLE0216_STOCK');
      expect(builds, stock ? 8 : 0);
      debugPrint('DETAILS0216 unchanged file key generations=$builds');
    }
    expect(find.byIcon(Icons.delete_outline_rounded), findsNothing);
    files.publish(key, File('/mocked/final.mp4'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.delete_outline_rounded), findsOneWidget);
    expect(files.checks, 1);
  });

  testWidgets('episode cards share extension download scope across watch ticks', (
    tester,
  ) async {
    final storage = _Storage();
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        downloadsProvider.overrideWith(_Downloads.new),
        watchHistoryProvider.overrideWith(_History.new),
        downloadedFilesProvider.overrideWith(_Files.new),
        detailsControllerProvider.overrideWith2((_) => _Details()),
        episodeWatchRepositoryProvider.overrideWith(
          (ref) => _CountedMarks(
            storage,
            ref.watch(historyRepositoryProvider),
            ref.watch(animeWitcherAccountServiceProvider),
            () {},
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    final item = MultimediaItem(
      title: 'Anime',
      url: 'show://extension',
      provider: 'fictional.extension',
      posterUrl: '',
    );
    final print = debugPrint;
    var scopeBuilds = 0;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message == 'DETAILS0212_SCOPE_BUILD') scopeBuilds++;
    };
    try {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: ListView(
                children: [
                  for (var i = 1; i <= 12; i++)
                    EpisodeCard(
                      episode: Episode(
                        name: 'Episode $i',
                        url: 'new-$i',
                        season: 1,
                        episode: i,
                      ),
                      parentItem: item,
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      const stock = bool.fromEnvironment('AW_CYCLE0212_STOCK');
      const instrumented = bool.fromEnvironment('AW_CYCLE0212_INSTRUMENTED');
      final mounted = find.byType(EpisodeCard).evaluate().length;
      expect(mounted, greaterThan(2));
      if (instrumented) {
        if (stock) {
          expect(scopeBuilds, greaterThanOrEqualTo(mounted));
        } else {
          expect(scopeBuilds, 1);
        }
      }
      final cold = scopeBuilds;
      scopeBuilds = 0;
      var builds = 0;
      debugOnRebuildDirtyWidget = (element, _) {
        if (element.widget is EpisodeCard) builds++;
      };
      for (var i = 0; i < 8; i++) {
        container.read(episodeWatchRevisionProvider.notifier).bump();
        await tester.pumpAndSettle();
      }
      expect(builds, greaterThanOrEqualTo(mounted * 8));
      if (instrumented) {
        expect(scopeBuilds, stock ? builds : 0);
        print(
          'DETAILS0212 scope builds cold=$cold, watch=$scopeBuilds, card rebuilds=$builds',
        );
      }
    } finally {
      debugOnRebuildDirtyWidget = null;
      debugPrint = print;
    }
  });

  testWidgets(
    'explicit watched and unwatched episode cards resolve marks once',
    (tester) async {
      final storage = _Storage();
      late _CountedMarks marks;
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          downloadsProvider.overrideWith(_Downloads.new),
          watchHistoryProvider.overrideWith(_History.new),
          downloadedFilesProvider.overrideWith(_Files.new),
          detailsControllerProvider.overrideWith2((_) => _Details()),
          episodeWatchRepositoryProvider.overrideWith(
            (ref) => marks = _CountedMarks(
              storage,
              ref.watch(historyRepositoryProvider),
              ref.watch(animeWitcherAccountServiceProvider),
              () {},
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      final item = MultimediaItem(
        title: 'Anime',
        url: 'show://s',
        posterUrl: '',
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: ListView(
                children: [
                  for (var i = 1; i <= 3; i++)
                    EpisodeCard(
                      key: ValueKey('watch-card-$i'),
                      episode: Episode(
                        name: 'Episode $i',
                        url: 'e$i',
                        season: 1,
                        episode: i,
                      ),
                      parentItem: item,
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(EpisodeCard), findsNWidgets(3));
      marks.reads.clear();
      container.read(episodeWatchRevisionProvider.notifier).bump();
      await tester.pumpAndSettle();
      const stock = bool.fromEnvironment('AW_CYCLE0207_STOCK');
      expect(
        marks.reads,
        stock ? {'e1': 2, 'e2': 2, 'e3': 2} : {'e1': 1, 'e2': 1, 'e3': 2},
      );
      final context = tester.element(
        find.byKey(const ValueKey('watch-card-1')),
      );
      final watched = AppLocalizations.of(context)!.watched.toUpperCase();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('watch-card-1')),
          matching: find.text(watched),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('watch-card-2')),
          matching: find.text(watched),
        ),
        findsNothing,
      );
      if (const bool.fromEnvironment('AW_CYCLE0207_INSTRUMENTED')) {
        debugPrint('DETAILS0207 explicit mark reads=${marks.reads}');
      }
    },
  );

  testWidgets(
    'selection changes only the episode cards with new visual state',
    (tester) async {
      final files = _Files();
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(_Storage()),
          downloadsProvider.overrideWith(_Downloads.new),
          watchHistoryProvider.overrideWith(_History.new),
          downloadedFilesProvider.overrideWith(() => files),
          detailsControllerProvider.overrideWith2((_) => _Details()),
        ],
      );
      addTearDown(container.dispose);
      final item = MultimediaItem(title: 'Test', url: 'series', posterUrl: '');
      final episodes = [
        for (var index = 1; index <= 6; index++)
          Episode(
            name: 'Episode $index',
            url: 'episode-$index',
            season: 1,
            episode: index,
          ),
      ];
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: ListView.builder(
                itemCount: episodes.length,
                itemBuilder: (_, index) =>
                    EpisodeCard(episode: episodes[index], parentItem: item),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final mounted = find.byType(EpisodeCard).evaluate().length;
      expect(mounted, greaterThan(2));
      final details = container.read(
        detailsControllerProvider(item.url).notifier,
      );
      details.toggleEpisodeSelection(episodes.first);
      await tester.pumpAndSettle();

      final builds = <String>[];
      debugOnRebuildDirtyWidget = (element, _) {
        final widget = element.widget;
        if (widget is EpisodeCard) builds.add(widget.episode.url);
      };
      addTearDown(() => debugOnRebuildDirtyWidget = null);
      details.toggleEpisodeSelection(episodes[1]);
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.check_circle_rounded), findsNWidgets(2));
      const baseline = bool.fromEnvironment('AW_EPISODE_CARD_BASELINE');
      debugPrint(
        'METRIC episode_card_rebuilds=${builds.length} mounted=$mounted',
      );
      expect(builds.length, baseline ? mounted : 1);
      expect(builds, contains(episodes[1].url));
      builds.clear();
      details.clearEpisodeSelection();
      await tester.pumpAndSettle();
      expect(builds.length, mounted);
      expect(find.byIcon(Icons.check_circle_rounded), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('another episode file result does not rebuild this card', (
    tester,
  ) async {
    final files = _Files();
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(_Storage()),
        downloadsProvider.overrideWith(_Downloads.new),
        watchHistoryProvider.overrideWith(_History.new),
        downloadedFilesProvider.overrideWith(() => files),
        detailsControllerProvider.overrideWith2((_) => _Details()),
      ],
    );
    addTearDown(container.dispose);
    final item = MultimediaItem(title: 'Test', url: 'series', posterUrl: '');
    final episode = Episode(
      name: 'Episode 1',
      url: 'episode-1',
      season: 1,
      episode: 1,
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: EpisodeCard(episode: episode, parentItem: item),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    var builds = 0;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      if (element.widget is EpisodeCard) builds++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    files.publish('another-episode', null);
    await tester.pump();
    expect(builds, 0);
    files.publish(
      downloadedFileKey(item, episode: episode),
      File('/test/video.mp4'),
    );
    await tester.pump();
    expect(builds, 1);
    expect(files.checks, 1);
    expect(tester.takeException(), isNull);
    debugOnRebuildDirtyWidget = null;
  });

  testWidgets('only current owned native progress updates an episode card', (
    tester,
  ) async {
    final downloads = _Downloads();
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(_Storage()),
        downloadsProvider.overrideWith(() => downloads),
        watchHistoryProvider.overrideWith(_History.new),
        downloadedFilesProvider.overrideWith(_Files.new),
        detailsControllerProvider.overrideWith2((_) => _Details()),
        downloadProgressProvider.overrideWith(
          (ref) => ref.watch(_testProgressProvider),
        ),
      ],
    );
    addTearDown(container.dispose);
    final item = MultimediaItem(title: 'Test', url: 'series', posterUrl: '');
    final episode = Episode(name: 'Episode 1', url: 'episode-1', episode: 1);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: EpisodeCard(episode: episode, parentItem: item),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    DownloadItem row(double progress, {TaskStatus status = TaskStatus.running}) =>
        DownloadItem(
          task: DownloadTaskPresentation(
            taskId: 'generation-new',
            url: 'https://example.test/video.mp4',
            filename: 'video.mp4',
          ),
          item: item,
          episode: episode,
          trackingUrl: episode.url,
          logicalId: 'current',
          progress: progress,
          status: status,
          timestamp: 0,
        );
    downloads.publish(row(.25));
    await tester.pumpAndSettle();
    expect(find.text('25%'), findsOneWidget);

    var builds = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is EpisodeCard) builds++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    final progress = container.read(_testProgressProvider.notifier);
    progress.publish(key: 'other', taskId: 'generation-other', progress: .81);
    await tester.pump();
    progress.publish(key: 'current', taskId: 'generation-old', progress: .91);
    await tester.pump();
    expect(builds, 0);
    expect(find.text('25%'), findsOneWidget);

    const baseline = bool.fromEnvironment('DETAILS_MEASURE_0248_BASELINE');
    const byteTicks = [.32, .40, .49, .56, .64, .75];
    for (final value in byteTicks) {
      // The transport can replace the active Downloads row itself, not just
      // the independent logical progress map.
      downloads.publish(row(value));
      await tester.pump();
      expect(find.text('${(value * 100).toInt()}%'), findsOneWidget);
    }
    expect(builds, baseline ? byteTicks.length : 0);

    progress.publish(key: 'current', taskId: 'generation-new', progress: .42);
    await tester.pump();
    expect(builds, baseline ? byteTicks.length + 1 : 0);
    expect(find.text('42%'), findsOneWidget);
    progress.publish(
      key: 'current',
      taskId: 'generation-new',
      progress: .42,
      status: TaskStatus.paused,
    );
    await tester.pump();
    expect(builds, baseline ? byteTicks.length + 2 : 0);
    debugPrintSynchronously('DETAILS0248 BODY_BUILDS $builds');
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    expect(find.text('42%'), findsNothing);
    downloads.publish(row(1, status: TaskStatus.complete));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.delete_outline_rounded), findsOneWidget);
    expect(find.byIcon(Icons.pause_rounded), findsNothing);
    downloads.publish(row(0, status: TaskStatus.canceled));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.save_alt_rounded), findsOneWidget);
    expect(tester.takeException(), isNull);
    debugOnRebuildDirtyWidget = null;
  });
}
