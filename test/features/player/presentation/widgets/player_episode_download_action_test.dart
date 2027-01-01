import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/utils/download_progress_data.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/download_launcher.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/download_management_dialog.dart';
import 'package:animewitcher/features/details/presentation/widgets/download_progress_dialog.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_action_chip.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_side_panel.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

final _episode = Episode(
  name: 'Episode nine',
  url: 'https://animewitcher.test/show/9',
  episode: 9,
);
final _show = MultimediaItem(
  title: 'Saved show',
  url: 'https://animewitcher.test/show',
  posterUrl: '',
  contentType: MultimediaContentType.anime,
  episodes: [_episode],
);
final _savedFile = File('/saved/episode-nine.mp4');

DownloadItem _download({
  TaskStatus status = TaskStatus.complete,
  MultimediaItem? item,
  Episode? episode,
  String taskId = 'episode-nine-task',
  String? logicalId = 'episode-nine-logical',
  double? progress,
  int? totalBytes,
}) => DownloadItem(
  task: DownloadTaskPresentation(
    taskId: taskId,
    url: 'https://cdn.test/9.mp4',
    filename: '9.mp4',
  ),
  item: item ?? _show,
  episode: episode ?? _episode,
  logicalId: logicalId,
  trackingUrl: (episode ?? _episode).url,
  destinationPath: _savedFile.path,
  status: status,
  totalBytes: totalBytes,
  progress: progress ?? (status == TaskStatus.complete ? 1 : 0.4),
  timestamp: 1,
);

class _Downloads extends DownloadsNotifier {
  _Downloads(this.items, {this.error});
  final List<DownloadItem> items;
  final Object? error;
  final removed = <DownloadItem>[];
  final pausedTaskIds = <String>[];

  @override
  Future<List<DownloadItem>> build() async => items;

  void replace(List<DownloadItem> items) => state = AsyncData(items);

  void fail() => state = AsyncError<List<DownloadItem>>(
    StateError('fixture download refresh unavailable'),
    StackTrace.current,
  );

  @override
  Future<void> removeDownload(DownloadItem item) async {
    if (error != null) throw error!;
    removed.add(item);
    state = AsyncData(
      state.requireValue.where((d) => d.id != item.id).toList(),
    );
  }

  @override
  Future<void> pauseDownload(String taskId) async {
    pausedTaskIds.add(taskId);
  }
}

class _CountingDownloads extends ListBase<DownloadItem> {
  _CountingDownloads(this._items);

  final List<DownloadItem> _items;
  int reads = 0;

  @override
  int get length => _items.length;

  @override
  set length(int _) => throw UnsupportedError('Download snapshot');

  @override
  DownloadItem operator [](int index) {
    reads++;
    return _items[index];
  }

  @override
  void operator []=(int index, DownloadItem value) =>
      throw UnsupportedError('Download snapshot');
}

class _Progress extends Notifier<Map<String, DownloadProgressData>> {
  @override
  Map<String, DownloadProgressData> build() => const {};

  void replace(Map<String, DownloadProgressData> next) => state = next;
}

final _progressUpdates =
    NotifierProvider<_Progress, Map<String, DownloadProgressData>>(
      _Progress.new,
    );

class _Files extends DownloadedFiles {
  _Files(this.cached, {this.cacheOnly = false});
  final bool cached;
  final bool cacheOnly;
  Object? checkError;
  Completer<void>? pendingCheck;
  final checkedItems = <MultimediaItem>[];

  @override
  Map<String, File?> build() => {
    downloadedFileKey(_show, episode: _episode): cached ? _savedFile : null,
  };

  @override
  Future<void> checkFile(MultimediaItem item, {Episode? episode}) async {
    checkedItems.add(item);
    await pendingCheck?.future;
    if (checkError != null) throw checkError!;
    final completed = completedEpisodeDownload(
      ref.read(downloadsProvider).value ?? [],
      item,
      episode!,
    );
    state = {
      ...state,
      downloadedFileKey(item, episode: episode):
          cached && (completed != null || cacheOnly) ? _savedFile : null,
    };
  }
}

class _Player extends PlayerController {
  @override
  PlayerState build() => PlayerState(activeEpisodeUrl: _episode.url);
}

class _Details extends DetailsController {
  @override
  DetailsState build(String itemUrl) => DetailsState(item: _show);
}

