import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart'
    show episodeSelectionKey;
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_card.dart';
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
const _locator = ValueKey('watch-episode-jump-to-current');
const _catalogueKey = PageStorageKey('watch-episode-catalog');
const _sort = ValueKey('watch-episode-sort-toggle');
const _stage = ValueKey('episode-live-frame');
final _episode = Episode(
  name: 'وصول القطار',
  url: 'fixture:episode-2',
  season: 1,
  episode: 2,
);

final _late = Episode(
  name: 'جسر المدينة',
  aniZipEnglishTitle: 'The City Bridge',
  url: 'fixture:episode-96',
  season: 2,
  episode: 96,
  dubStatus: DubStatus.dubbed,
);
final _earlierAlias = Episode(
  name: 'فصل آخر',
  aniZipEnglishTitle: 'Earlier Season',
  url: _late.url,
  season: 1,
  episode: 3,
);
final _editionAlias = _late.copyWith(
  name: 'نسخة ثانية',
  aniZipEnglishTitle: 'Other Edition',
  dubStatus: DubStatus.subbed,
);
final _catalogue = [
  for (var n = 1; n <= 120; n++)
    if (n == 96) ...[
      _editionAlias,
      _late,
    ] else if (n == 3)
      _earlierAlias
    else
      Episode(
        name: 'الرحلة $n',
        aniZipEnglishTitle: 'Journey $n',
        url: 'fixture:episode-$n',
        season: n <= 60 ? 1 : 2,
        episode: n,
      ),
];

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
  final resolves = <Episode?>[];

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
  }) async {
    resolves.add(episode);
    return clip;
  }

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
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      settings[key] is T ? settings[key] as T : defaultValue;

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async {
    settings[key] = value;
  }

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
  _Playback({this.holdCatalogue = false});

  final bool holdCatalogue;
  int initCount = 0;
  Episode? _current;
  late mk.Player engine;
  late MultimediaItem openedItem;
  String? openedPath;
  String? tracking;
  bool retiring = false;
  bool? retainedThroughExit;
  bool observeViewport = false;
  int viewportUpdates = 0;

  @override
  PlayerState build() => const PlayerState(uiPhase: PlaybackUiPhase.idle());

  @override
  Future<void> init({
    required mk.Player? player,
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
    initCount++;
    _current = episode;
    engine = player!;
    openedItem = item;
    openedPath = videoUrl;
    tracking = progressUrl;
    // The test's native bridge provides a texture ID and presented dimensions.
    // The actual route can retain this presentation without a native renderer.
    videoViewController!.setAutoPlay(false);
    videoViewController.open(videoUrl);
    state = state.copyWith(
      episodes: holdCatalogue ? const [] : [episode ?? _episode],
      isEpisodeCatalogLoading: holdCatalogue,
      activeEpisodeUrl: episode?.url,
      useExoPlayer: true,
    );
  }

  void publishCatalogue(List<Episode> catalogue) {
    state = state.copyWith(episodes: catalogue, isEpisodeCatalogLoading: false);
  }

  @override
  mk.Player get player => engine;
  @override
  Episode get currentEpisode => _current ?? _episode;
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
  bool get observesAnime4kViewport => observeViewport;
  @override
  void upscalingViewportChanged(mk.Player owner) => viewportUpdates++;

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
  _Journey(
    this.t,
    this.window, {
    this.movie = false,
    this.locale = const Locale('ar'),
    this.longCatalogue = false,
    this.viewport = const Size(1280, 800),
  }) : playback = _Playback(holdCatalogue: longCatalogue);

  final WidgetTester t;
  final _Window window;
  final bool movie;
  final Locale locale;
  final bool longCatalogue;
  final Size viewport;
  final _Playback playback;
  Episode get startingEpisode => longCatalogue ? _late : _episode;
  late final _Files files;
  late final GoRouter router;
  late final Element card;
  late final Rect origin;
  late final ModalRoute<void> route;

  Future<void> open(String library) async {
    t.view.physicalSize = viewport;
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
        syncData: const {'englishTitle': 'City of Stars'},
        url: 'fixture:show',
        posterUrl: '',
        contentType: movie
            ? MultimediaContentType.movie
            : MultimediaContentType.anime,
        episodes: movie ? null : [startingEpisode],
      ),
      position: 1000,
      duration: 5000,
      episode: startingEpisode.episode,
      season: startingEpisode.season,
      timestamp: 1,
      lastEpisodeUrl: startingEpisode.url,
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
            locale: locale,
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
    expect(playback.tracking, startingEpisode.url);
    expect(files.lookups, [startingEpisode.url]);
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

bool _ownsPrimaryFocus(WidgetTester t, Finder finder) {
  final target = t.element(finder);
  final context = FocusManager.instance.primaryFocus?.context;
  var matches = identical(context, target);
  context?.visitAncestorElements((element) {
    if (identical(element, target)) matches = true;
    return !matches;
  });
  return matches;
}

void main() {
  final library = Platform.environment[_libraryEnv];
  final unavailable = !Platform.isLinux || library == null;

  testWidgets(
    'player viewport skips disabled enhancements and coalesces resize work',
    skip: unavailable,
    (t) async {
      final j = _Journey(t, _Window(false), movie: true);
      try {
        await j.open(library!);
        final before = j.playback.viewportUpdates;
        t.view.physicalSize = const Size(1240, 780);
        await t.pump();
        expect(j.playback.viewportUpdates, before);

        j.playback.observeViewport = true;
        t.view.physicalSize = const Size(1200, 760);
        t.view.physicalSize = const Size(1160, 740);
        await t.pump();
        // Both metrics and the resulting layout changes use the same
        // post-layout callback for the renderer's current geometry.
        expect(j.playback.viewportUpdates, before + 1);

        t.view.physicalSize = const Size(1120, 720);
        j.playback.observeViewport = false;
        await t.pump();
        expect(j.playback.viewportUpdates, before + 1);
        expect(t.takeException(), isNull);
      } finally {
        await j.close();
      }
    },
  );

  for (final language in ['ar', 'en']) {
    testWidgets(
      'desktop Continue Watching can locate its late current episode ($language)',
      skip: unavailable,
      (t) async {
        final j = _Journey(
          t,
          _Window(false),
          locale: Locale(language),
          longCatalogue: true,
        );
        final current = find.byKey(ValueKey(episodeSelectionKey(_late)));
        final earlier = find.byKey(
          ValueKey(episodeSelectionKey(_earlierAlias)),
        );
        final edition = find.byKey(
          ValueKey(episodeSelectionKey(_editionAlias)),
        );
        final catalogue = find.byKey(_catalogueKey);
        final locator = find.byKey(_locator).hitTestable();
        final sort = find.byKey(_sort).hitTestable();
        final stage = find.byKey(_stage);
        final suffix = 'desktop-current-episode-$language';
        Finder rowFor(int n) => find.byWidgetPredicate(
          (w) => w is EpisodeCard && w.episode.episode == n,
        );
        ScrollPosition scroll() => t
            .state<ScrollableState>(
              find.descendant(of: catalogue, matching: find.byType(Scrollable)),
            )
            .position;
        try {
          await j.open(library!);
          expect(j.playback.currentEpisode.dubStatus, DubStatus.dubbed);
          expect(
            find.byKey(const ValueKey('watch-episode-loading-rows')),
            findsOneWidget,
          );
          expect(locator, findsNothing);
          await j.showChrome();
          final video = t.element(stage);
          final videoRect = t.getRect(stage);
          final catalogueElement = t.element(catalogue);
          final nativePath = j.playback.openedPath;
          j.playback.publishCatalogue(_catalogue);
          await t.pump();
          await t.pump(const Duration(milliseconds: 220));
          expect(j.route.isCurrent, isTrue);
          expect(t.element(catalogue), same(catalogueElement));
          expect(t.element(stage), same(video));
          expect(t.getRect(stage), videoRect);
          expect(t.getRect(catalogue).left, greaterThan(videoRect.right));
          expect(sort, findsOneWidget);
          expect(rowFor(1).hitTestable(), findsOneWidget);
          expect(earlier.hitTestable(), findsOneWidget);
          expect(t.widget<EpisodeCard>(earlier).isCurrent, isFalse);
          expect(current, findsNothing);
          expect(edition, findsNothing);
          final beforeRows = find.byType(EpisodeCard).evaluate().length;
          expect(beforeRows, inInclusiveRange(3, 18));
          await captureArabicSurface(t, _capture, '$suffix-browse');
          debugPrint(
            'C30 $language: live E96, $beforeRows lazy rows, '
            'current in viewport=${current.hitTestable().evaluate().isNotEmpty}, '
            'locator=${locator.evaluate().isNotEmpty}',
          );

          expect(
            locator,
            findsOneWidget,
            reason: 'The existing Sort header cannot reveal the current distant row',
          );
          expect(
            t.widget<IconButton>(locator).tooltip,
            language == 'en'
                ? 'Jump to current episode'
                : 'انتقل إلى الحلقة الحالية',
          );
          expect(t.getSize(locator).width, greaterThanOrEqualTo(44));
          expect(t.getSize(locator).height, greaterThanOrEqualTo(44));
          expect(
            t.getCenter(locator).dx,
            language == 'en'
                ? lessThan(t.getCenter(sort).dx)
                : greaterThan(t.getCenter(sort).dx),
          );
          if (language == 'en') {
            for (var i = 0; i < 36 && !_ownsPrimaryFocus(t, locator); i++) {
              await t.sendKeyEvent(LogicalKeyboardKey.tab);
              await t.pump();
            }
            expect(_ownsPrimaryFocus(t, locator), isTrue);
            await t.sendKeyEvent(LogicalKeyboardKey.enter);
          } else {
            await t.tap(locator);
          }
          await t.pump();
          await t.pump(const Duration(milliseconds: 220));
          expect(current.hitTestable(), findsOneWidget);
          expect(t.widget<EpisodeCard>(current).isCurrent, isTrue);
          if (language == 'en') expect(_ownsPrimaryFocus(t, locator), isTrue);
          expect(earlier.hitTestable(), findsNothing);
          if (edition.evaluate().isNotEmpty) {
            expect(t.widget<EpisodeCard>(edition).isCurrent, isFalse);
          }
          expect(locator, findsOneWidget);
          expect(sort, findsOneWidget);
          expect(
            t.getRect(current).top,
            greaterThanOrEqualTo(t.getRect(locator).bottom),
          );
          expect(t.element(catalogue), same(catalogueElement));
          expect(t.element(stage), same(video));
          expect(t.getRect(stage), videoRect);
          expect(j.playback.openedPath, nativePath);
          expect(j.playback.initCount, 1);
          expect(j.files.lookups, [_late.url]);
          expect(j.files.resolves, isEmpty);
          expect(
            find.byType(EpisodeCard).evaluate().length,
            inInclusiveRange(3, 20),
          );
          await captureArabicSurface(t, _capture, '$suffix-located');

          // A real drag away from the active item should not snap back to it.
          final locatedPosition = scroll().pixels;
          await t.drag(catalogue, const Offset(0, -436));
          await t.pumpAndSettle();
          expect(scroll().pixels, greaterThan(locatedPosition));
          expect(current.hitTestable(), findsNothing);
          expect(locator, findsOneWidget);
          expect(sort, findsOneWidget);
          await t.tap(sort);
          await t.pumpAndSettle();
          expect(current.hitTestable(), findsNothing);
          await t.tap(locator);
          await t.pumpAndSettle();
          expect(current.hitTestable(), findsOneWidget);
          expect(t.widget<EpisodeCard>(current).isCurrent, isTrue);
          expect(
            t.getRect(rowFor(95)).top,
            greaterThan(t.getRect(current).top),
          );
          // The other side of the centered list is still browsable, and a
          // nonzero position there survives the fullscreen round trip.
          await t.timedDrag(
            catalogue,
            const Offset(0, 62),
            const Duration(milliseconds: 520),
          );
          await t.pumpAndSettle();
          final beforeFullscreen = scroll().pixels;
          expect(beforeFullscreen, lessThan(0));
          expect(current.hitTestable(), findsOneWidget);
          await j.showChrome();
          await t.tap(find.byKey(_fullscreen).hitTestable());
          await t.pump();
          await t.pump(const Duration(milliseconds: 370));
          expect(j.expanded, isTrue);
          expect(locator, findsNothing);
          await t.tap(find.byKey(_fullscreen).hitTestable());
          await t.pump();
          await t.pump(const Duration(milliseconds: 370));
          expect(j.expanded, isFalse);
          expect(scroll().pixels, closeTo(beforeFullscreen, .01));
          expect(current.hitTestable(), findsOneWidget);
          expect(locator, findsOneWidget);
          expect(t.element(stage), same(video));
          expect(t.getRect(stage), videoRect);
          expect(j.files.lookups, [_late.url]);
          expect(j.files.resolves, isEmpty);
          expect(j.route.isCurrent, isTrue);

          await j.pressBack();
          await t.pump(const Duration(milliseconds: 1300));
          expect(find.byKey(_entry).hitTestable(), findsOneWidget);
          expect(t.element(find.byKey(_entry)), same(j.card));
          expect(t.getRect(find.byKey(_entry)), j.origin);
          expect(t.takeException(), isNull);
        } finally {
          await j.close();
        }
      },
    );
  }

  testWidgets(
    'compact Episode catalogue does not get the desktop locator',
    skip: unavailable,
    (t) async {
      final j = _Journey(
        t,
        _Window(false),
        longCatalogue: true,
        viewport: const Size(428, 800),
      );
      try {
        await j.open(library!);
        j.playback.publishCatalogue(_catalogue);
        await t.pumpAndSettle();
        expect(find.byKey(_locator), findsNothing);
        expect(find.byKey(_sort).hitTestable(), findsOneWidget);
        expect(find.byKey(ValueKey(episodeSelectionKey(_late))), findsNothing);
        expect(j.files.lookups, [_late.url]);
        expect(t.takeException(), isNull);
      } finally {
        await j.close();
      }
    },
  );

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
