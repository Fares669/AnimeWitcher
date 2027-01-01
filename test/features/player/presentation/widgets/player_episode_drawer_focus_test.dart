import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/utils/download_progress_data.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/download_launcher.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_action_chip.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_side_panel.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

part 'player_drawer_identity_cases.dart';
part 'player_drawer_catalogue_cases.dart';
part 'player_drawer_surface_cases.dart';
part 'player_drawer_current_cases.dart';
part 'player_drawer_highlight_work_cases.dart';

void main() {
  group('drawer continuity', _registerDrawerContinuity);
  group('drawer surface', _registerDrawerSurface);
  group('drawer identity', _registerDrawerIdentity);
  group('drawer current affordance', _registerCurrentEpisodeAffordance);
  group('C47 drawer highlight work', _registerDrawerHighlightWork);
  testWidgets('1018 missing active episode gives drawer Close keyboard focus', (
    t,
  ) async {
    final f = await _Fixture.open(t, missingActive: true);
    expect(f.opened, isTrue);
    expect(f.focusInDrawer, isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(f.opened, isFalse);
    expect(f.transportTaps, 0);
    expect(f.files.requests, isEmpty);
  });

  testWidgets(
    '1019 an unmounted current episode gives focus to Jump instead of transport',
    (t) async {
      final f = await _Fixture.open(t, episodes: 75, activeIndex: 59);
      expect(find.text(f.episodes[59].name), findsNothing);
      expect(f.focusInDrawer, isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(f.opened, isTrue);
      expect(find.text(f.episodes[59].name).hitTestable(), findsOneWidget);
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'episodes_panel_anchor',
      );
      expect(f.transportTaps, 0);
    },
  );

  testWidgets('English Jump to current episode stays usable in split view', (
    t,
  ) async {
    final episodes = [
      for (var i = 1; i <= 70; i++)
        Episode(
          name: 'Local episode $i',
          url: 'local:episode-$i',
          season: 1,
          episode: i,
        ),
    ];
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    final f = _Fixture(t, episodes, activeUrl: episodes[60].url, isTv: false);
    await f.mount(size: const Size(350, 560), locale: const Locale('en'));

    final jump = find.byTooltip('Jump to current episode');
    expect(jump.hitTestable(), findsOneWidget);
    expect(find.byTooltip('انتقل إلى الحلقة الحالية'), findsNothing);
    await t.tap(jump.hitTestable());
    await t.pumpAndSettle();
    expect(find.text(episodes[60].name).hitTestable(), findsOneWidget);
    expect(f.opened, isTrue);
    expect(f.transportTaps, 0);
    expect(t.takeException(), isNull);
  });

  testWidgets('1020 Tab stays inside an open episode drawer', (t) async {
    final f = await _Fixture.open(t);
    expect(f.focusInDrawer, isTrue);
    for (var i = 0; i < 13; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      expect(f.focusInDrawer, isTrue, reason: 'Tab press ${i + 1}');
    }
    await t.pumpAndSettle();
    expect(f.opened, isTrue);
  });

  testWidgets(
    '1021 TV D-pad at drawer edge does not focus underlying playback',
    (t) async {
      final f = await _Fixture.open(t, isTv: true);
      expect(f.focusInDrawer, isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pumpAndSettle();
      expect(f.focusInDrawer, isTrue);
      expect(f.transportFocus.hasPrimaryFocus, isFalse);
    },
  );

  testWidgets(
    '1022 explicit rendition restart invalidates pending drawer result',
    (t) async {
      final f = await _Fixture.open(t);
      await f.chooseSecond();
      f.controller.reopenSource();
      f.completeSecond();
      await t.pumpAndSettle();
      expect(f.controller.started, isEmpty);
    },
  );

  testWidgets('1023 automatic episode advance outranks pending drawer result', (
    t,
  ) async {
    final f = await _Fixture.open(t);
    await f.chooseSecond();
    f.controller.advance(f.episodes.last);
    f.completeSecond();
    await t.pumpAndSettle();
    expect(f.controller.started, isEmpty);
  });

  testWidgets(
    '1024 in-session switch to another stream outranks drawer result',
    (t) async {
      final f = await _Fixture.open(t);
      await f.chooseSecond();
      f.controller.switchStream();
      f.completeSecond();
      await t.pumpAndSettle();
      expect(f.controller.started, isEmpty);
    },
  );

  testWidgets('1025 harmless title refresh preserves pending drawer choice', (
    t,
  ) async {
    final f = await _Fixture.open(t);
    await f.chooseSecond();
    f.controller.updateTitle();
    f.completeSecond();
    await t.pumpAndSettle();
    expect(f.controller.started.single.$1, same(f.episodes[1]));
    expect(f.controller.started.single.$2?.source, 'محلي');
    expect(f.controller.started.single.$2?.url, endsWith('episode-2.mp4'));
  });

  testWidgets(
    '1026 route leaving during chooser failure suppresses stale error',
    (t) async {
      final f = await _Fixture.open(t);
      await f.chooseSecond();
      await t.binding.handlePopRoute();
      await t.pump(const Duration(milliseconds: 20));
      f.failSecond();
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(f.notifications.errors, isEmpty);
      expect(f.controller.started, isEmpty);
      expect(find.byKey(_open), findsOneWidget);
    },
  );

  testWidgets(
    '1027 active drawer chooser errors surface and allow a fresh attempt',
    (t) async {
      final f = await _Fixture.open(t);
      final l10n = AppLocalizations.of(
        t.element(find.byType(PlayerEpisodesPanel)),
      )!;
      await f.chooseSecond();
      f.failSecond();
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(f.notifications.errors, [l10n.playbackError]);
      expect(f.controller.started, isEmpty);
      await t.tap(find.byKey(_show));
      await t.pumpAndSettle();
      await f.chooseSecond();
      f.completeSecond();
      await t.pumpAndSettle();
      expect(f.controller.started.single.$1, same(f.episodes[1]));
    },
  );

  testWidgets('1028 removed episode cannot start from a stale drawer choice', (
    t,
  ) async {
    final f = await _Fixture.open(t);
    await f.chooseSecond();
    f.item.value = (
      show: _item([f.episodes.first, f.episodes.last]),
      revision: 1,
    );
    await t.pumpAndSettle();
    f.completeSecond();
    await t.pumpAndSettle();
    expect(f.controller.started, isEmpty);
  });
  testWidgets(
    '1029 a superseded drawer error does not interrupt the newer choice',
    (t) async {
      final f = await _Fixture.open(t);
      await f.chooseSecond();
      await t.tap(find.byKey(_show));
      await t.pumpAndSettle();
      await t.tap(find.text(f.episodes.last.name).hitTestable());
      await t.pumpAndSettle();
      final newer = f.files.requests[f.episodes.last];
      expect(newer, isNotNull);
      f.failSecond();
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(f.notifications.errors, isEmpty);
      newer!.complete(File('/fixture/episode-3.mp4'));
      await t.pumpAndSettle();
      expect(f.controller.started.single.$1, same(f.episodes.last));
    },
  );
}

const _open = Key('open local player'), _show = Key('show episodes');

MultimediaItem _item(List<Episode> episodes) => MultimediaItem(
  title: 'Local drawer fixture',
  url: 'local:drawer-series',
  posterUrl: '',
  contentType: MultimediaContentType.anime,
  episodes: episodes,
);

class _Controller extends PlayerController {
  _Controller(this.activeUrl);
  final String activeUrl;
  Episode? selected;
  @override
  Episode? get currentEpisode => selected;
  void publishIdentity(Episode row) {
    selected = row;
    state = state.copyWith(
      activeEpisodeUrl: row.url,
      sourceSessionId: state.sourceSessionId + 1,
    );
  }

  final started = <(Episode, StreamResult?)>[];
  @override
  PlayerState build() => PlayerState(activeEpisodeUrl: activeUrl);
  void reopenSource() =>
      state = state.copyWith(sourceSessionId: state.sourceSessionId + 1);
  void advance(Episode episode) =>
      state = state.copyWith(activeEpisodeUrl: episode.url);
  void switchStream() =>
      state = state.copyWith(currentStreamIndex: state.currentStreamIndex + 1);
  void updateTitle() => state = state.copyWith(playerTitle: 'Metadata arrived');
  @override
  Future<void> loadEpisode(
    Episode episode, {
    StreamResult? selectedSource,
  }) async => started.add((episode, selectedSource));
}

class _Files extends DownloadedFiles {
  final requests = <Episode, Completer<File?>>{};
  int probes = 0;
  @override
  Future<void> checkFile(MultimediaItem item, {Episode? episode}) async {}
  @override
  Future<File?> resolveFile(
    MultimediaItem item, {
    Episode? episode,
    String? logicalId,
  }) {
    probes++;
    return (requests[episode!] = Completer<File?>()).future;
  }
}

class _Details extends DetailsController {
  @override
  DetailsState build(String itemUrl) => const DetailsState();
}

class _Downloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => const [];
}

class _History extends Fake implements HistoryRepository {
  @override
  ({int position, int duration}) getEpisodeTimeline(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => (position: 0, duration: 100);
}

class _Watched extends Fake implements EpisodeWatchRepository {
  _Watched(this.enabled);
  final bool enabled;
  @override
  bool isWatched(String mainUrl, Episode episode) => enabled;
  @override
  bool isWatchedFor(MultimediaItem item, Episode episode) => enabled;
}

class _Notifications extends NotificationService {
  final errors = <String>[];
  @override
  void showError(
    String message, {
    String? title,
    IconData? icon,
    Duration duration = NotificationService.defaultDuration,
  }) {
    errors.add(message);
  }
}

class _Fixture {
  _Fixture(
    this.t,
    this.episodes, {
    required String activeUrl,
    required this.isTv,
  }) : controller = _Controller(activeUrl),
       item = ValueNotifier((show: _item(episodes), revision: 0));
  final WidgetTester t;
  final List<Episode> episodes;
  final bool isTv;
  final _Controller controller;
  final ValueNotifier<({MultimediaItem show, int revision})> item;
  final files = _Files();
  final notifications = _Notifications();
  final transportFocus = FocusNode(debugLabel: 'underlying transport');
  late final ProviderContainer container;
  int transportTaps = 0;

  bool get opened => container.read(playerControllerProvider).showEpisodeList;
  bool get focusInDrawer =>
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<PlayerEpisodesPanel>() !=
      null;

  static Future<_Fixture> open(
    WidgetTester t, {
    bool missingActive = false,
    int episodes = 3,
    int activeIndex = 0,
    bool isTv = false,
  }) async {
    final rows = [
      for (var i = 0; i < episodes; i++)
        Episode(
          name: 'Local title ${i + 1}',
          url: 'local:episode-${i + 1}',
          season: 1,
          episode: i + 1,
        ),
    ];
    final f = _Fixture(
      t,
      rows,
      activeUrl: missingActive ? 'local:not listed' : rows[activeIndex].url,
      isTv: isTv,
    );
    await f.mount();
    return f;
  }

  final paint = GlobalKey();

  Future<void> mount({
    Size size = const Size(760, 420),
    ThemeData? theme,
    bool watched = false,
    Locale locale = const Locale('ar'),
    DownloadsNotifier? downloadRows,
    DownloadLauncher Function(Ref)? downloadLauncher,
    HistoryRepository? history,
    EpisodeWatchRepository? marks,
    bool highlightProgress = false,
    bool directional = false,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(item.dispose);
    addTearDown(transportFocus.dispose);
    addTearDown(notifications.dispose);
    container = ProviderContainer(
      overrides: [
        playerControllerProvider.overrideWith(() => controller),
        detailsControllerProvider(detailsControllerKey(item.value.show))
            .overrideWith(_Details.new),
        downloadsProvider.overrideWith(() => downloadRows ?? _Downloads()),
        downloadedFilesProvider.overrideWith(() => files),
        historyRepositoryProvider.overrideWithValue(history ?? _History()),
        episodeWatchRepositoryProvider.overrideWithValue(
          marks ?? _Watched(watched),
        ),
        notificationServiceProvider.overrideWithValue(notifications),
        if (downloadLauncher != null)
          downloadLauncherProvider.overrideWith(downloadLauncher),
        if (highlightProgress)
          downloadProgressProvider.overrideWith(
            (ref) => ref.watch(_drawerHighlightProgress),
          ),
      ],
    );
    addTearDown(container.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: theme,
          locale: locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          builder: directional
              ? (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    navigationMode: NavigationMode.directional,
                  ),
                  child: child!,
                )
              : null,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                key: _open,
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => Consumer(
                      builder: (_, ref, _) {
                        final show = ref.watch(
                          playerControllerProvider.select(
                            (s) => s.showEpisodeList,
                          ),
                        );
                        return Scaffold(
                          body: RepaintBoundary(
                            key: paint,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                if (theme != null)
                                  ColoredBox(
                                    color: theme.scaffoldBackgroundColor,
                                  ),
                                Align(
                                  alignment: Alignment.centerLeft,
                                  child: TextButton(
                                    autofocus: true,
                                    focusNode: transportFocus,
                                    onPressed: () => transportTaps++,
                                    child: theme != null && show
                                        ? const SizedBox.shrink()
                                        : const Text('Play / pause fixture'),
                                  ),
                                ),
                                Align(
                                  alignment: Alignment.topLeft,
                                  child: TextButton(
                                    key: _show,
                                    onPressed: controller.openEpisodeList,
                                    child: theme != null && show
                                        ? const SizedBox.shrink()
                                        : const Text('Open episode list'),
                                  ),
                                ),
                                ValueListenableBuilder(
                                  valueListenable: item,
                                  builder: (_, item, _) => PlayerSidePanel(
                                    isVisible: show,
                                    isTv: isTv,
                                    onDismiss: controller.closeEpisodeList,
                                    child: PlayerEpisodesPanel(
                                      item: item.show,
                                      isVisible: show,
                                      isTv: isTv,
                                      onClose: controller.closeEpisodeList,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
                child: const Text('Open fixture player'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.byKey(_open));
    await t.pumpAndSettle();
    expect(transportFocus.hasPrimaryFocus, isTrue);
    await t.tap(find.byKey(_show));
    await t.pumpAndSettle();
  }

  Future<void> chooseSecond() async {
    final row = find.text(episodes[1].name);
    await t.ensureVisible(row);
    await t.pumpAndSettle();
    await t.tap(row.hitTestable());
    await t.pumpAndSettle();
    expect(files.requests[episodes[1]], isNotNull);
    expect(opened, isFalse);
  }

  void completeSecond() =>
      files.requests[episodes[1]]!.complete(File('/fixture/episode-2.mp4'));
  void failSecond() => files.requests[episodes[1]]!.completeError(
    StateError('simulated unavailable local probe'),
  );
}
