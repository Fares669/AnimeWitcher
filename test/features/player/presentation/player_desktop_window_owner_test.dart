import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/home/presentation/widgets/continue_watching_card.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/player_screen.dart';
import 'package:animewitcher/features/player/presentation/widgets/animewitcher_player_controls.dart';
import 'package:animewitcher/features/player/presentation/widgets/episode_watch_page.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_control_components.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:video_view/video_view.dart' as vv;
import 'package:window_manager/legacy.dart';
import 'package:window_manager/window_manager.dart' show Window;

import '../../../support/arabic_surface_capture.dart';
import '../../../support/memory_storage_service.dart';

const _libraryEnv = 'ANIMEWITCHER_TEST_LIBMPV';
const _capture = ValueKey('window-owner-capture');
const _entry = ValueKey('resume-window-fixture');
const _fullscreen = ValueKey('episode-fullscreen');
const _video = MethodChannel('VideoViewPlugin');
const _videoEvents = MethodChannel('VideoViewPlugin/73');
final _episode = Episode(
  name: 'وصول القطار',
  url: 'fixture:episode-2',
  season: 1,
  episode: 2,
);

class _Window extends Window {
  _Window(this.fullscreen) : super.borrowed(0);

  bool fullscreen;
  int reads = 0;
  final writes = <bool>[];

  @override
  bool get isFullScreen {
    reads++;
    return fullscreen;
  }

  @override
  set isFullScreen(bool value) {
    writes.add(value);
    fullscreen = value;
  }
}

class _Files extends DownloadedFiles {
  _Files(this.clip);
  final File clip;
  final lookups = <String>[];

  @override
  Map<String, File?> build() => const {};

  @override
  Future<File?> resolveFileForTrackingUrl(
    String trackingUrl, {
    required MultimediaItem item,
    Episode? episode,
  }) async {
    lookups.add(trackingUrl);
    return clip;
  }

  @override
  Future<File?> resolveFile(
    MultimediaItem item, {
    Episode? episode,
    String? logicalId,
  }) async => clip;

  @override
  Future<void> checkFile(MultimediaItem item, {Episode? episode}) async {}
}

class _Downloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => const [];
}

class _History extends WatchHistory {
  @override
  List<HistoryItem> build() => const [];

  @override
  Future<void> recordOpened(
    MultimediaItem item, {
    String? lastEpisodeUrl,
    int? season,
    int? episode,
    String? episodeTitle,
    String? episodeServerName,
    String? episodeServerNumber,
    String? episodePosterUrl,
  }) async {}
}

class _Storage extends MemoryStorageService {
  @override
  List<Map<String, dynamic>> getWatchHistory() => const [];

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

  @override
  ({int position, int duration}) getEpisodeTimeline(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => (position: 0, duration: 0);
}

class _Settings extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings();
}

// Real PlayerScreen owns the engine, route, chrome and teardown. Replace only
// discovery/history with an inert controller so the saved fixture cannot make
// a provider request or write through to an account.
class _Playback extends PlayerController {
  late mk.Player engine;
  late MultimediaItem openedItem;
  String? openedPath;
  String? tracking;
  bool retiring = false;
  bool? retainedThroughExit;

  @override
  PlayerState build() => const PlayerState(uiPhase: PlaybackUiPhase.idle());

  @override
  Future<void> init({
    required mk.Player player,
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
    engine = player;
    openedItem = item;
    openedPath = videoUrl;
    tracking = progressUrl;
    // The test's native bridge provides a texture ID and presented dimensions.
    // The actual route can retain this presentation without a native renderer.
    videoViewController!.setAutoPlay(false);
    videoViewController.open(videoUrl);
    state = state.copyWith(
      episodes: [_episode],
      activeEpisodeUrl: episode?.url,
      useExoPlayer: true,
    );
  }

  @override
  mk.Player get player => engine;
  @override
  Episode get currentEpisode => _episode;
  @override
  MultimediaItem? get multimediaItem => openedPath == null ? null : openedItem;
  @override
  bool get hasInitializedPlayer => openedPath != null;
  @override
  bool get hasConfirmedPlaybackFrame => openedPath != null;
  @override
  bool get isDisposed => retiring;
  @override
  Future<double> getVolumeLevel() async => .25;

  @override
  void disposeController({
    mk.Player? player,
    Future<void>? retainPresentationUntil,
  }) {
    if (retiring) return;
    retiring = true;
    retainedThroughExit = retainPresentationUntil != null;
  }
}

class _Journey {
  _Journey(this.t, this.window, {this.movie = false});