class _History extends Fake implements HistoryRepository {
  @override
  ({int position, int duration}) getEpisodeTimeline(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => (position: 0, duration: 0);

  @override
  int positionForItem(
    MultimediaItem item, {
    String? episodeUrl,
    int? season,
    int? episode,
  }) => 0;

  @override
  int durationForItem(
    MultimediaItem item, {
    String? episodeUrl,
    int? season,
    int? episode,
  }) => 0;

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

class _Watch extends Fake implements EpisodeWatchRepository {
  @override
  bool isWatched(String mainUrl, Episode episode) => false;

  @override
  bool isWatchedFor(MultimediaItem item, Episode episode) => false;
}

class _Launcher extends DownloadLauncher {
  _Launcher(super.ref);
  final launched = <String>[];
  final sourceItems = <MultimediaItem>[];

  @override
  Future<void> launch(
    BuildContext context,
    MultimediaItem item, {
    String? episodeUrl,
    Episode? episode,
  }) async {
    launched.add(episodeUrl!);
    sourceItems.add(item);
  }
}

Future<ProviderContainer> _pumpPanel(
  WidgetTester tester, {
  required _Downloads downloads,
  bool cached = true,
  _Files? files,
  NotificationService? notifications,
  MultimediaItem? item,
  Map<String, DownloadProgressData>? progress,
  ValueNotifier<MultimediaItem>? selectedItem,
  bool liveProgress = false,
  VoidCallback? onPanelClose,
}) async {
  final container = ProviderContainer(
    overrides: [
      downloadsProvider.overrideWith(() => downloads),
      downloadedFilesProvider.overrideWith(() => files ?? _Files(cached)),
      playerControllerProvider.overrideWith(_Player.new),
      detailsControllerProvider(_show.url).overrideWith(_Details.new),
      if (item != null && item.url != _show.url)
        detailsControllerProvider(item.url).overrideWith(_Details.new),
      historyRepositoryProvider.overrideWithValue(_History()),
      episodeWatchRepositoryProvider.overrideWithValue(_Watch()),
      downloadLauncherProvider.overrideWith((ref) => _Launcher(ref)),
      if (liveProgress)
        downloadProgressProvider.overrideWith(
          (ref) => ref.watch(_progressUpdates),
        )
      else
        downloadProgressProvider.overrideWithValue(
          progress ??
              {
                if (downloads.items.isNotEmpty)
                  'episode-nine-logical': DownloadProgressData(
                    taskId: downloads.items.single.id,
                    progress: 0.4,
                    status: downloads.items.single.status,
                  ),
              },
        ),
      if (notifications != null)
        notificationServiceProvider.overrideWithValue(notifications),
    ],
  );
  addTearDown(container.dispose);
  await container.read(downloadsProvider.future);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData.dark(),
        home: Scaffold(
          body: Align(
            alignment: Alignment.centerRight,
            child: SizedBox(
              width: 430,
              child: selectedItem == null
                  ? PlayerEpisodesPanel(
                      item: item ?? _show,
                      onClose: onPanelClose ?? () {},
                    )
                  : ValueListenableBuilder<MultimediaItem>(
                      valueListenable: selectedItem,
                      builder: (context, selected, _) => PlayerEpisodesPanel(
                        item: selected,
                        onClose: onPanelClose ?? () {},
                      ),
                    ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return container;
}

void main() {
  test('visible transfer fractions distinguish a real zero from unknown', () {
    for (final raw in [-1.0, double.nan, double.infinity, -double.infinity]) {
      expect(visibleDownloadFraction(raw), isNull);
    }
    expect(visibleDownloadFraction(0), 0);
    expect(visibleDownloadFraction(.42), .42);
    expect(visibleDownloadFraction(1.3), 1);
  });

  testWidgets(
    '179 compact-looking episode action provides a full touch target without selecting the row',
    (t) async {
      var playerSelections = 0;
      final c = await _pumpPanel(
        t,
        downloads: _Downloads([]),
        cached: false,
        onPanelClose: () => playerSelections++,
      );
      final chip = find.byType(EpisodeActionChip);
      final bounds = t.getRect(chip);
      debugPrint('ROUND179 action size=${bounds.size}');
      expect(bounds.shortestSide, greaterThanOrEqualTo(48));
      await t.tapAt(bounds.topLeft + const Offset(24, 3));
      await t.pump();
      expect((c.read(downloadLauncherProvider) as _Launcher).launched, [
        _episode.url,
      ]);
      expect(playerSelections, 0);
    },
  );
  testWidgets(
    '180 transfer state is truthful before the first live tick then follows the matching task',
    (t) async {
      final paused = _download(status: TaskStatus.paused);
      final c = await _pumpPanel(
        t,
        downloads: _Downloads([paused]),
        cached: false,
        liveProgress: true,
      );
      final chip = find.byType(EpisodeActionChip);
      final l10n = AppLocalizations.of(t.element(chip))!;
      debugPrint(
        'ROUND180 before tick=${t.widget<EpisodeActionChip>(chip).tooltip}',
      );
      expect(t.widget<EpisodeActionChip>(chip).tooltip, l10n.downloadPaused);
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
      c.read(_progressUpdates.notifier).replace({
        'episode-nine-logical': DownloadProgressData(
          taskId: paused.id,
          progress: .4,
          status: TaskStatus.running,
        ),
      });
      await t.pump();
      expect(t.widget<EpisodeActionChip>(chip).tooltip, l10n.downloading);
      expect(find.text('40%'), findsOneWidget);
      c.read(_progressUpdates.notifier).replace({
        'episode-nine-logical': DownloadProgressData(
          taskId: paused.id,
          progress: -1,
          status: TaskStatus.failed,
        ),
      });
      await t.pump();
      expect(t.widget<EpisodeActionChip>(chip).tooltip, l10n.statusFailed);
      expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
      expect(
        find.descendant(
          of: chip,
          matching: find.byType(CircularProgressIndicator),
        ),
        findsNothing,
      );
    },
  );
  testWidgets(
    '181 unknown native transfer fractions do not invent negative percentages',
    (t) async {
      final item = _download(
        status: TaskStatus.running,
        progress: -1,
        totalBytes: 2000000,
      );
      await _pumpPanel(
        t,
        downloads: _Downloads([item]),
        cached: false,
        progress: {},
      );
      final chip = find.byType(EpisodeActionChip);
      expect(chip, findsOneWidget);
      debugPrint(
        'ROUND181 negativePercent=${find.text('-100%').evaluate().length}',
      );
      expect(find.text('-100%'), findsNothing);
      final progress = find.descendant(
        of: chip,
        matching: find.byType(CircularProgressIndicator),
      );
      expect(t.widget<CircularProgressIndicator>(progress).value, isNull);
      await t.tap(chip);
      await t.pump();
      expect(find.byType(DownloadProgressDialog), findsOneWidget);
      await t.pump(const Duration(milliseconds: 220));
      expect(
        find.descendant(
          of: find.byType(DownloadProgressDialog),
          matching: find.text('--%'),
        ),
        findsOneWidget,
      );
      expect(find.text('-- / 2.00 MB'), findsOneWidget);
      expect(find.text('-100%'), findsNothing);
    },
  );
  testWidgets(
    '182 desktop keyboard can download a listed episode separately from playing it',
    (t) async {
      var playerSelections = 0;
      final c = await _pumpPanel(
        t,
        downloads: _Downloads([]),
        cached: false,
        onPanelClose: () => playerSelections++,
      );
      bool focused() =>
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<EpisodeActionChip>() !=
          null;
      for (var i = 0; i < 8 && !focused(); i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
      }
      debugPrint('ROUND182 action keyboard reachable=${focused()}');
      expect(focused(), isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
      expect((c.read(downloadLauncherProvider) as _Launcher).launched, [
        _episode.url,
      ]);
      expect(playerSelections, 0);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('open episode progress stays untouched by unrelated transfers', (
    tester,
  ) async {
    final active = _download(status: TaskStatus.running);
    final downloads = _Downloads([active]);
    final container = await _pumpPanel(
      tester,
      downloads: downloads,
      cached: false,
      liveProgress: true,
    );
    final progress = container.read(_progressUpdates.notifier);
    DownloadProgressData snapshot(double value) => DownloadProgressData(
      taskId: active.id,
      progress: value,
      status: TaskStatus.running,
    );
    final dialog = find.byType(DownloadProgressDialog);
    Finder textInDialog(String text) =>
        find.descendant(of: dialog, matching: find.text(text));

    await tester.tap(find.byType(EpisodeActionChip));
    await tester.pumpAndSettle();
    expect(textInDialog('40%'), findsOneWidget);
    progress.replace({'episode-nine-logical': snapshot(0.5)});
    await tester.pump();
    expect(textInDialog('50%'), findsOneWidget);

    var previous = tester.widget<DownloadProgressDialog>(dialog);
    var rebuilds = 0;
    final otherShow = _show.copyWith(url: '${_show.url}/other');
    for (var i = 0; i < 20; i++) {
      final unrelated = _download(
        item: otherShow,
        status: TaskStatus.running,
        taskId: 'other-task',
        logicalId: 'other-logical',
        progress: i / 20,
      );
      // Model reconstruction must not make identical visible values dirty.
      downloads.replace([_download(status: TaskStatus.running), unrelated]);
      progress.replace({
        'episode-nine-logical': snapshot(0.5),
        'other-logical': DownloadProgressData(
          taskId: unrelated.id,
          progress: i / 20,
          status: TaskStatus.running,
        ),
      });
      await tester.pump();
      final current = tester.widget<DownloadProgressDialog>(dialog);
      if (!identical(previous, current)) rebuilds++;
      previous = current;
    }
    debugPrint('METRIC playback_episode_progress_dialog_rebuilds=$rebuilds');
    expect(rebuilds, 0);

    progress.replace({'episode-nine-logical': snapshot(0.75)});
    await tester.pump();
    expect(textInDialog('75%'), findsOneWidget);
    expect(
      tester.widget<DownloadProgressDialog>(dialog),
      isNot(same(previous)),
    );
  });

  testWidgets('unrelated transfer ticks do not rebuild the episode row', (
    tester,
  ) async {
    final active = _download(status: TaskStatus.running);
    final downloads = _Downloads([active]);
    final container = await _pumpPanel(
      tester,
      downloads: downloads,
      cached: false,
      liveProgress: true,
    );
    final progress = container.read(_progressUpdates.notifier);
    DownloadProgressData snapshot(double value) => DownloadProgressData(
      taskId: active.id,
      progress: value,
      status: TaskStatus.running,
    );
    progress.replace({'episode-nine-logical': snapshot(0.5)});
    await tester.pump();
    expect(find.text('50%'), findsOneWidget);

    final chip = find.byType(EpisodeActionChip);
    var previous = tester.widget<EpisodeActionChip>(chip);
    var rowRebuilds = 0;
    final otherShow = _show.copyWith(url: '${_show.url}/other');
    for (var i = 0; i < 20; i++) {
      final unrelated = _download(
        item: otherShow,
        status: TaskStatus.running,
        taskId: 'other-task',
        logicalId: 'other-logical',
        progress: i / 20,
      );
      downloads.replace([active, unrelated]);
      progress.replace({
        'episode-nine-logical': snapshot(0.5),
        'other-logical': DownloadProgressData(
          taskId: unrelated.id,
          progress: i / 20,
          status: TaskStatus.running,
        ),
      });
      await tester.pump();
      final current = tester.widget<EpisodeActionChip>(chip);
      if (!identical(previous, current)) rowRebuilds++;
      previous = current;
    }
    debugPrint('METRIC playback_episode_row_rebuilds=$rowRebuilds');
    expect(rowRebuilds, 0);

    progress.replace({'episode-nine-logical': snapshot(0.75)});
    await tester.pump();
    expect(find.text('75%'), findsOneWidget);
    expect(tester.widget<EpisodeActionChip>(chip), isNot(same(previous)));
  });

  testWidgets('episode row shares download lookup on each snapshot', (
    tester,
  ) async {
    final downloads = _Downloads([]);
    final files = _Files(false);
    await _pumpPanel(tester, downloads: downloads, files: files);
    final chip = find.byType(EpisodeActionChip);
    final initial = tester.widget<EpisodeActionChip>(chip);
    final initialChecks = files.checkedItems.length;
    final otherEpisode = Episode(
      name: 'Another episode',
      url: 'https://animewitcher.test/other',
    );
    final otherShow = _show.copyWith(url: '${_show.url}/other');
    final otherTasks = List.generate(
      512,
      (index) => _download(
        status: TaskStatus.running,
        episode: otherEpisode,
        item: otherShow,
        taskId: 'unrelated-task-$index',
        logicalId: 'unrelated-logical-$index',
      ),
    );
    final allReads = <int>[];
    for (var tick = 0; tick < 12; tick++) {
      final snapshot = _CountingDownloads(otherTasks);
      downloads.replace(snapshot);
      await tester.pump();
      allReads.add(snapshot.reads);
      expect(tester.widget<EpisodeActionChip>(chip), same(initial));
    }
    expect(files.checkedItems.length, initialChecks);
    expect(allReads.toSet(), hasLength(1));
    const stock = bool.fromEnvironment('CYCLE13_EPISODE_DOWNLOAD_SCAN_BASELINE');
    expect(allReads.first, stock ? greaterThanOrEqualTo(2 * otherTasks.length) : otherTasks.length);
    debugPrint('PLAYBACK11_ROW_DOWNLOADS reads=${allReads.join(",")}');

    final active = _download(status: TaskStatus.running, progress: 0.6);
    final replacement = _download(
      status: TaskStatus.running,
      taskId: 'new-task',
      logicalId: 'new-logical',
      progress: 0.7,
    );
    final completed = _download();
    downloads.replace([...otherTasks, active]);
    await tester.pump();
    expect(find.text('60%'), findsOneWidget);
    expect(files.checkedItems.length, initialChecks);

    // Retain the synchronous edge, but let the existing file-check callback
    // re-read the current owner at the frame boundary.
    downloads.replace([...otherTasks, completed]);
    downloads.replace([...otherTasks, replacement]);
    await tester.pump();
    expect(find.text('70%'), findsOneWidget);
    expect(files.checkedItems.length, initialChecks);

    downloads.replace([...otherTasks, completed]);
    await tester.pump();
    expect(find.byIcon(Icons.delete_outline_rounded), findsOneWidget);
    expect(files.checkedItems.length, initialChecks + 1);

    downloads.replace(otherTasks);
    await tester.pump();
    expect(find.byIcon(Icons.save_alt_rounded), findsOneWidget);
    expect(files.checkedItems.length, initialChecks + 1);
  });

  testWidgets('one pass preserves first downloads and rejects late legacy alias collisions', (
    tester,
  ) async {
    final firstDone = _download(taskId: 'completed-first', logicalId: 'completed-first');
    final secondDone = _download(taskId: 'completed-second', logicalId: 'completed-second');
    final legacy = _download(
      status: TaskStatus.running,
      taskId: 'legacy-active',
      logicalId: null,
      progress: .6,
    );
    final duplicate = _download(
      status: TaskStatus.running,
      taskId: 'duplicate-active',
      logicalId: 'duplicate-active',
      progress: .9,
    );
    final wrongShow = _download(
      item: _show.copyWith(url: '${_show.url}/other'),
      status: TaskStatus.canceled,
      taskId: 'foreign-show',
      logicalId: 'foreign-show',
    );
    final wrongProvider = _download(
      item: _show.copyWith(provider: 'other.provider'),
      taskId: 'foreign-provider',
      logicalId: 'foreign-provider',
    );
    final accepted = [firstDone, legacy, duplicate, secondDone];
    final downloads = _Downloads([...accepted, wrongShow, wrongProvider]);
    final container = await _pumpPanel(
      tester,
      downloads: downloads,
      cached: false,
      progress: {
        _episode.url: const DownloadProgressData(
          taskId: 'legacy-active',
          progress: .82,
          status: TaskStatus.running,
        ),
      },
    );
    expect(find.text('60%'), findsOneWidget);
    expect(find.text('82%'), findsNothing);
    expect(find.text('90%'), findsNothing);
    await tester.tap(find.byType(EpisodeActionChip));
    await tester.pump();
    expect(find.byType(DownloadProgressDialog), findsNothing);

    downloads.replace([...accepted, wrongProvider]);
    await tester.pump();
    expect(find.text('60%'), findsOneWidget);
    downloads.replace(accepted);
    await tester.pump();
    expect(find.text('82%'), findsOneWidget);
    await tester.tap(find.byType(EpisodeActionChip));
    await tester.pump();
    final progress = find.byType(DownloadProgressDialog);
    expect(progress, findsOneWidget);
    expect(tester.widget<DownloadProgressDialog>(progress).trackingUrl, _episode.url);
    Navigator.of(tester.element(progress)).pop();
    await tester.pumpAndSettle();

    downloads.fail();
    await tester.pumpAndSettle();
    final failed=container.read(downloadsProvider);
    expect(failed.hasError,isTrue);
    if (failed.hasValue) {
      expect(find.text('82%'),findsOneWidget);
    } else {
      expect(find.byIcon(Icons.save_alt_rounded), findsOneWidget);
    }
    downloads.replace(accepted);
    await tester.pump();
    expect(find.text('82%'), findsOneWidget);

    downloads.replace([firstDone, secondDone]);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.delete_outline_rounded), findsOneWidget);
    await tester.tap(find.byIcon(Icons.delete_outline_rounded));
    await tester.pumpAndSettle();
    final l10n = AppLocalizations.of(tester.element(find.byType(AlertDialog)))!;
    await tester.tap(find.widgetWithText(FilledButton, l10n.delete));
    await tester.pumpAndSettle();
    expect(downloads.removed, [same(firstDone)]);
    expect(find.byIcon(Icons.delete_outline_rounded), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('blank episode URL cannot acquire the completed download action', (
    tester,
  ) async {
    final episode = Episode(name: 'Missing link', url: '  ', episode: 1);
    final parent = _show.copyWith(episodes: [episode]);
    final done = _download(item: parent, episode: episode);
    final active = _download(
      item: parent,
      episode: episode,
      status: TaskStatus.running,
      taskId: 'blank-active',
      logicalId: 'blank-active',
      progress: .44,
    );
    final downloads = _Downloads([done]);
    await _pumpPanel(tester, downloads: downloads, item: parent, cached: false, progress: const {});
    expect(find.byIcon(Icons.save_alt_rounded), findsOneWidget);
    expect(find.byIcon(Icons.delete_outline_rounded), findsNothing);
    downloads.replace([done, active]);
    await tester.pump();
    expect(find.text('44%'), findsOneWidget);
    downloads.replace([done]);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.save_alt_rounded), findsOneWidget);
    expect(find.byIcon(Icons.delete_outline_rounded), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'queued download opens by logical ID before first progress snapshot',
    (tester) async {
      final otherShow = _show.copyWith(url: '${_show.url}/other');
      final otherTask = _download(item: otherShow, status: TaskStatus.running);
      final queued = _download(
        status: TaskStatus.enqueued,
        taskId: 'episode-queued-task',
        logicalId: 'episode-queued-logical',
        progress: 0,
      );
      final downloads = _Downloads([otherTask, queued]);
      await _pumpPanel(
        tester,
        downloads: downloads,
        cached: false,
        progress: {
          _episode.url: DownloadProgressData(
            taskId: otherTask.id,
            progress: 0.4,
            status: otherTask.status,
          ),
        },
      );

      expect(find.text('0%'), findsOneWidget);
      await tester.tap(find.byType(EpisodeActionChip));
      await tester.pump();

      expect(find.byType(DownloadProgressDialog), findsOneWidget);
      expect(
        tester
            .widget<DownloadProgressDialog>(find.byType(DownloadProgressDialog))
            .trackingUrl,
        'episode-queued-logical',
      );
      expect(find.text('40%'), findsNothing);
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.byType(DownloadProgressDialog), findsOneWidget);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(DownloadProgressDialog)),
      )!;
      await tester.tap(find.text(l10n.pause));
      await tester.pump();
      expect(downloads.pausedTaskIds, ['episode-queued-task']);
    },
  );

  testWidgets(
    'stale logical progress opens controls for the active task only',
    (tester) async {
      final task = _download(
        status: TaskStatus.running,
        logicalId: 'episode-logical',
        taskId: 'episode-current-task',
        progress: 0.65,
      );
      final downloads = _Downloads([task]);
      await _pumpPanel(
        tester,
        downloads: downloads,
        cached: false,
        progress: {
          'episode-logical': const DownloadProgressData(
            taskId: 'old-unrelated-task',
            progress: 0.4,
            status: TaskStatus.running,
          ),
        },
      );

      expect(find.text('65%'), findsOneWidget);
      expect(find.text('40%'), findsNothing);
      await tester.tap(find.byType(EpisodeActionChip));
      await tester.pump();
      expect(find.byType(DownloadProgressDialog), findsOneWidget);
      expect(
        tester
            .widget<DownloadProgressDialog>(find.byType(DownloadProgressDialog))
            .trackingUrl,
        'episode-logical',
      );
      expect(find.text('65%'), findsWidgets);
      expect(find.text('40%'), findsNothing);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(DownloadProgressDialog)),
      )!;
      await tester.tap(find.text(l10n.pause));
      await tester.pump();
      expect(downloads.pausedTaskIds, ['episode-current-task']);
    },
  );

  testWidgets('episode URLs shared within one provider respect the show', (
    tester,
  ) async {
    final otherShow = MultimediaItem(
      title: 'Another anime',
      url: '${_show.url}/other',
      posterUrl: '',
      contentType: MultimediaContentType.anime,
      episodes: [_episode],
    );
    final container = await _pumpPanel(
      tester,
      item: otherShow,
      downloads: _Downloads([_download(status: TaskStatus.running)]),
      cached: false,
    );

    expect(find.byIcon(Icons.save_alt_rounded), findsOneWidget);
    await tester.tap(find.byIcon(Icons.save_alt_rounded));
    await tester.pump();
    expect(
      (container.read(
        downloadLauncherProvider,
      ) as _Launcher).sourceItems.single,
      same(otherShow),
    );
  });

  for (final cached in [true, false]) {
    testWidgets('completed episode shows delete with cached file $cached', (
      tester,
    ) async {
      await _pumpPanel(
        tester,
        downloads: _Downloads([_download()]),
        cached: cached,
      );

      final action = tester.widget<EpisodeActionChip>(
        find.byType(EpisodeActionChip),
      );
      expect(action.icon, Icons.delete_outline_rounded);
      expect(
        action.color,
        Theme.of(tester.element(find.byType(EpisodeActionChip)))
            .colorScheme
            .error,
      );
      expect(action.tooltip, 'حذف الحلقة');
      expect(find.byIcon(Icons.download_done_rounded), findsNothing);
    });
  }

  testWidgets('delete asks the shared confirmation and cancel preserves it', (
    tester,
  ) async {
    final downloads = _Downloads([_download()]);
    final container = await _pumpPanel(tester, downloads: downloads);

    await tester.tap(find.byIcon(Icons.delete_outline_rounded));
    await tester.pumpAndSettle();
    final l10n = AppLocalizations.of(tester.element(find.byType(AlertDialog)))!;
    expect(find.text(l10n.confirmDeleteDownload), findsOneWidget);
    expect(find.byType(DownloadManagementDialog), findsNothing);
    expect(downloads.removed, isEmpty);

    await tester.tap(find.text(l10n.cancel));
    await tester.pumpAndSettle();
    expect(container.read(downloadsProvider).requireValue, hasLength(1));
    expect(find.byIcon(Icons.delete_outline_rounded), findsOneWidget);
    await tester.tap(find.byIcon(Icons.delete_outline_rounded));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
  });

  testWidgets('rapid trash activations open only one confirmation', (
    tester,
  ) async {
    await _pumpPanel(tester, downloads: _Downloads([_download()]));

    final action = tester.widget<EpisodeActionChip>(
      find.byType(EpisodeActionChip),
    );
    action.onPressed();
    action.onPressed();
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
  });

  testWidgets(
    'confirmed delete uses the Downloads action and refreshes the row',
    (tester) async {
      final completed = _download();
      final downloads = _Downloads([completed]);
      final container = await _pumpPanel(tester, downloads: downloads);

      await tester.tap(find.byIcon(Icons.delete_outline_rounded));
      await tester.pumpAndSettle();
      final l10n = AppLocalizations.of(
        tester.element(find.byType(AlertDialog)),
      )!;
      await tester.tap(find.widgetWithText(FilledButton, l10n.delete));
      await tester.pumpAndSettle();

      expect(downloads.removed, [same(completed)]);
      expect(container.read(downloadedFilesProvider)[_episode.url], isNull);
      expect(find.byIcon(Icons.delete_outline_rounded), findsNothing);
      expect(find.byIcon(Icons.save_alt_rounded), findsOneWidget);
      expect(
        container.read(playerControllerProvider).activeEpisodeUrl,
        _episode.url,
      );
    },
  );

  testWidgets(
    'a refused delete retains the row and reports the existing error',
    (tester) async {
      final notifications = NotificationService();
      addTearDown(notifications.dispose);
      final downloads = _Downloads([
        _download(),
      ], error: StateError('Unable to delete download while it is in use'));
      await _pumpPanel(
        tester,
        downloads: downloads,
        notifications: notifications,
      );

      await tester.tap(find.byIcon(Icons.delete_outline_rounded));
      await tester.pumpAndSettle();
      final l10n = AppLocalizations.of(
        tester.element(find.byType(AlertDialog)),
      )!;
      await tester.tap(find.widgetWithText(FilledButton, l10n.delete));
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.delete_outline_rounded), findsOneWidget);
      expect(
        notifications.toasts.single.message,
        'Unable to delete download while it is in use',
      );
      notifications.clearToasts();
      await tester.tap(find.byIcon(Icons.delete_outline_rounded));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
    },
  );

  testWidgets('refresh failure after deletion is reported without escaping', (
    tester,
  ) async {
    final notifications = NotificationService();
    addTearDown(notifications.dispose);
    final files = _Files(true);
    final container = await _pumpPanel(
      tester,
      downloads: _Downloads([_download()]),
      files: files,
      notifications: notifications,
    );
    files.checkError = StateError('Download status could not be refreshed');

    await tester.tap(find.byIcon(Icons.delete_outline_rounded));
    await tester.pumpAndSettle();
    final l10n = AppLocalizations.of(tester.element(find.byType(AlertDialog)))!;
    await tester.tap(find.widgetWithText(FilledButton, l10n.delete));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(container.read(downloadsProvider).requireValue, isEmpty);
    expect(
      notifications.toasts.single.message,
      'Download status could not be refreshed',
    );
    notifications.clearToasts();
    await tester.tap(find.byIcon(Icons.delete_outline_rounded));
    await tester.pumpAndSettle();
    expect(find.byType(DownloadManagementDialog), findsOneWidget);
  });

  testWidgets('delete stays guarded until the local-file refresh finishes', (
    tester,
  ) async {
    final files = _Files(true);
    await _pumpPanel(
      tester,
      downloads: _Downloads([_download()]),
      files: files,
    );
    files.pendingCheck = Completer<void>();

    await tester.tap(find.byIcon(Icons.delete_outline_rounded));
    await tester.pumpAndSettle();
    final l10n = AppLocalizations.of(tester.element(find.byType(AlertDialog)))!;
    await tester.tap(find.widgetWithText(FilledButton, l10n.delete));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.delete_outline_rounded));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
    files.pendingCheck!.complete();
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.save_alt_rounded), findsOneWidget);
  });

  testWidgets('a cached-only completed file keeps its management delete path', (
    tester,
  ) async {
    await _pumpPanel(
      tester,
      downloads: _Downloads([]),
      files: _Files(true, cacheOnly: true),
    );

    await tester.tap(find.byIcon(Icons.delete_outline_rounded));
    await tester.pumpAndSettle();

    expect(find.byType(DownloadManagementDialog), findsOneWidget);
    final l10n = AppLocalizations.of(tester.element(find.byType(AlertDialog)))!;
    expect(find.text(l10n.videoAlreadyDownloadedPrompt), findsOneWidget);
  });

  testWidgets('an undownloaded episode keeps its download action', (
    tester,
  ) async {
    final container = await _pumpPanel(
      tester,
      downloads: _Downloads([]),
      cached: false,
    );

    expect(find.byIcon(Icons.delete_outline_rounded), findsNothing);
    await tester.tap(find.byIcon(Icons.save_alt_rounded));
    await tester.pump();
    expect((container.read(downloadLauncherProvider) as _Launcher).launched, [
      _episode.url,
    ]);
    expect(find.byType(AlertDialog), findsNothing);
  });

  for (final status in [TaskStatus.running, TaskStatus.paused]) {
    testWidgets('$status retains its progress control and dialog', (
      tester,
    ) async {
      await _pumpPanel(
        tester,
        downloads: _Downloads([_download(status: status)]),
      );

      expect(find.byIcon(Icons.delete_outline_rounded), findsNothing);
      if (status == TaskStatus.paused) {
        expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
      } else {
        expect(find.text('40%'), findsOneWidget);
      }
      await tester.tap(find.byType(EpisodeActionChip));
      await tester.pump();
      expect(find.byType(DownloadProgressDialog), findsOneWidget);
      expect(
        tester
            .widget<DownloadProgressDialog>(find.byType(DownloadProgressDialog))
            .trackingUrl,
        'episode-nine-logical',
      );
    });
  }
}