  final WidgetTester t;
  final _Window window;
  final bool movie;
  final playback = _Playback();
  late final _Files files;
  late final GoRouter router;
  late final Element card;
  late final Rect origin;
  late final ModalRoute<void> route;

  Future<void> open(String library) async {
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    windowManager.debugBindWindow(window);
    addTearDown(() => windowManager.debugBindWindow(null));
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final nativeTest = mk.NativePlayer.test;
    mk.NativePlayer.test = true;
    addTearDown(() => mk.NativePlayer.test = nativeTest);
    mk.MediaKit.ensureInitialized(libmpv: library);

    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_video, (call) async {
      return call.method == 'create' ? {'id': 73} : null;
    });
    messenger.setMockMethodCallHandler(_videoEvents, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(_video, null));
    addTearDown(() => messenger.setMockMethodCallHandler(_videoEvents, null));
    const wakelock =
        'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
    messenger.setMockMessageHandler(
      wakelock,
      (_) async => const StandardMessageCodec().encodeMessage([null]),
    );
    addTearDown(() => messenger.setMockMessageHandler(wakelock, null));
    for (final name in const [
      'com.yosemiteyss.flutter_volume_controller/method',
      'com.yosemiteyss.flutter_volume_controller/event',
    ]) {
      final channel = MethodChannel(name);
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    // Same headless texture notification as the real player keyboard tests.
    const texture = MethodChannel('com.alexmercerind/media_kit_video');
    messenger.setMockMethodCallHandler(texture, (call) async {
      if (call.method == 'VideoOutputManager.Create') {
        final args = call.arguments as Map<dynamic, dynamic>;
        await messenger.handlePlatformMessage(
          texture.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('VideoOutput.Resize', {
              'handle': int.parse(args['handle'] as String),
              'id': 112,
              'rect': {'left': 0, 'top': 0, 'width': 320, 'height': 180},
            }),
          ),
          (_) {},
        );
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(texture, null));
    await t.runAsync(() async {
      await loadArabicSurfaceFonts();
      if (Platform.environment['ANIMEWITCHER_TEST_SHOTS'] == null) return;
      await (FontLoader('packages/lucide_icons_flutter/Lucide200')..addFont(
            rootBundle.load(
              'packages/lucide_icons_flutter/assets/build_font/LucideVariable-w200.ttf',
            ),
          ))
          .load();
    });
    final clip = (await t.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('aw-window-owner-');
      addTearDown(() => dir.delete(recursive: true));
      return File('${dir.path}/clip.y4m').writeAsBytes([
        ...ascii.encode('YUV4MPEG2 W4 H4 F2:1 Ip A1:1 C420jpeg\n'),
        for (var i = 0; i < 10; i++) ...[
          ...ascii.encode('FRAME\n'),
          ...List.filled(16, 48 + i * 8),
          ...List.filled(8, 128),
        ],
      ]);
    }))!;
    files = _Files(clip);
    final bookmark = HistoryItem(
      item: MultimediaItem(
        title: 'مدينة النجوم',
        url: 'fixture:show',
        posterUrl: '',
        contentType: movie
            ? MultimediaContentType.movie
            : MultimediaContentType.anime,
        episodes: movie ? null : [_episode],
      ),
      position: 1000,
      duration: 5000,
      episode: 2,
      season: 1,
      timestamp: 1,
      lastEpisodeUrl: _episode.url,
    );
    router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => Scaffold(
            body: Center(
              child: ContinueWatchingCard(key: _entry, historyItem: bookmark),
            ),
          ),
        ),
        GoRoute(
          path: '/player',
          pageBuilder: (context, state) =>
              PlayerRoute($extra: state.extra! as PlayerRouteExtra)
                  .buildPage(context, state),
        ),
        GoRoute(
          path: '/other',
          builder: (_, _) => const Scaffold(body: Text('صفحة أخرى')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          playerControllerProvider.overrideWith(() => playback),
          playerSettingsProvider.overrideWith(_Settings.new),
          deviceProfileProvider.overrideWithValue(
            const AsyncData(DeviceProfile()),
          ),
          storageServiceProvider.overrideWithValue(_Storage()),
          downloadedFilesProvider.overrideWith(() => files),
          downloadsProvider.overrideWith(_Downloads.new),
          watchHistoryProvider.overrideWith(_History.new),
        ],
        child: RepaintBoundary(
          key: _capture,
          child: MaterialApp.router(
            debugShowCheckedModeBanner: false,
            routerConfig: router,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('ar'),
            theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final launch = find.byKey(_entry);
    card = t.element(launch);
    origin = t.getRect(launch);
    await t.tap(launch);
    await t.pump();
    await t.pump(const Duration(milliseconds: 540));
    final player = find.byType(PlayerScreen);
    expect(player, findsOneWidget);
    expect(playback.openedPath, clip.uri.toString());
    expect(playback.tracking, _episode.url);
    expect(files.lookups, [_episode.url]);
    route = ModalRoute.of<void>(t.element(player))!;
    expect(CardFlight.isFlightRoute(route), isTrue);
    expect(route.isCurrent, isTrue);
    if (movie) {
      expect(find.byType(EpisodeWatchPage), findsNothing);
    } else {
      expect(expanded, isFalse);
    }
    for (final event in <Map<String, Object>>[
      {
        'event': 'mediaInfo',
        'source': clip.uri.toString(),
        'duration': 5000,
        'audioTracks': <Object, Object>{},
        'subtitleTracks': <Object, Object>{},
      },
      {'event': 'videoSize', 'width': 320.0, 'height': 180.0},
    ]) {
      final reply = Completer<void>();
      await messenger.handlePlatformMessage(
        _videoEvents.name,
        const StandardMethodCodec().encodeSuccessEnvelope(event),
        (_) => reply.complete(),
      );
      await reply.future;
      await t.pump();
    }
    await t.pump(const Duration(milliseconds: 340));
    expect(find.byType(Texture), findsWidgets);
    expect(t.takeException(), isNull);
  }

  bool get expanded =>
      t.widget<EpisodeWatchPage>(find.byType(EpisodeWatchPage)).expanded;
  Finder get back => find
      .descendant(
        of: find.byType(PlayerScreen),
        matching: find.byType(AppBackButton),
      )
      .hitTestable();

  Future<void> showChrome() async {
    if (back.evaluate().isNotEmpty) return;
    await t.tapAt(t.getCenter(find.byType(AnimeWitcherPlayerControls)));
    await t.pump(const Duration(milliseconds: 340));
  }

  Future<void> pressBack() async {
    await showChrome();
    expect(back, findsOneWidget);
    await t.tap(back);
    await t.pump();
    await t.pump(const Duration(milliseconds: 150));
  }

  Future<void> close() async {
    await t.pump(const Duration(seconds: 2));
    await t.pump(const Duration(milliseconds: 540));
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump(const Duration(seconds: 6));
  }
}

void main() {
  final library = Platform.environment[_libraryEnv];
  final unavailable = !Platform.isLinux || library == null;
  testWidgets(
    'desktop Back preserves the already-fullscreen app window before CardFlight',
    skip: unavailable,
    (t) async {
      final j = _Journey(t, _Window(true));
      try {
        await j.open(library!);
        expect(j.window.writes, isEmpty);
        await j.pressBack();
        expect(j.playback.retainedThroughExit, isTrue);
        final reversing = j.route.animation?.status == AnimationStatus.reverse;
        final writes = List.of(j.window.writes);
        final keptFullscreen = j.window.fullscreen;
        await t.pump(const Duration(milliseconds: 500));
        await captureArabicSurface(
          t,
          _capture,
          'desktop-back-keeps-app-fullscreen',
        );
        final alreadyBack = find
            .byKey(_entry)
            .hitTestable()
            .evaluate()
            .isNotEmpty;
        debugPrint(
          'C27 borrowed window: reversing=$reversing, writes=$writes, '
          'fullscreen=$keptFullscreen, Back visible in 650ms=$alreadyBack',
        );
        expect(writes, isEmpty);
        expect(j.window.reads, 0);
        expect(keptFullscreen, isTrue);
        expect(reversing, isTrue);
        expect(alreadyBack, isTrue);
        expect(t.element(find.byKey(_entry)), same(j.card));
        expect(t.getRect(find.byKey(_entry)), j.origin);
      } finally {
        await j.close();
      }
    },
  );

  testWidgets(
    'app fullscreen changed while the episode is open still belongs to the shell',
    skip: unavailable,
    (t) async {
      final j = _Journey(t, _Window(false));
      try {
        await j.open(library!);
        // The global app action is independent of the Episode fullscreen button.
        j.window.fullscreen = true;
        await j.pressBack();
        expect(j.route.animation?.status, AnimationStatus.reverse);
        expect(j.window.writes, isEmpty);
        expect(j.window.fullscreen, isTrue);
      } finally {
        await j.close();
      }
    },
  );

  testWidgets(
    'expanding and minimizing the player does not exit inherited app fullscreen',
    skip: unavailable,
    (t) async {
      final j = _Journey(t, _Window(true));
      try {
        await j.open(library!);
        await j.showChrome();
        final button = find.byKey(_fullscreen).hitTestable();
        expect(button, findsOneWidget);
        await t.tap(button);
        await t.pump();
        await t.pump(const Duration(milliseconds: 350));
        expect(j.expanded, isTrue);
        await t.tap(button);
        await t.pump();
        await t.pump(const Duration(milliseconds: 350));
        expect(j.expanded, isFalse);
        await j.pressBack();
        expect(j.route.animation?.status, AnimationStatus.reverse);
        expect(j.window.writes, isEmpty);
        expect(j.window.fullscreen, isTrue);
      } finally {
        await j.close();
      }
    },
  );

  for (final collapseQueued in [false, true]) {
    testWidgets(
      'desktop Back restores player-owned fullscreen (queued minimize: $collapseQueued)',
      skip: unavailable,
      (t) async {
        final j = _Journey(t, _Window(false));
        try {
          await j.open(library!);
          await j.showChrome();
          final button = find.byKey(_fullscreen).hitTestable();
          expect(button, findsOneWidget);
          await t.tap(button);
          await t.pump();
          await t.pump(const Duration(milliseconds: 350));
          expect(j.expanded, isTrue);
          expect(j.window.writes, [true]);
          if (collapseQueued) {
            // Dispatch the same real UI callbacks in one event turn so the
            // queued minimize has not reached the native window yet.
            final back = t.widget<AppBackButton>(j.back).onPressed!;
            t.widget<PlayerIconButton>(button).onPressed!();
            back();
            await t.pump();
            await t.pump(const Duration(milliseconds: 150));
          } else {
            await j.pressBack();
          }
          expect(j.window.writes, [true, false]);
          expect(j.window.fullscreen, isFalse);
          expect(
            j.route.isCurrent,
            isTrue,
            reason: 'Owned resize still settles',
          );
          await t.pump(const Duration(milliseconds: 849));
          expect(j.route.isCurrent, isTrue);
          await t.pump(const Duration(milliseconds: 2));
          await t.pump();
          expect(j.route.animation?.status, AnimationStatus.reverse);
          await t.pump(const Duration(milliseconds: 500));
          expect(t.element(find.byKey(_entry)), same(j.card));
          expect(j.window.writes, [true, false]);
        } finally {
          await j.close();
        }
      },
    );
  }

  testWidgets(
    'direct route replacement does not unset unrelated app fullscreen',
    skip: unavailable,
    (t) async {
      final j = _Journey(t, _Window(true));
      try {
        await j.open(library!);
        j.router.go('/other');
        await t.pump();
        await t.pump(const Duration(milliseconds: 540));
        expect(find.text('صفحة أخرى').hitTestable(), findsOneWidget);
        expect(find.byType(PlayerScreen), findsNothing);
        expect(j.window.writes, isEmpty);
        expect(j.window.fullscreen, isTrue);
      } finally {
        await j.close();
      }
    },
  );

  testWidgets(
    'standalone movie Back keeps its existing desktop fullscreen teardown',
    skip: unavailable,
    (t) async {
      final j = _Journey(t, _Window(true), movie: true);
      try {
        await j.open(library!);
        await j.pressBack();
        // The standalone player does not borrow an Episode presentation; its
        // optional native stop can consume the pre-existing two-second bound.
        await t.pump(const Duration(seconds: 2));
        await t.pump();
        expect(j.window.writes, [false]);
        expect(j.window.fullscreen, isFalse);
        await t.pump(const Duration(seconds: 1));
        await t.pump(const Duration(milliseconds: 540));
        expect(find.byKey(_entry).hitTestable(), findsOneWidget);
      } finally {
        await j.close();
      }
    },
  );
}
