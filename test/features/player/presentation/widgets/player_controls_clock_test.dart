import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/widgets/m3_toast_overlay.dart';
import 'package:animewitcher/features/details/presentation/playback_launcher.dart';
import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/data/adaptive_line_source.dart';
import 'package:animewitcher/features/player/presentation/episode_navigation.dart';
import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/player_gesture_handler.dart';
import 'package:animewitcher/features/player/presentation/player_platform_service.dart';
import 'package:animewitcher/features/player/presentation/widgets/animewitcher_player_controls.dart';
import 'package:animewitcher/features/player/presentation/widgets/hotstar_player_style.dart';
import 'package:animewitcher/features/player/presentation/widgets/next_episode_overlay.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_control_components.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_metadata_scrim.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_settings_panel.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_stream_widgets.dart';
import 'package:animewitcher/features/player/presentation/widgets/skip_segment_overlay.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/skip/data/skip_service.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/l10n/generated/app_localizations_ar.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/custom_widgets.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show ValueListenable, debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons_200.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:video_view/video_view.dart' as vv;

part 'player_controls_touch_cases.dart';
part 'player_controls_loading_cases.dart';
part 'player_episode_handoff_cases.dart';
part 'player_episode_identity_cases.dart';
part 'player_backend_handoff_cases.dart';
part 'player_enhancement_write_cases.dart';
part 'player_paused_metadata_cases.dart';
part 'player_speed_entry_cases.dart';
part 'player_chrome_accessibility_cases.dart';
part 'player_relative_button_readout_cases.dart';

class _Settings extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings();

  void change({
    double? subtitleSize,
    String? preferredPlayer,
    bool? showPlaybackSpeed,
    bool? showAnime4kButton,
    int? seekDuration,
  }) {
    state = AsyncData(
      state.requireValue.copyWith(
        subtitleSize: subtitleSize,
        preferredPlayer: preferredPlayer,
        showPlaybackSpeed: showPlaybackSpeed,
        showAnime4kButton: showAnime4kButton,
        seekDuration: seekDuration,
      ),
    );
  }

  @override
  Future<void> setAnime4kEnabled(bool value) async {
    state = AsyncData(state.requireValue.copyWith(anime4kEnabled: value));
  }

  @override
  Future<void> setAdaptiveLines(AdaptiveLines value) async {
    state = AsyncData(state.requireValue.copyWith(adaptiveLines: value));
  }

  @override
  Future<void> setAnime4kMode(Anime4kMode mode) async {
    state = AsyncData(state.requireValue.copyWith(anime4kMode: mode));
  }

  @override
  Future<void> setShowRemainingTime(bool value) async {
    state = AsyncData(state.requireValue.copyWith(showRemainingTime: value));
  }
}

class _Controller extends PlayerController {
  _Controller({
    this.segments = const [],
    this.initialVideoView = false,
    this.performSeek,
    this.multimediaItem,
    this.currentEpisode,
  });

  @override
  MultimediaItem? multimediaItem;

  @override
  Episode? currentEpisode;

  @override
  String? get currentEpisodeUrl => currentEpisode?.url;

  @override
  bool get isSeries =>
      multimediaItem?.contentType == MultimediaContentType.anime;

  void changeEpisode(Episode episode) {
    currentEpisode = episode;
    state = state.copyWith(activeEpisodeUrl: episode.url);
  }

  final List<SkipSegment> segments;
  final bool initialVideoView;
  final Future<void> Function(Duration)? performSeek;
  final seeks = <Duration>[];
  final speedWrites = <(double, bool)>[];

  void phase(PlaybackUiPhase value) {
    state = state.copyWith(uiPhase: value);
  }

  @override
  Future<void> setPlaybackSpeed(double rate, {bool persist = false}) async {
    speedWrites.add((rate, persist));
    state = state.copyWith(playbackSpeed: rate);
  }

  @override
  PlayerState build() => PlayerState(
    skipSegments: segments,
    useExoPlayer: initialVideoView,
    isSeekable: initialVideoView,
    uiPhase: const PlaybackUiPhase(kind: PlaybackUiPhaseKind.idle),
  );

  void publishSegments(List<SkipSegment> segments) {
    state = state.copyWith(skipSegments: segments);
  }

  void publishSource(StreamResult source) {
    state = state.copyWith(currentStream: source, streams: [source]);
  }

  void publishNextEpisode(bool visible, int number) {
    state = state.copyWith(
      showNextEpisodeOverlay: visible,
      nextEpisodeTitle: 'Upcoming chapter $number',
      nextEpisodeNumber: number,
      nextEpisodeRuntime: 1400 + number,
    );
  }

  void publishTitle(String title) => state = state.copyWith(playerTitle: title);

  void publishSubtitleInventory(List<SubtitleFile> subtitles) {
    state = state.copyWith(externalSubtitles: subtitles);
  }

  void publishSeekability(bool value) => state = state.copyWith(isSeekable: value);

  void useVideoView(bool value) {
    state = state.copyWith(useExoPlayer: value, isSeekable: value);
  }

  @override
  Future<double> getVolumeLevel() async => 0.25;

  @override
  Future<void> seekTo(Duration position, {bool fast = false}) async {
    seeks.add(position);
    await performSeek?.call(position);
  }
}

final _sampleEpisodes = [
  for (var n = 1; n <= 6; n++)
    Episode(
      url: 'local:nav:$n',
      name: 'Journey $n',
      serverName: 'Journey $n',
      episode: n,
      season: 1,
      isFiller: n == 4,
    ),
];

class _NavigationController extends _Controller {
  _NavigationController()
      : super(
          multimediaItem: MultimediaItem(
            title: 'Source choice journey',
            url: 'offline:choice-fixture',
            posterUrl: '',
            contentType: MultimediaContentType.anime,
            episodes: _sampleEpisodes,
          ),
          currentEpisode: _sampleEpisodes[2],
        );

  final opened = <(String, String?)>[];
  int get _index => _sampleEpisodes.indexOf(currentEpisode!);

  @override
  bool get hasEpisodePicker => false;

  @override
  Episode? get previousEpisode => _index > 0 ? _sampleEpisodes[_index - 1] : null;

  @override
  Episode? get nextEpisode =>
      _index < _sampleEpisodes.length - 1 ? _sampleEpisodes[_index + 1] : null;

  @override
  Episode? get nextStoryEpisodeOrNull =>
      _sampleEpisodes.skip(_index + 1).firstWhere((episode) => !episode.isFiller);

  void renewSource() =>
      state = state.copyWith(sourceSessionId: state.sourceSessionId + 1);

  @override
  Future<void> loadEpisode(Episode ep, {StreamResult? selectedSource}) async {
    opened.add((ep.url, selectedSource?.url));
  }

  @override
  Future<void> playNextEpisode({StreamResult? selectedSource}) async {
    final episode = nextEpisode!;
    opened.add((episode.url, selectedSource?.url));
  }
}

class _ChoiceLauncher extends PlaybackLauncher {
  _ChoiceLauncher(Ref ref) : super(ref);

  final episodes = <String>[];
  final returns = <Completer<StreamResult?>>[];

  @override
  Future<StreamResult?> chooseSourceForItem(
    BuildContext context,
    MultimediaItem item,
    String episodeDataUrl, {
    Episode? episode,
  }) {
    episodes.add(episodeDataUrl);
    final completion = Completer<StreamResult?>();
    returns.add(completion);
    return completion.future;
  }
}

// Count a delivery to each subscriber, not just each backend event.
class _CountedDurationStream extends StreamView<Duration> {
  _CountedDurationStream(super.stream);

  int deliveries = 0;

  @override
  StreamSubscription<Duration> listen(
    void Function(Duration)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => super.listen(
    (value) {
      deliveries++;
      onData?.call(value);
    },
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
}

class _FixtureMediaKit extends mk.PlatformPlayer {
  _FixtureMediaKit() : super(configuration: const mk.PlayerConfiguration()) {
    state = state.copyWith(
      playing: true,
      duration: const Duration(seconds: 18),
      buffer: const Duration(seconds: 5),
    );

    final streams = stream;
    positionEvents = _CountedDurationStream(streams.position);
    durationEvents = _CountedDurationStream(streams.duration);
    bufferEvents = _CountedDurationStream(streams.buffer);
    stream = mk.PlayerStream(
      streams.playlist,
      streams.playing,
      streams.completed,
      positionEvents,
      durationEvents,
      streams.volume,
      streams.rate,
      streams.pitch,
      streams.buffering,
      streams.bufferingPercentage,
      bufferEvents,
      streams.playlistMode,
      streams.shuffle,
      streams.audioParams,
      streams.videoParams,
      streams.audioBitrate,
      streams.audioDevice,
      streams.audioDevices,
      streams.track,
      streams.tracks,
      streams.width,
      streams.height,
      streams.subtitle,
      streams.log,
      streams.error,
    );
  }

  late final _CountedDurationStream positionEvents;
  late final _CountedDurationStream durationEvents;
  late final _CountedDurationStream bufferEvents;

  ({int position, int duration, int buffer}) get deliveries => (
    position: positionEvents.deliveries,
    duration: durationEvents.deliveries,
    buffer: bufferEvents.deliveries,
  );

  void failDuration() =>
      durationController.addError(StateError('Missing duration'));

  void setPlaying(bool playing) {
    state = state.copyWith(playing: playing);
    playingController.add(playing);
  }

  void tick(int ms, {int? durationMs, int? bufferMs}) {
    final position = Duration(milliseconds: ms);
    final duration = durationMs == null
        ? state.duration
        : Duration(milliseconds: durationMs);
    final buffer = bufferMs == null
        ? state.buffer
        : Duration(milliseconds: bufferMs);
    state = state.copyWith(
      position: position,
      duration: duration,
      buffer: buffer,
    );
    positionController.add(position);
    if (durationMs != null) durationController.add(duration);
    if (bufferMs != null) bufferController.add(buffer);
  }
}

class _ReadCountMediaKit extends _FixtureMediaKit {
  int? _reads;

  int get reads => _reads ?? 0;
  set reads(int value) => _reads = value;

  @override
  mk.PlayerState get state {
    _reads = reads + 1;
    return super.state;
  }

  @override
  set state(mk.PlayerState value) => super.state = value;

  // Native metadata callbacks consume the stored pair, not the event scalar.
  void reportDimensions(int width, int height, {required bool widthEvent}) {
    super.state = super.state.copyWith(width: width, height: height);
    if (widthEvent) {
      widthController.add(width);
    } else {
      heightController.add(height);
    }
  }
}

class _CountChromeTranslations extends AppLocalizationsAr {
  int fullscreenReads = 0;

  @override
  String get fullscreen {
    fullscreenReads++;
    return super.fullscreen;
  }
}

class _ChromeTranslationsDelegate extends LocalizationsDelegate<AppLocalizations> {
  const _ChromeTranslationsDelegate(this.translations);
  final AppLocalizations translations;

  @override
  bool isSupported(Locale locale) => locale.languageCode == 'ar';

  @override
  Future<AppLocalizations> load(Locale locale) async => translations;

  @override
  bool shouldReload(covariant _ChromeTranslationsDelegate old) =>
      !identical(old.translations, translations);
}

class _CountedSegments extends ListBase<SkipSegment> {
  _CountedSegments(this.rows);
  final List<SkipSegment> rows;
  int reads = 0;

  @override
  int get length => rows.length;

  @override
  set length(int _) => throw UnsupportedError('Segment snapshot');

  @override
  SkipSegment operator [](int index) {
    reads++;
    return rows[index];
  }

  @override
  void operator []=(int index, SkipSegment value) =>
      throw UnsupportedError('Segment snapshot');
}

class _ReadCountVideoProperty<T> extends vv.VideoControllerProperty<T> {
  _ReadCountVideoProperty(super.value);
  int reads = 0;

  @override
  T get value {
    reads++;
    return super.value;
  }
}

// This verifies the vendored controller's Dart listeners/handoff, not an
// Android ExoPlayer or Apple AVPlayer device.
class _FixtureVideoView extends vv.VideoController {
  _FixtureVideoView() : super.create();

  @override
  final _ReadCountVideoProperty<vv.VideoControllerMediaInfo?> mediaInfo =
      _ReadCountVideoProperty<vv.VideoControllerMediaInfo?>(null);

  @override
  final _ReadCountVideoProperty<Size> videoSize =
      _ReadCountVideoProperty<Size>(Size.zero);

  void setDimensions(Size size, int rotation) {
    // ignore: invalid_use_of_protected_member
    videoSize.value = size;
    // ignore: invalid_use_of_protected_member
    orientation.value = rotation;
  }

  void tick(int ms, {int? durationMs}) {
    if (durationMs != null) {
      // ignore: invalid_use_of_protected_member
      mediaInfo.value = vv.VideoControllerMediaInfo(
        durationMs,
        const {},
        const {},
        'local fixture',
      );
    }
    // ignore: invalid_use_of_protected_member
    position.value = ms;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _OrientationRecorder extends PlayerPlatformService {
  _OrientationRecorder() : super(nativePip: false);

  final sizes = <(int?, int?)>[];

  @override
  void updateOrientation(int? width, int? height) {
    sizes.add((width, height));
  }
}

void _mockVolume(WidgetTester tester) {
  final messenger = tester.binding.defaultBinaryMessenger;
  for (final channel in const [
    MethodChannel('com.yosemiteyss.flutter_volume_controller/method'),
    MethodChannel('com.yosemiteyss.flutter_volume_controller/event'),
  ]) {
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }
}

Future<void> _mount(
  WidgetTester tester,
  mk.Player player,
  _Controller controller, {
  vv.VideoController? videoView,
  GlobalKey? paintBoundaryKey,
  VoidCallback? onBack,
  ValueChanged<bool>? onVisibilityChanged,
  FocusNode? rootFocus,
  bool tv = false,
  PlayerPlatformService? platformService,
  LocalizationsDelegate<AppLocalizations>? translations,
  ValueNotifier<Color>? previewAccent,
  PlaybackLauncher Function(Ref)? routeLauncher,
  _Settings? settings,
  bool showFeedback = false,
}) async {
  _mockVolume(tester);
  final controls = PlayerLtr(
    child: AnimeWitcherPlayerControls(
      player: player,
      videoViewController: videoView,
      platformService: platformService ?? PlayerPlatformService(nativePip: false),
      title: 'Offline fixture',
      onBackPointer: onBack ?? () {},
      onVisibilityChanged: onVisibilityChanged,
      onRequestRootFocus: rootFocus?.requestFocus,
    ),
  );
  final surface = paintBoundaryKey == null
      ? controls
      : RepaintBoundary(key: paintBoundaryKey, child: controls);
  final themedSurface = previewAccent == null
      ? surface
      : ValueListenableBuilder<Color>(
          valueListenable: previewAccent,
          child: surface,
          builder: (context, accent, child) {
            final theme = Theme.of(context);
            return Theme(
              data: theme.copyWith(
                colorScheme: theme.colorScheme.copyWith(primary: accent),
              ),
              child: child!,
            );
          },
        );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        playerControllerProvider.overrideWith(() => controller),
        playerSettingsProvider.overrideWith(() => settings ?? _Settings()),
        if (routeLauncher != null)
          playbackLauncherProvider.overrideWith(routeLauncher),
        if (tv)
          deviceProfileProvider.overrideWithValue(
            const AsyncData(DeviceProfile(isTv: true)),
          )
        else if (showFeedback)
          deviceProfileProvider.overrideWithValue(
            const AsyncData(DeviceProfile()),
          ),
      ],
      child: MaterialApp(
        // These journeys exercise Arabic chrome and custom Arabic strings,
        // independently of the test runner's device locale.
        locale: const Locale('ar'),
        theme: ThemeData(splashFactory: InkRipple.splashFactory),
        localizationsDelegates: [
          ?translations,
          ...AppLocalizations.localizationsDelegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        builder: showFeedback
            ? (_, child) => M3ToastOverlay(child: child!)
            : null,
        home: Scaffold(
          body: rootFocus == null
              ? themedSurface
              : Focus(focusNode: rootFocus, child: themedSurface),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder get _seekBar =>
    find.byWidgetPredicate((w) => w.runtimeType.toString() == '_SeekBar');

Finder get _seekLayerSlots => find.descendant(
  of: _seekBar,
  matching: find.byWidgetPredicate(
    (w) =>
        w is ParentDataWidget &&
        w.child is Align &&
        (w.child as Align).child is AnimatedContainer,
  ),
);

Finder get _seekTrack => find.descendant(
  of: find.byType(PlayerProgressBar),
  matching: find.byWidgetPredicate(
    (w) => w is GestureDetector && w.onHorizontalDragUpdate != null,
  ),
);

// Two distinct points avoid classifying quick test taps as a double tap.
const _showPoint = Offset(198, 288);
const _hidePoint = Offset(612, 289);

Future<({int scheduled, int seekBuilds})> _clockWork(
  WidgetTester tester,
  void Function(int) tick,
  int samples,
) async {
  var scheduled = 0;
  var seekBuilds = 0;
  final previousHook = debugOnRebuildDirtyWidget;
  debugOnRebuildDirtyWidget = (element, builtOnce) {
    previousHook?.call(element, builtOnce);
    if (element.widget.runtimeType.toString() == '_SeekBar') seekBuilds++;
  };
  try {
    await tester.idle();
    expect(tester.binding.hasScheduledFrame, isFalse);
    for (var i = 0; i < samples; i++) {
      tick(i);
      // Flush the backend notification before the test pumps. This counts
      // automatic Flutter scheduling, not manually requested test frames.
      await tester.idle();
      if (tester.binding.hasScheduledFrame) scheduled++;
      await tester.pump(const Duration(milliseconds: 50));
    }
    return (scheduled: scheduled, seekBuilds: seekBuilds);
  } finally {
    debugOnRebuildDirtyWidget = previousHook;
  }
}

void main() {
  group('touch journey', _registerTouchJourneys);
  group('loading journey', _registerLoadingJourneys);
  group('loading journey / episode picker', _registerEpisodeHandoffs);
  group('backend journey', _registerBackendHandoffs);
  group('identity handoff', _registerIdentityHandoffs);
  group('enhancement writes', _registerEnhancementWrites);
  group('pause ownership', _registerPauseOwnership);
  group('rate entry', _registerSpeedEntries);
  group('chrome accessibility', _registerChromeAccessibility);
  group('relative button readout', _registerRelativeButtonReadout);

  for (final (caseId, action, change) in [
    (949, 'previous', 'episode'),
    (950, 'next', 'episode'),
    (951, 'story', 'episode'),
    (952, 'next', 'source'),
    (953, 'next', 'cosmetic'),
    (954, 'next', 'autoplay'),
    (955, 'next', 'duplicate tap'),
    (956, 'previous', 'canceled pick retry'),
  ]) {
    testWidgets('$caseId $action choice respects $change events', (tester) async {
      final source = _FixtureMediaKit()..setPlaying(true);
      final player = mk.Player(platformPlayer: source);
      final controller = _NavigationController();
      late _ChoiceLauncher launcher;
      const selection = StreamResult(url: 'picked:original', source: 'fixture');
      try {
        await _mount(
          tester,
          player,
          controller,
          tv: true,
          routeLauncher: (ref) => launcher = _ChoiceLauncher(ref),
        );
        tester.state<AnimeWitcherPlayerControlsState>(
          find.byType(AnimeWitcherPlayerControls),
        ).showControls();
        await tester.pumpAndSettle();
        if (action == 'story' || change == 'autoplay') {
          controller.publishNextEpisode(true, 4);
          await tester.pumpAndSettle();
        }
        final l10n = AppLocalizations.of(
          tester.element(find.byType(AnimeWitcherPlayerControls)),
        )!;
        final button = switch (action) {
          'previous' => find.byTooltip('السابق'),
          'next' => find.byTooltip(l10n.next),
          _ => find.descendant(
              of: find.byType(NextEpisodeOverlay),
              matching: find.textContaining('Journey 5'),
            ),
        };
        expect(button.hitTestable(), findsOneWidget);
        await tester.tap(button);
        await tester.pump();
        final requested = switch (action) {
          'previous' => _sampleEpisodes[1].url,
          'next' => _sampleEpisodes[3].url,
          _ => _sampleEpisodes[4].url,
        };
        expect(launcher.episodes, [requested]);
        switch (change) {
          case 'episode':
            controller.changeEpisode(_sampleEpisodes[4]);
          case 'source':
            controller.renewSource();
          case 'cosmetic':
            controller.publishTitle('Fresh heading only');
          case 'autoplay':
            await tester.pump(const Duration(seconds: 16));
            expect(launcher.episodes, [requested]);
          case 'duplicate tap':
            await tester.tap(button);
            expect(launcher.episodes, [requested]);
          case 'canceled pick retry':
            launcher.returns.first.complete(null);
            await tester.pumpAndSettle();
            expect(controller.opened, isEmpty);
            await tester.tap(button);
            expect(launcher.episodes, [requested, requested]);
            launcher.returns.last.complete(selection);
            await tester.pumpAndSettle();
            expect(controller.opened, [(requested, selection.url)]);
            return;
        }
        launcher.returns.first.complete(
          change == 'autoplay' || change == 'duplicate tap' ? null : selection,
        );
        await tester.pumpAndSettle();
        if (change == 'cosmetic') {
          expect(controller.opened, [(requested, selection.url)]);
        } else {
          expect(controller.opened, isEmpty);
        }
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
      }
    });
  }


  for (final (caseId, playing, cancel, behavior) in [
    (936, true, false, 'release restores auto-hide while playing'),
    (937, true, true, 'pointer cancel restores auto-hide without a seek'),
    (938, false, false, 'release keeps paused controls open'),
  ]) {
    testWidgets('$caseId scrub $behavior', (tester) async {
      final source = _FixtureMediaKit()..setPlaying(playing);
      final player = mk.Player(platformPlayer: source);
      final controller = _Controller();
      final visibility = <bool>[];
      try {
        await _mount(
          tester,
          player,
          controller,
          onVisibilityChanged: visibility.add,
        );
        await tester.tapAt(_showPoint);
        await tester.pumpAndSettle();
        expect(visibility, [true]);

        final track = tester.getRect(_seekTrack);
        final gesture = await tester.startGesture(
          Offset(track.left + track.width * .35, track.center.dy),
          kind: ui.PointerDeviceKind.touch,
        );
        await gesture.moveBy(Offset(track.width * .18, 0));
        await tester.pump();
        await tester.pump(const Duration(seconds: 4));
        expect(visibility, [true], reason: 'Chrome stays while scrubbing.');
        expect(controller.seeks, isEmpty);

        if (cancel) {
          await gesture.cancel();
        } else {
          await gesture.up();
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 2800));
        expect(visibility, [true], reason: 'Start a fresh idle deadline.');
        await tester.pump(const Duration(milliseconds: 400));
        expect(visibility, playing ? [true, false] : [true]);
        expect(controller.seeks, hasLength(cancel ? 0 : 1));
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
      }
    });
  }
  testWidgets('TV scrub repeat commits its last target at the same deadline', (
    tester,
  ) async {
    final source = _FixtureMediaKit()..tick(21030, durationMs: 120000);
    final player = mk.Player(platformPlayer: source);
    final controller = _Controller();
    final focus = FocusNode(debugLabel: 'fixture TV scrubber');
    var seekStarts = 0;
    var seekEnds = 0;
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            playerControllerProvider.overrideWith(() => controller),
            playerSettingsProvider.overrideWith(_Settings.new),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: PlayerProgressBar(
                player: player,
                isTv: true,
                focusNode: focus,
                onSeekStart: () => seekStarts++,
                onSeekEnd: () => seekEnds++,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      focus.requestFocus();
      await tester.pumpAndSettle();
      expect(focus.hasPrimaryFocus, isTrue);
      final allocations = <Duration>[];
      await runZoned(
        () async {
          for (var i = 0; i < 8; i++) {
            await tester.sendKeyEvent(
              i.isEven
                  ? LogicalKeyboardKey.arrowRight
                  : LogicalKeyboardKey.arrowLeft,
            );
            await tester.pump();
            if (i < 7) await tester.pump(const Duration(milliseconds: 40));
          }
          expect(find.text('0:21 / 2:00'), findsOneWidget);
          expect((seekStarts, seekEnds), (1, 0));
          await tester.pump(const Duration(milliseconds: 499));
          expect(controller.seeks, isEmpty);
          await tester.pump(const Duration(milliseconds: 1));
          expect(controller.seeks, [const Duration(milliseconds: 21030)]);
          expect((seekStarts, seekEnds), (1, 1));
          expect(focus.hasPrimaryFocus, isTrue);
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, delay, callback) {
            if (delay == const Duration(milliseconds: 500) ||
                delay == const Duration(milliseconds: 280)) {
              allocations.add(delay);
            }
            return parent.createTimer(zone, delay, callback);
          },
        ),
      );
      debugPrintSynchronously(
        'PLAYBACK0885_DPAD_TIMERS ${allocations.length} allocations=$allocations',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 600));
      expect(controller.seeks, hasLength(1));
      expect((seekStarts, seekEnds), (2, 1));
      expect(allocations, [
        const Duration(milliseconds: 500),
        const Duration(milliseconds: 280),
      ]);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      focus.dispose();
      await player.dispose();
    }
  });


  testWidgets(
    'landscape picture panel changes adaptive lines while Anime4K is off',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(844, 390));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final player = mk.Player(platformPlayer: _FixtureMediaKit());
      try {
        await _mount(tester, player, _Controller());
        await tester.tapAt(const Offset(160, 154));
        await tester.pumpAndSettle();
        final controls = find.byType(AnimeWitcherPlayerControls);
        final prefs = ProviderScope.containerOf(tester.element(controls));
        await tester.tap(
          find.byKey(const ValueKey<String>('playerSettingsButton')),
        );
        await tester.pumpAndSettle();
        final panel = find.byType(PlayerSettingsPanel);
        Finder chip(AdaptiveLines level) =>
            find.descendant(of: panel, matching: find.byKey(ValueKey(level)));
        final strong = chip(AdaptiveLines.strong);
        await tester.ensureVisible(strong);
        await tester.tap(strong);
        await tester.pumpAndSettle();
        final actual = prefs.read(playerSettingsProvider).requireValue;
        expect(actual.anime4kEnabled, isFalse);
        expect(actual.adaptiveLines, AdaptiveLines.strong);
        expect(tester.widget<Semantics>(strong).properties.selected, isTrue);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
      }
    },
  );

  testWidgets(
    'Anime4K keeps its in-player modes visible and re-enables from Off',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(844, 390));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final player = mk.Player(platformPlayer: _FixtureMediaKit());
      try {
        await _mount(tester, player, _Controller());
        await tester.tapAt(const Offset(160, 154));
        await tester.pumpAndSettle();
        final controls = find.byType(AnimeWitcherPlayerControls);
        final prefs = ProviderScope.containerOf(tester.element(controls));
        final settings = prefs.read(playerSettingsProvider.notifier);
        await settings.setAnime4kMode(Anime4kMode.aa);
        await settings.setAnime4kEnabled(true);
        await tester.pumpAndSettle();
        final settingsButton = find.byKey(
          const ValueKey<String>('playerSettingsButton'),
        );
        await tester.tap(settingsButton);
        await tester.pumpAndSettle();

        Finder chip(Anime4kMode mode) => find.byKey(ValueKey(mode));
        bool? selected(Anime4kMode mode) =>
            tester.widget<Semantics>(chip(mode)).properties.selected;
        final off = chip(Anime4kMode.off);
        expect(selected(Anime4kMode.aa), isTrue);
        await tester.ensureVisible(off);
        await tester.tap(off);
        await tester.pumpAndSettle();
        final disabled = prefs.read(playerSettingsProvider).requireValue;
        expect(disabled.anime4kEnabled, isFalse);
        expect(disabled.anime4kMode, Anime4kMode.aa);
        expect(selected(Anime4kMode.off), isTrue);
        expect(selected(Anime4kMode.aa), isFalse);

        await tester.tapAt(const Offset(40, 154));
        await tester.pumpAndSettle();
        expect(find.byType(PlayerSettingsPanel), findsNothing);
        await tester.tap(settingsButton);
        await tester.pumpAndSettle();
        expect(selected(Anime4kMode.off), isTrue);

        final edits = <(bool, Anime4kMode)>[];
        final observer = prefs.listen(playerSettingsProvider, (_, next) {
          final value = next.requireValue;
          edits.add((value.anime4kEnabled, value.anime4kMode));
        });
        await tester.ensureVisible(chip(Anime4kMode.b));
        await tester.tap(chip(Anime4kMode.b));
        await tester.pumpAndSettle();
        expect(edits, [(false, Anime4kMode.b), (true, Anime4kMode.b)]);
        observer.close();
        expect(selected(Anime4kMode.b), isTrue);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
      }
    },
  );

  testWidgets('TV restores the Anime4K remote shortcut without moving the transport controls', (
    tester,
  ) async {
    final source = _FixtureMediaKit()..tick(3723000, durationMs: 7322000);
    final player = mk.Player(platformPlayer: source);
    final visibility = <bool>[];
    final shortcut = find.byKey(const ValueKey<String>('playerAnime4kButton'));
    final top = find.byType(PlayerTopBar);
    final bottom = find.byType(PlayerBottomBar);
    final sheet = find.text('ANIME4K');
    try {
      await _mount(
        tester,
        player,
        _Controller(),
        tv: true,
        onVisibilityChanged: visibility.add,
      );
      final settings = ProviderScope.containerOf(tester.element(top))
          .read(playerSettingsProvider.notifier) as _Settings;
      List<Rect> bounds() => [
        for (final widget in tester.widget<PlayerBottomBar>(bottom).leading)
          tester.getRect(find.descendant(of: bottom, matching: find.byWidget(widget))),
      ];
      final oldBounds = bounds();
      expect(oldBounds, isNotEmpty);
      expect(find.descendant(of: top, matching: shortcut), findsNothing);
      expect(find.descendant(of: bottom, matching: shortcut), findsOneWidget);
      settings.change(showAnime4kButton: false);
      await tester.pumpAndSettle();
      expect(shortcut, findsNothing);
      expect(bounds(), oldBounds);
      settings.change(showAnime4kButton: true);
      await tester.pumpAndSettle();
      expect(find.text('1:02:03 / 2:02:02'), findsOneWidget);
      final icon = find.descendant(of: shortcut, matching: find.byType(Icon));
      final shortcutFocus = Focus.of(tester.element(icon.last));
      shortcutFocus.requestFocus();
      await tester.pump();
      expect(shortcutFocus.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(sheet, findsOneWidget);
      expect(find.text('الصورة الأصلية.'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      expect(visibility.last, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(shortcutFocus.hasPrimaryFocus, isTrue);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  });

  testWidgets('hour-long labels preserve elapsed, remaining, and changed runtime', (
    tester,
  ) async {
    final source = _FixtureMediaKit()
      ..tick(3723000, durationMs: 7322000);
    final player = mk.Player(platformPlayer: source);
    try {
      await _mount(tester, player, _Controller(), tv: true);
      expect(find.text('1:02:03 / 2:02:02'), findsOneWidget);
      await tester.tap(find.text('1:02:03 / 2:02:02'));
      await tester.pump();
      expect(find.text('-59:59 / 2:02:02'), findsOneWidget);
      source.tick(3728000);
      await tester.idle();
      await tester.pump();
      expect(find.text('-59:54 / 2:02:02'), findsOneWidget);
      source.tick(3728000, durationMs: 7324000);
      await tester.idle();
      await tester.pump();
      expect(find.text('-59:56 / 2:02:04'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  });


  testWidgets('timeline seconds replace text but not its tap and hover controls', (
    tester,
  ) async {
    final source = _FixtureMediaKit()..tick(3000, durationMs: 120000);
    final player = mk.Player(platformPlayer: source);
    try {
      await _mount(tester, player, _Controller(), tv: true);
      GestureDetector tapFor(int second) {
        final label = find.text('0:${second.toString().padLeft(2, '0')} / 2:00');
        GestureDetector? tap;
        tester.element(label).visitAncestorElements((element) {
          final widget = element.widget;
          if (widget is GestureDetector && widget.onTap != null) {
            tap = widget;
            return false;
          }
          return true;
        });
        return tap!;
      }

      var previous = tapFor(3);
      var replacements = 0;
      for (var i = 4; i <= 23; i++) {
        source.tick(i * 1000);
        await tester.idle();
        await tester.pump();
        final next = tapFor(i);
        if (!identical(previous, next)) replacements++;
        previous = next;
      }
      debugPrintSynchronously('PLAYBACK0897_TIME_TAP_REPLACEMENTS $replacements');
      await tester.tap(find.text('0:23 / 2:00'));
      await tester.pump();
      expect(find.text('-1:37 / 2:00'), findsOneWidget);
      expect(replacements, 0);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  });

  testWidgets('steady header does not rebuild during playback setting updates', (
    tester,
  ) async {
    final player = mk.Player(platformPlayer: _FixtureMediaKit());
    final controller = _Controller();
    var backs = 0;
    try {
      await _mount(tester, player, controller, onBack: () => backs++);
      final controls = find.byType(AnimeWitcherPlayerControls);
      tester.state<AnimeWitcherPlayerControlsState>(controls).showControls();
      await tester.pumpAndSettle();
      final top = find.byType(PlayerTopBar);
      final settings = ProviderScope.containerOf(tester.element(controls))
          .read(playerSettingsProvider.notifier) as _Settings;
      var before = tester.widget<PlayerTopBar>(top);
      final focus = before.backFocusNode!;
      var replacements = 0;
      for (var i = 0; i < 20; i++) {
        settings.change(seekDuration: 14 + i);
        await tester.pump();
        final current = tester.widget<PlayerTopBar>(top);
        expect(current.backFocusNode, same(focus));
        if (!identical(before, current)) replacements++;
        before = current;
      }
      debugPrintSynchronously('PLAYBACK0921_HEADER_REPLACEMENTS $replacements');
      expect(find.text('Offline fixture'), findsOneWidget);
      final tooltip = MaterialLocalizations.of(tester.element(top)).backButtonTooltip;
      await tester.tap(find.byTooltip(tooltip).hitTestable());
      await tester.pump();
      expect(backs, 1);
      controller.publishTitle('A changed playback heading');
      await tester.pump();
      expect(tester.widget<PlayerTopBar>(top), isNot(same(before)));
      expect(find.text('A changed playback heading'), findsOneWidget);
      expect(tester.widget<PlayerTopBar>(top).backFocusNode, same(focus));
      expect(replacements, 0);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  });

  testWidgets('MediaKit dimensions share one state snapshot per event', (
    tester,
  ) async {
    final source = _ReadCountMediaKit();
    final player = mk.Player(platformPlayer: source);
    final orientation = _OrientationRecorder();
    try {
      await _mount(tester, player, _Controller(), platformService: orientation);
      orientation.sizes.clear();
      source.reads = 0;
      for (var index = 0; index < 20; index++) {
        source.reportDimensions(
          1600 + index,
          900 + index,
          widthEvent: index.isEven,
        );
        await tester.idle();
        await tester.pump();
      }
      final reads = source.reads;
      debugPrintSynchronously('PLAYBACK0912_MEDIAKIT_SIZE_READS $reads');
      expect(orientation.sizes, [
        for (var index = 0; index < 20; index++) (1600 + index, 900 + index),
      ]);
      source.reportDimensions(720, 1280, widthEvent: true);
      await tester.idle();
      await tester.pump();
      expect(orientation.sizes.last, (720, 1280));
      expect(reads, 20);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  });

  testWidgets('compact chrome does not construct hidden TV action buttons', (
    tester,
  ) async {
    final source = _FixtureMediaKit();
    final player = mk.Player(platformPlayer: source);
    final controller = _Controller();
    final strings = _CountChromeTranslations();
    try {
      await _mount(
        tester,
        player,
        controller,
        translations: _ChromeTranslationsDelegate(strings),
      );
      final controls = find.byType(AnimeWitcherPlayerControls);
      tester.state<AnimeWitcherPlayerControlsState>(controls).showControls();
      await tester.pumpAndSettle();
      expect(AppLocalizations.of(tester.element(controls)), same(strings));
      expect(find.byTooltip(strings.fullscreen), findsOneWidget);
      strings.fullscreenReads = 0;
      for (var i = 0; i < 20; i++) {
        controller.publishTitle('Action row preview $i');
        await tester.pump();
      }
      final reads = strings.fullscreenReads;
      debugPrintSynchronously('PLAYBACK0913_FULLSCREEN_LABEL_CALLS $reads');
      expect(find.text('Action row preview 19'), findsOneWidget);
      expect(find.byTooltip(strings.fullscreen), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('playerSettingsButton')), findsOneWidget);
      expect(reads, 20);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  });

  testWidgets('native metadata hands the read dimensions to orientation', (
    tester,
  ) async {
    final source = _FixtureMediaKit();
    final player = mk.Player(platformPlayer: source);
    final video = _FixtureVideoView()
      ..setDimensions(const Size(1920, 1080), 1)
      ..tick(6000, durationMs: 120000);
    final orientation = _OrientationRecorder();
    try {
      await _mount(
        tester,
        player,
        _Controller(initialVideoView: true),
        videoView: video,
        platformService: orientation,
      );
      video.videoSize.reads = 0;
      orientation.sizes.clear();
      for (var i = 1; i <= 20; i++) {
        video.tick(6000, durationMs: 120000 + i);
        await tester.idle();
        await tester.pump();
      }
      final reads = video.videoSize.reads;
      debugPrintSynchronously('PLAYBACK0898_NATIVE_SIZE_READS $reads');
      expect(orientation.sizes, List.filled(20, (1080, 1920)));
      video.setDimensions(const Size(1600, 900), 0);
      await tester.idle();
      await tester.pump();
      expect(orientation.sizes.last, (1600, 900));
      expect(reads, 20);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      video.dispose();
      await player.dispose();
    }
  });

  testWidgets('suppressed touch buffering surface does not rebuild', (
    tester,
  ) async {
    final controller = _Controller();
    final container = ProviderContainer(overrides: [
      playerControllerProvider.overrideWith(() => controller),
    ]);
    final keepAlive = container.listen(playerControllerProvider, (_, _) {});
    Future<void> mount(bool shown, bool touch) => tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: PlayerBufferingIndicator(isVisible: shown, isTouch: touch),
          ),
        ),
      ),
    );
    const buffering = PlaybackUiPhase(kind: PlaybackUiPhaseKind.bufferingRuntime);
    const idle = PlaybackUiPhase(kind: PlaybackUiPhaseKind.idle);
    final spinner = find.byType(CircularProgressIndicator);
    final oldBuildHook = debugOnRebuildDirtyWidget;
    try {
      await mount(true, true);
      await tester.pumpAndSettle();
      var rebuilds = 0;
      debugOnRebuildDirtyWidget = (element, built) {
        oldBuildHook?.call(element, built);
        if (element.widget is Consumer &&
            element.findAncestorWidgetOfExactType<PlayerBufferingIndicator>() != null) {
          rebuilds++;
        }
      };
      for (var i = 0; i < 13; i++) {
        controller.phase(i.isEven ? buffering : idle);
        await tester.idle();
        await tester.pump();
        expect(spinner, findsNothing);
      }
      debugOnRebuildDirtyWidget = oldBuildHook;
      debugPrintSynchronously('PLAYBACK0899_SUPPRESSED_BUFFER_REBUILDS $rebuilds');
      await mount(false, true);
      expect(spinner, findsOneWidget);
      await mount(true, false);
      expect(spinner, findsOneWidget);
      controller.phase(idle);
      await tester.pump();
      expect(spinner, findsNothing);
      expect(rebuilds, 0);
    } finally {
      debugOnRebuildDirtyWidget = oldBuildHook;
      await tester.pumpWidget(const SizedBox.shrink());
      keepAlive.close();
      container.dispose();
    }
  });


  testWidgets('hidden next episode metadata does not rebuild player chrome', (
    tester,
  ) async {
    final native = _FixtureMediaKit()..setPlaying(false);
    final player = mk.Player(platformPlayer: native);
    final controller = _Controller();
    final oldBuildHook = debugOnRebuildDirtyWidget;
    try {
      await _mount(tester, player, controller);
      var rebuilds = 0;
      debugOnRebuildDirtyWidget = (element, built) {
        oldBuildHook?.call(element, built);
        if (element.widget is AnimeWitcherPlayerControls) rebuilds++;
      };
      for (var i = 1; i <= 20; i++) {
        controller.publishNextEpisode(false, i);
        await tester.pump();
      }
      debugPrintSynchronously('PLAYBACK0902_HIDDEN_NEXT_CHROME_REBUILDS $rebuilds');
      final beforeReveal = rebuilds;
      expect(find.text('Upcoming chapter 20'), findsNothing);
      controller.publishNextEpisode(true, 20);
      await tester.pumpAndSettle();
      expect(find.text('Upcoming chapter 20'), findsOneWidget);
      controller.publishNextEpisode(true, 21);
      await tester.pumpAndSettle();
      expect(find.text('Upcoming chapter 21'), findsOneWidget);
      controller.publishNextEpisode(false, 21);
      await tester.pump();
      expect(find.text('Upcoming chapter 21'), findsNothing);
      expect(beforeReveal, 0);
    } finally {
      debugOnRebuildDirtyWidget = oldBuildHook;
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  });

  testWidgets('unchanged playing samples do not rebuild player chrome', (
    tester,
  ) async {
    final source = _FixtureMediaKit()..setPlaying(true);
    final player = mk.Player(platformPlayer: source);
    final previous = debugOnRebuildDirtyWidget;
    try {
      await _mount(tester, player, _Controller());
      var rebuilds = 0;
      debugOnRebuildDirtyWidget = (element, built) {
        previous?.call(element, built);
        if (element.widget is AnimeWitcherPlayerControls) rebuilds++;
      };
      for (var i = 0; i < 15; i++) {
        source.setPlaying(true);
        await tester.idle();
        await tester.pump();
      }
      debugPrint('PLAYBACK0883_CHROME_REBUILDS $rebuilds');
      expect(rebuilds, 0);
      source.setPlaying(false);
      await tester.idle();
      await tester.pump();
      expect(rebuilds, 1);
    } finally {
      debugOnRebuildDirtyWidget = previous;
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  });

  testWidgets('skip prompts update without rebuilding player chrome', (
    tester,
  ) async {
    final source = _FixtureMediaKit();
    final player = mk.Player(platformPlayer: source);
    final controller = _Controller(
      segments: [
        SkipSegment(startTime: 2, endTime: 4, type: SkipType.intro),
        SkipSegment(startTime: 5, endTime: 6, type: SkipType.recap),
      ],
    );
    try {
      await _mount(tester, player, controller);
      final previousHook = debugOnRebuildDirtyWidget;
      var chromeBuilds = 0;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        previousHook?.call(element, builtOnce);
        if (element.widget is AnimeWitcherPlayerControls) chromeBuilds++;
      };
      try {
        for (final (ms, type) in [
          (2000, SkipType.intro),
          (4000, null),
          (5000, SkipType.recap),
          (6000, null),
        ]) {
          source.tick(ms);
          await tester.idle();
          await tester.pumpAndSettle();
          final button = find.byType(SkipPill);
          if (type == null) {
            expect(button, findsNothing);
          } else {
            expect(
              tester.widget<SkipPill>(button).key,
              ValueKey('skip_${type.name}'),
            );
          }
        }
        debugPrint('PLAYBACK0840_CHROME_BUILDS $chromeBuilds');
        expect(chromeBuilds, 0);
      } finally {
        debugOnRebuildDirtyWidget = previousHook;
      }
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  });

  testWidgets('only the transport that shows buffering rebuilds for it', (
    tester,
  ) async {
    final source = _FixtureMediaKit();
    final player = mk.Player(platformPlayer: source);
    final controller = _Controller();
    const desktopKey = Key('desktop-transport');
    const touchKey = Key('touch-transport');
    Finder inside(Key key, Type type) =>
        find.descendant(of: find.byKey(key), matching: find.byType(type));
    final desktopButton = inside(desktopKey, CustomButton);
    final touchSpinner = inside(touchKey, CircularProgressIndicator);

    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [playerControllerProvider.overrideWith(() => controller)],
          child: MaterialApp(
            home: Scaffold(
              body: Row(
                children: [
                  PlayerPlayPauseButton(
                    key: desktopKey,
                    player: player,
                    showBufferingSpinner: false,
                  ),
                  PlayerPlayPauseButton(key: touchKey, player: player),
                ],
              ),
            ),
          ),
        ),
      );
      Widget previous = tester.widget(desktopButton);
      var desktopRebuilds = 0;
      for (var index = 0; index < 20; index++) {
        final buffering = index.isEven;
        controller.phase(
          PlaybackUiPhase(
            kind: buffering
                ? PlaybackUiPhaseKind.bufferingRuntime
                : PlaybackUiPhaseKind.idle,
          ),
        );
        await tester.pump();
        expect(touchSpinner, buffering ? findsOneWidget : findsNothing);
        expect(inside(desktopKey, CircularProgressIndicator), findsNothing);
        final current = tester.widget(desktopButton);
        if (!identical(current, previous)) desktopRebuilds++;
        previous = current;
      }
      debugPrint('METRIC playback_desktop_buffer_rebuilds=$desktopRebuilds');
      expect(desktopRebuilds, 0);

      source.setPlaying(false);
      await tester.idle();
      await tester.pump();
      expect(tester.widget(desktopButton), isNot(same(previous)));
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  });

  testWidgets('settled hidden MediaKit clock does not schedule seek UI', (
    tester,
  ) async {
    final source = _FixtureMediaKit();
    final player = mk.Player(platformPlayer: source);
    final controller = _Controller();
    try {
      await _mount(tester, player, controller);
      await tester.tapAt(_showPoint);
      await tester.pumpAndSettle();
      final seekState = tester.state(_seekBar);
      source.tick(2400, bufferMs: 7000);
      await tester.idle(); // Deliver broadcasts before the UI frame.
      await tester.pump();
      expect(find.text('0:02 / 0:18'), findsOneWidget);

      await tester.tapAt(_hidePoint);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      source.tick(3500, bufferMs: 8000);
      await tester.idle(); // Deliver broadcasts before the UI frame.
      await tester.pump();
      expect(
        find.text('0:03 / 0:18'),
        findsOneWidget,
        reason: 'The still-visible fade-out must keep updating.',
      );
      await tester.pumpAndSettle();

      // Duration, position and buffer all change while the chrome is hidden.
      final before = source.deliveries;
      final work = await _clockWork(tester, (i) {
        source.tick(
          4300 + i * 350,
          durationMs: 18500 + i,
          bufferMs: 9500 + i * 400,
        );
      }, 24);
      final after = source.deliveries;
      expect(
        (
          position: after.position - before.position,
          duration: after.duration - before.duration,
          buffer: after.buffer - before.buffer,
        ),
        // The parent still needs duration changes to reveal chrome on load.
        (position: 0, duration: 24, buffer: 0),
        reason: 'Do not deliver clock events to invisible seek controls.',
      );

      final gestures = ProviderScope.containerOf(
        tester.element(find.byType(AnimeWitcherPlayerControls)),
      ).read(playerGestureHandlerProvider.notifier);
      expect(gestures.getPosition?.call(), source.state.position);

      await tester.tapAt(_showPoint);
      await tester.pump();
      expect(find.text('0:12 / 0:18'), findsOneWidget);
      expect(identical(tester.state(_seekBar), seekState), isTrue);
      await tester.pumpAndSettle();
      await tester.tap(find.text('0:12 / 0:18'));
      await tester.pumpAndSettle();
      expect(find.text('-0:06 / 0:18'), findsOneWidget);

      final track = tester.getRect(_seekTrack);
      await tester.tapAt(Offset(track.left + track.width / 2, track.center.dy));
      await tester.pump();
      expect(controller.seeks.single.inMilliseconds, closeTo(9262, 3));
      expect(work, (
        scheduled: 0,
        seekBuilds: 0,
      ), reason: "Settled hidden MediaKit clock must not drive frames.");
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  });

  testWidgets('manual OSD dismissal does not publish an idle timeout', (
    tester,
  ) async {
    final native = _FixtureMediaKit();
    final player = mk.Player(platformPlayer: native);
    ProviderSubscription<PlayerGestureState>? watch;
    try {
      await _mount(tester, player, _Controller());
      final container = ProviderScope.containerOf(
        tester.element(find.byType(AnimeWitcherPlayerControls)),
      );
      final gestures = container.read(playerGestureHandlerProvider.notifier);
      bool shown() => container.read(playerGestureHandlerProvider).showOSD;
      var hiddenEchoes = 0;
      var transitions = 0;
      watch = container.listen(playerGestureHandlerProvider, (previous, next) {
        if (previous?.showOSD == false && !next.showOSD) hiddenEchoes++;
        if (previous?.showOSD != next.showOSD) transitions++;
      });

      for (var i = 0; i < 24; i++) {
        if (i.isEven) {
          gestures.syncDeviceVolume(.45);
        } else {
          gestures.showToast('Playback notice', Icons.info_outline);
        }
        await tester.pump();
        expect(shown(), isTrue);
        if (i.isOdd) expect(find.text('Playback notice'), findsOneWidget);
        await tester.tapAt(i.isEven ? _showPoint : _hidePoint);
        await tester.pump();
        expect(shown(), isFalse);
        expect(find.text('Playback notice'), findsNothing);
        await tester.pump(const Duration(milliseconds: 2200));
        await tester.pumpAndSettle();
        expect(shown(), isFalse);
      }
      debugPrintSynchronously(
        'PLAYBACK_RESUME05_OSD_HIDDEN_ECHOES $hiddenEchoes transitions=$transitions',
      );
      const stock = bool.fromEnvironment('PLAYBACK_RESUME05_BASELINE');
      expect(hiddenEchoes, stock ? 24 : 0);
      expect(transitions, 48);
      watch.close();
      watch = null;

      // A new volume rail still lasts one second, and a new toast lasts two.
      gestures.syncDeviceVolume(.65);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 950));
      expect(shown(), isTrue);
      await tester.pump(const Duration(milliseconds: 100));
      expect(shown(), isFalse);
      gestures.showToast('New playback notice', Icons.info_outline);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1950));
      expect(find.text('New playback notice'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('New playback notice'), findsNothing);
    } finally {
      watch?.close();
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  });

  testWidgets('desktop hover extends chrome inactivity and restores root focus', (
    tester,
  ) async {
    final source = _FixtureMediaKit()..setPlaying(true);
    final player = mk.Player(platformPlayer: source);
    final visibility = <bool>[];
    final root = FocusNode(debugLabel: 'Player keyboard root');
    final pointer = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    try {
      await _mount(
        tester,
        player,
        _Controller(),
        onVisibilityChanged: visibility.add,
        rootFocus: root,
      );
      await pointer.addPointer(location: _showPoint);
      await tester.pump();
      for (var i = 1; i <= 180; i++) {
        await pointer.moveTo(_showPoint + Offset(i.isEven ? 1 : 0, 0));
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(visibility.last, isTrue);
      await tester.pump(const Duration(milliseconds: 2989));
      expect(visibility.last, isTrue);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(visibility, [true, false]);
      expect(root.hasPrimaryFocus, isTrue);

      await pointer.moveTo(_showPoint + const Offset(2, 0));
      await tester.pump();
      expect(visibility.last, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      final before = visibility.length;
      await tester.pump(const Duration(seconds: 4));
      expect(visibility, hasLength(before));
      debugPrint('PLAYBACK0865_MOUSE_TIMEOUT_FOCUS_CLEANUP');
    } finally {
      await pointer.removePointer();
      await tester.pumpWidget(const SizedBox.shrink());
      root.dispose();
      await player.dispose();
    }
  });

  testWidgets('moving within a seek tooltip second keeps its text', (
    tester,
  ) async {
    final player = mk.Player(platformPlayer: _FixtureMediaKit());
    final pointer = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    try {
      await _mount(tester, player, _Controller());
      final controls = find.byType(AnimeWitcherPlayerControls);
      tester.state<AnimeWitcherPlayerControlsState>(controls).showControls();
      await tester.pumpAndSettle();
      final track = tester.getRect(_seekTrack);
      final start = Offset(track.left + track.width * .30, track.center.dy);
      await pointer.addPointer(location: start);
      await pointer.moveTo(start + const Offset(.1, 0));
      await tester.pump();
      final label = find.descendant(of: _seekBar, matching: find.text('0:05'));
      expect(label, findsOneWidget);
      var previous = tester.widget<Text>(label);
      var replacements = 0;
      double? firstX;
      for (var i = 1; i <= 20; i++) {
        await pointer.moveTo(start + Offset(i * .15, 0));
        await tester.pump();
        final update = tester.widget<Text>(label);
        firstX ??= tester.getCenter(label).dx;
        if (!identical(previous, update)) replacements++;
        previous = update;
      }
      debugPrintSynchronously('PLAYBACK0929_TOOLTIP_LABEL_REPLACEMENTS $replacements');
      expect(tester.getCenter(label).dx, greaterThan(firstX!));
      await pointer.moveTo(
        Offset(track.left + track.width * .75, track.center.dy),
      );
      await tester.pump();
      expect(label, findsNothing);
      expect(find.descendant(of: _seekBar, matching: find.text('0:13')), findsOneWidget);
      await pointer.removePointer();
      await tester.pump();
      expect(find.descendant(of: _seekBar, matching: find.text('0:13')), findsNothing);
      expect(replacements, 0);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  });

  testWidgets('same-x mouse hover does not rebuild the scrubber', (
    tester,
  ) async {
    final player = mk.Player(platformPlayer: _FixtureMediaKit());
    final pointer = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    final previous = debugOnRebuildDirtyWidget;
    try {
      await _mount(tester, player, _Controller());
      await tester.tapAt(_showPoint);
      await tester.pumpAndSettle();
      final center = tester.getRect(_seekTrack).center;
      await pointer.addPointer(location: center);
      await pointer.moveTo(center + const Offset(0, -6));
      await tester.pump();
      var rebuilds = 0;
      debugOnRebuildDirtyWidget = (element, built) {
        previous?.call(element, built);
        if (element.widget.runtimeType.toString() == '_SeekBar') rebuilds++;
      };
      for (var i = 0; i < 10; i++) {
        await pointer.moveTo(center + Offset(0, i - 4.0));
        await tester.pump();
      }
      debugPrint('PLAYBACK0868_VERTICAL_HOVER_REBUILDS $rebuilds');
      expect(rebuilds, 0);
      await pointer.moveTo(center + const Offset(3, 0));
      await tester.pump();
      expect(rebuilds, 1);
    } finally {
      debugOnRebuildDirtyWidget = previous;
      await pointer.removePointer();
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  });

  testWidgets('video view clock does not reread duration on position ticks', (
    tester,
  ) async {
    final mediaKit = mk.Player(platformPlayer: _FixtureMediaKit());
    final videoView = _FixtureVideoView()..tick(3000, durationMs: 120000);
    try {
      await _mount(
        tester,
        mediaKit,
        _Controller(initialVideoView: true),
        videoView: videoView,
      );
      await tester.tapAt(_showPoint);
      await tester.pumpAndSettle();
      expect(find.text('0:03 / 2:00'), findsOneWidget);
      videoView.mediaInfo.reads = 0;
      for (var i = 1; i <= 30; i++) {
        videoView.tick(3000 + i * 40);
        await tester.idle();
        await tester.pump();
      }
      expect(find.text('0:04 / 2:00'), findsOneWidget);
      debugPrint('PLAYBACK0861_DURATION_READS ${videoView.mediaInfo.reads}');
      expect(videoView.mediaInfo.reads, 0);
      videoView.tick(4300, durationMs: 121000);
      await tester.idle();
      await tester.pump();
      expect(find.text('0:04 / 2:01'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      videoView.dispose();
      await mediaKit.dispose();
    }
  });

  testWidgets(
    'changing seek width retains chapter layers and projects live clips',
    (tester) async {
      final source = _FixtureMediaKit()
        ..tick(3000, durationMs: 120000, bufferMs: 42000);
      final player = mk.Player(platformPlayer: source);
      final segments = [
        SkipSegment(startTime: 90, endTime: 120, type: SkipType.outro),
        SkipSegment(startTime: 15, endTime: 30, type: SkipType.intro),
      ];
      final timeline = find.descendant(
        of: _seekBar,
        matching: find.byWidgetPredicate(
          (w) =>
              w is ClipRRect &&
              w.clipper.runtimeType.toString() == '_TimelineClipper',
        ),
      );
      addTearDown(() => tester.binding.setSurfaceSize(null));
      try {
        await _mount(tester, player, _Controller(segments: segments));
        await tester.tapAt(_showPoint);
        await tester.pumpAndSettle();
        final original = tester.widgetList<ClipRRect>(timeline).toList();
        expect(original, hasLength(8));
        final slots = tester.widgetList<Widget>(_seekLayerSlots).toList();
        expect(slots, hasLength(12));
        final widths = <double>{};
        for (final (width, position, buffer) in [
          (720.0, 17000, 34000),
          (862.0, 32000, 108000),
          (790.0, 99000, 120000),
          (800.0, 8000, 20000),
        ]) {
          await tester.binding.setSurfaceSize(Size(width, 600));
          source.tick(position, bufferMs: buffer);
          await tester.pump(const Duration(milliseconds: 17));
          final track = tester.getRect(_seekTrack);
          widths.add(track.width);
          expect(timeline, findsNWidgets(8));
          expect(tester.widgetList<Widget>(_seekLayerSlots), orderedEquals(slots));
          for (var i = 0; i < original.length; i++) {
            final clip = timeline.at(i);
            final widget = tester.widget<ClipRRect>(clip);
            expect(widget, same(original[i]));
            final box = tester.getRect(clip);
            final buffered =
                (widget.child! as ColoredBox).color ==
                Colors.white.withValues(alpha: .25);
            final time = buffered ? buffer : position;
            final expected =
                (track.left + track.width * time / 120000 - box.left).clamp(
                  0.0,
                  box.width,
                );
            expect(
              widget.clipper!.getClip(box.size).width,
              closeTo(expected, .001),
            );
          }
        }
        expect(widths, hasLength(4));
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
      }
    },
  );

  testWidgets('scrubber hover reuses unchanged segment geometry', (tester) async {
    final source = _FixtureMediaKit()..tick(3000, durationMs: 120000);
    final player = mk.Player(platformPlayer: source);
    final segments = _CountedSegments([
      SkipSegment(startTime: 9, endTime: 17, type: SkipType.intro),
      SkipSegment(startTime: 29, endTime: 37, type: SkipType.recap),
      SkipSegment(startTime: 98, endTime: 119, type: SkipType.outro),
    ]);
    final controller = _Controller(segments: segments);
    final pointer = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    try {
      await _mount(tester, player, controller);
      await tester.tapAt(_showPoint);
      await tester.pumpAndSettle();
      final rect = tester.getRect(_seekTrack);
      await pointer.addPointer(location: rect.center);
      await tester.pump();
      segments.reads = 0;
      for (var i = 1; i <= 10; i++) {
        await pointer.moveTo(Offset(rect.left + rect.width * i / 12, rect.center.dy));
        await tester.pump();
      }
      debugPrint('PLAYBACK0862_HOVER_SEGMENT_READS ${segments.reads}');
      expect(segments.reads, 0);
      final replacement = _CountedSegments([
        SkipSegment(startTime: 19, endTime: 27, type: SkipType.intro),
      ]);
      controller.publishSegments(replacement);
      await tester.pump();
      expect(replacement.reads, greaterThan(0));
      expect(tester.getRect(_seekTrack), rect);
    } finally {
      await pointer.removePointer();
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  });

  for (final segmented in [false, true]) {
    testWidgets('seek hover reuses static layers segmented=$segmented', (
      tester,
    ) async {
      const stock = bool.fromEnvironment('PLAYBACK_RESUME09_BASELINE');
      final source = _FixtureMediaKit()
        ..tick(3000, durationMs: 120000, bufferMs: 42000);
      final player = mk.Player(platformPlayer: source);
      final controller = _Controller(
        segments: segmented
            ? [
                SkipSegment(startTime: 15, endTime: 27, type: SkipType.intro),
                SkipSegment(
                  startTime: 31.5,
                  endTime: 35.8,
                  type: SkipType.recap,
                ),
                SkipSegment(startTime: 100, endTime: 120, type: SkipType.outro),
              ]
            : const [],
      );
      final pointer = await tester.createGesture(
        kind: ui.PointerDeviceKind.mouse,
      );
      final key = GlobalKey();
      final accent = ValueNotifier(Colors.indigo);
      final hashes = <String>[];
      List<Widget> trackLayers() =>
          tester.widgetList<Widget>(_seekLayerSlots).toList();
      int replacements(List<Widget> previous, List<Widget> next) {
        expect(next.length, previous.length);
        return [
          for (var i = 0; i < next.length; i++)
            if (!identical(previous[i], next[i])) next[i],
        ].length;
      }

      Future<void> capture() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(key),
        );
        final image = boundary.toImageSync();
        try {
          final data = (await tester.runAsync(
            () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
          ))!;
          hashes.add(
            sha256
                .convert(
                  data.buffer.asUint8List(
                    data.offsetInBytes,
                    data.lengthInBytes,
                  ),
                )
                .toString(),
          );
        } finally {
          image.dispose();
        }
      }

      try {
        await _mount(
          tester,
          player,
          controller,
          paintBoundaryKey: key,
          previewAccent: accent,
        );
        final controls = find.byType(AnimeWitcherPlayerControls);
        tester.state<AnimeWitcherPlayerControlsState>(controls).showControls();
        await tester.pumpAndSettle();
        final track = tester.getRect(_seekTrack);
        Offset at(double ratio) =>
            Offset(track.left + track.width * ratio, track.center.dy);
        await pointer.addPointer(location: at(.39));
        await pointer.moveTo(at(.40));
        await tester.pumpAndSettle();
        expect(find.text('0:48'), findsOneWidget);
        await capture();

        final expectedLayers = segmented ? 18 : 3;
        var previous = trackLayers();
        expect(previous.length, expectedLayers);
        var replaced = 0;
        for (var i = 1; i <= 24; i++) {
          await pointer.moveTo(at(.40 + i * .004));
          await tester.pump();
          final next = trackLayers();
          replaced += replacements(previous, next);
          previous = next;
        }
        expect(find.text('0:59'), findsOneWidget);
        expect(replaced, stock ? expectedLayers * 24 : 0);
        await capture();
        expect(hashes[1], isNot(hashes[0]));

        // Reused clips must still paint a changing played/buffered extent.
        source.tick(28000, bufferMs: 83000);
        await tester.pumpAndSettle();
        expect(find.text('0:28 / 2:00'), findsOneWidget);
        await capture();
        expect(hashes[2], isNot(hashes[1]));

        // Crossing into another segment updates its animated height. A single
        // interval stays reused until the pointer actually leaves the track.
        await pointer.moveTo(at(.18));
        await tester.pumpAndSettle();
        expect(find.text('0:21'), findsOneWidget);
        final crossed = replacements(previous, trackLayers());
        expect(crossed, segmented || stock ? expectedLayers : 0);
        previous = trackLayers();
        await capture();

        accent.value = Colors.orange;
        await tester.pumpAndSettle();
        expect(replacements(previous, trackLayers()), expectedLayers);
        final fill = find.descendant(
          of: _seekBar,
          matching: find.byWidgetPredicate(
            (widget) => widget is ColoredBox && widget.color == Colors.orange,
          ),
        );
        expect(fill, findsWidgets);
        previous = trackLayers();
        await capture();

        await pointer.removePointer();
        await tester.pumpAndSettle();
        expect(find.text('0:21'), findsNothing);
        final exited = replacements(previous, trackLayers());
        expect(exited, expectedLayers);
        await tester.tapAt(at(.35));
        await tester.pumpAndSettle();
        expect(controller.seeks.single.inMilliseconds, closeTo(42000, 3));
        expect(tester.getRect(_seekTrack), track);
        expect(tester.takeException(), isNull);
        await capture();
        debugPrint(
          'PLAYBACK_RESUME09 segmented=$segmented replaced=$replaced '
          'crossed=$crossed exited=$exited rgba=${hashes.join(',')}',
        );
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        accent.dispose();
        await player.dispose();
      }
    });
  }

  testWidgets('hidden VideoView clock catches up and switches to MediaKit', (
    tester,
  ) async {
    final source = _FixtureMediaKit()..tick(1000);
    final player = mk.Player(platformPlayer: source);
    final videoView = _FixtureVideoView()..tick(5100, durationMs: 29000);
    final controller = _Controller();
    try {
      await _mount(tester, player, controller, videoView: videoView);
      await tester.tapAt(_showPoint);
      await tester.pumpAndSettle();
      final mediaKitState = tester.state(_seekBar);
      expect(find.text('0:01 / 0:18'), findsOneWidget);
      controller.useVideoView(true);
      await tester.pumpAndSettle();
      expect(find.text('0:05 / 0:29'), findsOneWidget);
      expect(videoView.position.listeners.length, 1);
      expect(videoView.mediaInfo.listeners.length, 2);
      expect(
        identical(tester.state(_seekBar), mediaKitState),
        isFalse,
        reason: 'Changing engine retains the previous gesture reset.',
      );

      await tester.tapAt(_hidePoint);
      await tester.pumpAndSettle();
      expect(videoView.position.listeners, isEmpty);
      expect(videoView.mediaInfo.listeners.length, 1);
      final work = await _clockWork(tester, (i) {
        videoView.tick(7000 + i * 500, durationMs: 36000 + i * 600);
        source.tick(
          4000 + i * 300,
          durationMs: 19000 + i * 400,
          bufferMs: 5500 + i * 120,
        );
      }, 12);
      final gestures = ProviderScope.containerOf(
        tester.element(find.byType(AnimeWitcherPlayerControls)),
      ).read(playerGestureHandlerProvider.notifier);
      expect(
        gestures.getPosition?.call(),
        Duration(milliseconds: videoView.position.value),
        reason: 'Gesture seed reads the active backend even while hidden.',
      );

      await tester.tapAt(_showPoint);
      await tester.pumpAndSettle();
      expect(find.text('0:12 / 0:42'), findsOneWidget);
      expect(videoView.position.listeners.length, 1);
      expect(videoView.mediaInfo.listeners.length, 2);

      // Switching backends while hidden still attaches only on reveal.
      await tester.tapAt(_hidePoint);
      await tester.pumpAndSettle();
      controller.useVideoView(false);
      await tester.pumpAndSettle();
      expect(videoView.position.listeners, isEmpty);
      // Hidden but *active* native playback needs one metadata listener.
      // An inactive backend needs none, and must still resume correctly.
      expect(videoView.mediaInfo.listeners, isEmpty);
      expect(videoView.videoSize.listeners, isEmpty);
      videoView.tick(7600, durationMs: 69000);
      await tester.tapAt(_showPoint);
      await tester.pumpAndSettle();
      expect(find.text('0:07 / 0:23'), findsOneWidget);
      expect(gestures.getPosition?.call(), source.state.position);

      // Interrupt a fade-out and verify the clock stays live on reveal.
      await tester.tapAt(_hidePoint);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(_showPoint);
      await tester.pumpAndSettle();
      source.tick(9200);
      await tester.idle(); // Deliver broadcasts before the UI frame.
      await tester.pump();
      expect(find.text('0:09 / 0:23'), findsOneWidget);
      controller.useVideoView(true);
      await tester.pumpAndSettle();
      expect(find.text('0:07 / 1:09'), findsOneWidget);
      expect(videoView.mediaInfo.listeners.length, 2);
      expect(work, (
        scheduled: 0,
        seekBuilds: 0,
      ), reason: 'Settled hidden VideoView clock must not drive frames.');
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      videoView.dispose();
      await player.dispose();
    }
  });

  testWidgets('visible clock moves its playhead without rebuilding the track', (
    tester,
  ) async {
    final source = _FixtureMediaKit()
      ..tick(3000, durationMs: 120000, bufferMs: 42000);
    final player = mk.Player(platformPlayer: source);
    final key = GlobalKey();
    final controller = _Controller(
      segments: [
        SkipSegment(startTime: 15, endTime: 27, type: SkipType.intro),
        SkipSegment(startTime: 31.5, endTime: 35.8, type: SkipType.recap),
        SkipSegment(startTime: 100, endTime: 120, type: SkipType.outro),
      ],
    );
    final previousHook = debugOnRebuildDirtyWidget;
    try {
      await _mount(tester, player, controller, paintBoundaryKey: key);
      await tester.tapAt(_showPoint);
      await tester.pumpAndSettle();
      final track = tester.getRect(_seekTrack);
      final state = tester.state(_seekBar);
      final theme = Theme.of(tester.element(_seekBar)).colorScheme;
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(key),
      );
      expect(find.text('0:03 / 2:00'), findsOneWidget);

      // Large deliberate jumps provide unambiguous played, buffered and
      // untouched pixel samples without rounding at an interval boundary.
      Future<void> paintAt(int ms, int bufferMs) async {
        source.tick(ms, bufferMs: bufferMs);
        await tester.idle();
        await tester.pump();
        final shot = boundary.toImageSync();
        try {
          final data = await tester.runAsync(
            () => shot.toByteData(format: ui.ImageByteFormat.rawRgba),
          );
          expect(data, isNotNull);
          final centerY = boundary.globalToLocal(track.center).dy.round();
          final trackOrigin = boundary.globalToLocal(track.topLeft).dx;
          Color sample(double ratio, {int dy = 0}) {
            final x = (trackOrigin + track.width * ratio).round();
            final offset = (shot.width * (centerY + dy) + x) * 4;
            return Color.fromARGB(
              data!.getUint8(offset + 3),
              data.getUint8(offset),
              data.getUint8(offset + 1),
              data.getUint8(offset + 2),
            );
          }

          // 4 px from the centre is outside the bar (5 px) but within the
          // 14 px circular playhead. Verify both positions on the real track.
          expect(sample(ms / 120000, dy: 4), theme.primary);
          expect(sample(0.12), theme.primary);
          expect(sample(0.45), isNot(sample(0.93)));
        } finally {
          shot.dispose();
        }
      }

      await paintAt(42000, 68000);
      await paintAt(64000, 88000);
      expect(find.text('1:04 / 2:00'), findsOneWidget);
      expect(tester.getRect(_seekTrack), track);

      source.tick(3000, bufferMs: 43000);
      await tester.idle();
      await tester.pump();
      var seekBuilds = 0;
      var labelBuilds = 0;
      debugOnRebuildDirtyWidget = (element, built) {
        previousHook?.call(element, built);
        if (element.widget.runtimeType.toString() == '_SeekBar') seekBuilds++;
        if (element.widget case Text(data: final String text)
            when text.endsWith(' / 2:00')) {
          labelBuilds++;
        }
      };
      final before = source.deliveries;
      for (var i = 1; i <= 96; i++) {
        source.tick(3000 + i * 33, bufferMs: 43000 + i * 25);
        await tester.idle();
        await tester.pump();
      }
      debugOnRebuildDirtyWidget = previousHook;
      final after = source.deliveries;
      expect(after.position - before.position, 192);
      expect(after.buffer - before.buffer, 96);
      expect(seekBuilds, 0);
      expect(labelBuilds, 3);
      expect(find.text('0:06 / 2:00'), findsOneWidget);

      await tester.tap(find.text('0:06 / 2:00'));
      await tester.pumpAndSettle();
      expect(find.text('-1:53 / 2:00'), findsOneWidget);
      source.tick(7001, bufferMs: 46000);
      await tester.idle();
      await tester.pump();
      expect(find.text('-1:52 / 2:00'), findsOneWidget);

      await tester.tapAt(
        Offset(track.left + track.width * .55, track.center.dy),
      );
      await tester.pump();
      expect(controller.seeks.single.inMilliseconds, closeTo(66000, 2));
      expect(tester.state(_seekBar), same(state));
    } finally {
      debugOnRebuildDirtyWidget = previousHook;
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  });

  testWidgets('Arabic controls reuse chrome on unrelated preference changes', (
    tester,
  ) async {
    final source = _FixtureMediaKit()
      ..tick(3000, durationMs: 120000, bufferMs: 42000);
    final player = mk.Player(platformPlayer: source);
    final imageKey = GlobalKey();
    final controller = _Controller();
    var backs = 0;

    try {
      await _mount(
        tester,
        player,
        controller,
        paintBoundaryKey: imageKey,
        onBack: () => backs++,
      );
      await tester.tapAt(_showPoint);
      await tester.pumpAndSettle();
      final controls = find.byType(AnimeWitcherPlayerControls);
      final settings = ProviderScope.containerOf(
        tester.element(controls),
      ).read(playerSettingsProvider.notifier) as _Settings;
      final top = find.byType(PlayerTopBar);
      final bottom = find.byType(PlayerBottomBar);
      final panel = find.byType(PlayerSettingsPanel);
      final speedTab = find.text('السرعة');
      final gear = find.byKey(const ValueKey<String>('playerSettingsButton'));
      expect(gear, findsOneWidget);
      expect(AppLocalizations.of(tester.element(controls))!.localeName, 'ar');

      Future<String> shot() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(imageKey),
        );
        final image = boundary.toImageSync();
        try {
          final rgba = await tester.runAsync(
            () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
          );
          return sha256.convert(rgba!.buffer.asUint8List()).toString();
        } finally {
          image.dispose();
        }
      }

      await tester.tap(gear);
      await tester.pumpAndSettle();
      expect(speedTab, findsOneWidget);
      await tester.tap(speedTab);
      await tester.pumpAndSettle();
      expect(find.text('1x'), findsOneWidget);
      final hashes = [await shot()];
      final panelBounds = tester.getRect(panel);
      final replaces = [0, 0, 0];
      final probes = [top, bottom, panel];
      for (var i = 1; i <= 8; i++) {
        final before = [for (final probe in probes) tester.widget(probe)];
        settings.change(
          subtitleSize: 22 + i.toDouble(),
          preferredPlayer: i.isOdd ? 'mpv' : 'vlc',
        );
        await tester.pump(const Duration(milliseconds: 16));
        for (var j = 0; j < probes.length; j++) {
          if (!identical(before[j], tester.widget(probes[j]))) replaces[j]++;
        }
        expect(tester.getRect(panel), panelBounds);
      }
      hashes.add(await shot());
      expect(hashes.last, hashes.first);
      expect(replaces, [0, 0, 0]);

      // Speed still applies through the same request and updates selection.
      await tester.tap(find.text('1.5x'));
      await tester.pumpAndSettle();
      expect(controller.speedWrites, [(1.5, true)]);
      expect(tester.widget<PlayerSettingsPanel>(panel).speed, 1.5);
      hashes.add(await shot());

      // A relevant persisted setting still hides the speed tab, and showing
      // it again exposes the same speed through the existing panel.
      settings.change(showPlaybackSpeed: false);
      await tester.pumpAndSettle();
      expect(speedTab, findsNothing);
      settings.change(showPlaybackSpeed: true, seekDuration: 15);
      await tester.pumpAndSettle();
      expect(speedTab, findsOneWidget);
      expect(tester.widget<PlayerSettingsPanel>(panel).speed, 1.5);
      expect(find.byTooltip('تقديم 15 ثوانٍ'), findsOneWidget);
      hashes.add(await shot());

      // Opening a source replaces the chrome with the loading variant.
      controller.phase(
        const PlaybackUiPhase(
          kind: PlaybackUiPhaseKind.openingSource,
          fullscreenBlocking: true,
        ),
      );
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsWidgets);
      expect(panel, findsNothing);
      // Back in the loading view still reaches the caller's same handler.
      tester.widget<PlayerTopBar>(top).onBack!.call();
      expect(backs, 1);
      controller.phase(const PlaybackUiPhase(kind: PlaybackUiPhaseKind.idle));
      await tester.pumpAndSettle();
      expect(panel, findsOneWidget);
      expect(tester.takeException(), isNull);
      debugPrint(
        'C23_PLAYER_PREFS replacements=${replaces.join('/')} rgba=${hashes.join(',')}',
      );
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  });

  testWidgets('subtitle inventory does not redraw Arabic player chrome', (
    tester,
  ) async {
    final mediaKit = _FixtureMediaKit()..tick(3100, durationMs: 24000);
    final player = mk.Player(platformPlayer: mediaKit);
    final videoView = _FixtureVideoView()..tick(8200, durationMs: 26000);
    final controller = _Controller();
    final boundaryKey = GlobalKey();
    var backs = 0;

    Future<String> shot() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(boundaryKey),
      );
      final image = boundary.toImageSync();
      try {
        final rgba = await tester.runAsync(
          () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
        );
        return sha256.convert(rgba!.buffer.asUint8List()).toString();
      } finally {
        image.dispose();
      }
    }

    try {
      final controls = find.byType(AnimeWitcherPlayerControls);
      final top = find.byType(PlayerTopBar);
      final bottom = find.byType(PlayerBottomBar);
      await _mount(
        tester,
        player,
        controller,
        videoView: videoView,
        paintBoundaryKey: boundaryKey,
        onBack: () => backs++,
        tv: true,
      );
      final context = tester.element(controls);
      final container = ProviderScope.containerOf(context);
      expect(AppLocalizations.of(context)!.localeName, 'ar');
      expect(
        Directionality.of(tester.element(find.byType(PlayerLtr))),
        TextDirection.rtl,
      );
      expect(Directionality.of(context), TextDirection.ltr);
      expect(tester.widget<PlayerTopBar>(top).isTv, isTrue);

      final counts = <int>[];
      final hashes = <String>[];
      for (final adaptive in [false, true]) {
        // Separate metadata-only notifications from a real backend/source
        // transition: the latter must still redraw and take the new clock.
        final source = StreamResult(
          url: adaptive
              ? 'https://fixture.test/adaptive.m3u8'
              : 'https://fixture.test/main.mp4',
          source: adaptive ? 'Adaptive' : 'File',
        );
        controller.publishSource(source);
        controller.useVideoView(adaptive);
        await tester.pumpAndSettle();
        expect(
          container.read(playerControllerProvider).currentStream,
          same(source),
        );
        final clock = adaptive ? '0:08 / 0:26' : '0:03 / 0:24';
        expect(find.text(clock), findsOneWidget);
        final focus = FocusManager.instance.primaryFocus;
        final rgba = await shot();
        hashes.add(rgba);
        var replacements = 0;
        for (var i = 0; i < 8; i++) {
          final previous = [tester.widget(top), tester.widget(bottom)];
          final inventory = [
            for (final language in ['ar', 'ja', 'en'])
              SubtitleFile(
                url: 'https://fixture.test/${source.source}/$i/$language.vtt',
                label: language,
                lang: language,
              ),
          ];
          controller.publishSubtitleInventory(inventory);
          await tester.pump();
          final selected = container.read(playerControllerProvider);
          expect(selected.currentStream, same(source));
          expect(selected.externalSubtitles, same(inventory));
          expect(FocusManager.instance.primaryFocus, same(focus));
          if (!identical(previous[0], tester.widget(top))) replacements++;
          if (!identical(previous[1], tester.widget(bottom))) replacements++;
        }
        counts.add(replacements);
        expect(await shot(), rgba);
        expect(find.text(clock), findsOneWidget);
      }

      // The real controls still place the Back button in the D-pad focus
      // chain, and keyboard activation calls the same route callback.
      final backNode = tester.widget<PlayerTopBar>(top).backFocusNode!;
      backNode.requestFocus();
      await tester.pumpAndSettle();
      expect(backNode.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(backs, 1);
      debugPrint(
        'C25_TRACK_CHROME replacements=$counts rgba=${hashes.join(",")}',
      );
      const stock = bool.fromEnvironment('C25_STOCK');
      expect(counts, stock ? [16, 16] : [0, 0]);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  });

  testWidgets('paused metadata reuses its exact trailing show deadline', (
    tester,
  ) async {
    final source = _FixtureMediaKit();
    final player = mk.Player(platformPlayer: source);
    final controller = _Controller(
      multimediaItem: MultimediaItem(
        title: 'Paused synopsis fixture',
        url: 'local:pause',
        posterUrl: '',
      ),
    );
    final scrim = find.byType(PlayerMetadataScrim);
    final title = find.descendant(
      of: scrim,
      matching: find.text('Paused synopsis fixture'),
    );
    try {
      await _mount(tester, player, controller);
      source.setPlaying(false);
      await tester.idle();
      await tester.pump();
      expect(title, findsNothing);
      final state = tester.state<PlayerMetadataScrimState>(scrim);
      final allocations = <Duration>[];
      await runZoned(
        () async {
          for (var i = 0; i < 20; i++) {
            await tester.pump(const Duration(milliseconds: 10));
            state.resetSchedule();
          }
          await tester.pump(const Duration(milliseconds: 7999));
          expect(title, findsNothing);
          await tester.pump(const Duration(milliseconds: 1));
          await tester.pumpAndSettle();
          expect(title, findsOneWidget);
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, delay, callback) {
            if (delay == const Duration(seconds: 8) ||
                delay == const Duration(milliseconds: 200)) {
              allocations.add(delay);
            }
            return parent.createTimer(zone, delay, callback);
          },
        ),
      );
      // The initial real pause happened outside the recording zone, so
      // count only the repeated resets. Candidate rearm may belong to the
      // original timer's zone, not the zone issuing resetSchedule.
      final fullDelay = allocations.where((d) => d.inSeconds == 8).length;
      debugPrintSynchronously('PLAYBACK0914_SCRIM_FULL_TIMERS $fullDelay');
      source.setPlaying(true);
      await tester.idle();
      await tester.pumpAndSettle();
      expect(title, findsNothing);
      source.setPlaying(false);
      await tester.idle();
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 9));
      expect(fullDelay, 0);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  });

  testWidgets('paused player metadata reuses rendered content', (tester) async {
    final source = _FixtureMediaKit();
    final player = mk.Player(platformPlayer: source);
    final tags = [
      'Drama',
      'Adventure',
      'Fantasy',
      'Action',
      'Comedy',
      'Sci-fi',
    ];
    final controller = _Controller(
      multimediaItem: MultimediaItem(
        title: 'Offline painted metadata',
        url: 'local:show',
        posterUrl: '',
        logoUrl: '',
        description: '  A synopsis with surrounding whitespace.  ',
        contentType: MultimediaContentType.anime,
        tags: tags,
        year: 2020,
        score: 7.5,
      ),
      currentEpisode: Episode(
        name: 'Numbered episode',
        url: 'local:ep2',
        season: 1,
        episode: 2,
      ),
    );
    final paintKey = GlobalKey();
    final scrim = find.byType(PlayerMetadataScrim);
    Finder textInScrim(String value) =>
        find.descendant(of: scrim, matching: find.text(value));
    final title = textInScrim('Offline painted metadata');
    const metadataPrefix = 'Drama, Adventure, Fantasy, Action, Comedy, Sci-fi';
    const plotText = 'A synopsis with surrounding whitespace.';
    final initialMeta = textInScrim(
      '$metadataPrefix  •  2020  •  S1:E2  •  ⭐ 7.5',
    );
    final plot = textInScrim(plotText);
    var backs = 0;

    Future<String> shot() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(paintKey),
      );
      final image = boundary.toImageSync();
      try {
        final rgba = await tester.runAsync(
          () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
        );
        return sha256.convert(rgba!.buffer.asUint8List()).toString();
      } finally {
        image.dispose();
      }
    }

    try {
      await _mount(
        tester,
        player,
        controller,
        paintBoundaryKey: paintKey,
        onBack: () => backs++,
      );
      final controls = find.byType(AnimeWitcherPlayerControls);
      expect(AppLocalizations.of(tester.element(controls))!.localeName, 'ar');
      await tester.pump(const Duration(seconds: 9));
      expect(title, findsNothing);
      source.setPlaying(false);
      await tester.idle();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 7999));
      expect(title, findsNothing);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pumpAndSettle();
      expect(title, findsOneWidget);
      expect(initialMeta, findsOneWidget);
      expect(plot, findsOneWidget);
      expect(tester.widget<Text>(title).textDirection, TextDirection.ltr);
      final probes = [title, initialMeta, plot];
      final rects = [for (final probe in probes) tester.getRect(probe)];
      final hashes = [await shot()];
      final settings = ProviderScope.containerOf(
        tester.element(controls),
      ).read(playerSettingsProvider.notifier) as _Settings;
      final animationFinder = find.descendant(
        of: scrim,
        matching: find.byType(AnimatedBuilder),
      ).first;
      final wrappers = Set<Listenable>.identity()
        ..add(tester.widget<AnimatedBuilder>(animationFinder).listenable);
      final replacements = [0, 0, 0];
      for (var i = 1; i <= 8; i++) {
        final before = [for (final probe in probes) tester.widget(probe)];
        final oldScrim = tester.widget(scrim);
        settings.change(seekDuration: 10 + i);
        await controller.setPlaybackSpeed(1 + i / 10);
        await tester.pump(const Duration(milliseconds: 16));
        expect(identical(oldScrim, tester.widget(scrim)), isFalse);
        wrappers.add(tester.widget<AnimatedBuilder>(animationFinder).listenable);
        for (var j = 0; j < probes.length; j++) {
          if (!identical(before[j], tester.widget(probes[j]))) {
            replacements[j]++;
          }
          expect(tester.getRect(probes[j]), rects[j]);
        }
      }
      hashes.add(await shot());
      expect(hashes.last, hashes.first);
      debugPrint('PLAYBACK0879_SCRIM_ANIMATION_WRAPPERS ${wrappers.length}');
      expect(wrappers, hasLength(1));
      expect(replacements, [0, 0, 0]);

      // The item owns a mutable tag list: even an in-place edit must refresh.
      tags[0] = 'Mystery';
      await controller.setPlaybackSpeed(2);
      await tester.pump();
      const editedTags = 'Mystery, Adventure, Fantasy, Action, Comedy, Sci-fi';
      final retagged = textInScrim('$editedTags  •  2020  •  S1:E2  •  ⭐ 7.5');
      expect(initialMeta, findsNothing);
      expect(retagged, findsOneWidget);
      hashes.add(await shot());

      controller.changeEpisode(
        Episode(name: 'مترجم', url: 'local:special', serverName: 'مترجم'),
      );
      await tester.pump();
      final newMeta = textInScrim('$editedTags  •  2020  •  مترجم  •  ⭐ 7.5');
      expect(retagged, findsNothing);
      expect(newMeta, findsOneWidget);
      hashes.add(await shot());

      source.setPlaying(true);
      await tester.idle();
      await tester.pump();
      await tester.pumpAndSettle();
      final retainedAfterResume = newMeta.evaluate().length;
      if (retainedAfterResume > 0) {
        final fade = find.descendant(of: scrim, matching: find.byType(Opacity));
        expect(tester.widget<Opacity>(fade).opacity, 0);
      }
      expect(retainedAfterResume, 0);
      hashes.add(await shot());

      controller.phase(
        const PlaybackUiPhase(
          kind: PlaybackUiPhaseKind.openingSource,
          fullscreenBlocking: true,
        ),
      );
      await tester.pump();
      expect(scrim, findsNothing);
      expect(find.byType(CircularProgressIndicator), findsWidgets);
      tester.widget<PlayerTopBar>(find.byType(PlayerTopBar)).onBack!.call();
      expect(backs, 1);
      expect(tester.takeException(), isNull);
      debugPrint(
        'C24_PLAYER_INFO replacements=${replacements.join('/')} retained=$retainedAfterResume rgba=${hashes.join(',')}',
      );
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  });

  testWidgets('position and buffer invalidate only their played track parts', (
    tester,
  ) async {
    const stock = bool.fromEnvironment('PLAYBACK_RESUME09_BASELINE');
    final source = _FixtureMediaKit()
      ..tick(3000, durationMs: 120000, bufferMs: 42000);
    final player = mk.Player(platformPlayer: source);
    final key = GlobalKey();
    final controller = _Controller(
      segments: [
        SkipSegment(startTime: 15, endTime: 27, type: SkipType.intro),
        SkipSegment(startTime: 31.5, endTime: 35.8, type: SkipType.recap),
        SkipSegment(startTime: 100, endTime: 120, type: SkipType.outro),
      ],
    );

    try {
      await _mount(tester, player, controller, paintBoundaryKey: key);
      await tester.tapAt(_showPoint);
      await tester.pumpAndSettle();
      final track = tester.getRect(_seekTrack);
      final seekState = tester.state(_seekBar);
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(key),
      );
      final theme = Theme.of(tester.element(_seekBar)).colorScheme;

      Future<({int played, int buffered, int thumb, int frames})> measure(
        void Function(int) tick, {
        List<int>? bufferedCounts,
        List<String>? frameHashes,
      }) async {
        final played = <RenderClipRRect>[];
        final buffered = <RenderClipRRect>[];
        final clips = find.descendant(
          of: _seekBar,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is ClipRRect &&
                widget.clipper.runtimeType.toString() == '_TimelineClipper',
          ),
        );
        for (final clip in clips.evaluate()) {
          final widget = clip.widget as ClipRRect;
          final renderObject = clip.renderObject as RenderClipRRect;
          final box = widget.child as ColoredBox;
          (box.color == Colors.white.withValues(alpha: 0.25)
                  ? buffered
                  : played)
              .add(renderObject);
        }
        expect(played.length, 6);
        expect(buffered.length, 6);
        final playheadOffset = tester.renderObject<RenderBox>(
          find.descendant(
            of: _seekBar,
            matching: find.byWidgetPredicate(
              (widget) => widget.runtimeType.toString() == '_PlayheadOffset',
            ),
          ),
        );

        var playedDirty = 0;
        var bufferedDirty = 0;
        var thumbDirty = 0;
        var frames = 0;
        for (var i = 1; i <= 18; i++) {
          expect(played.every((part) => !part.debugNeedsPaint), isTrue);
          expect(buffered.every((part) => !part.debugNeedsPaint), isTrue);
          expect(playheadOffset.debugNeedsPaint, isFalse, reason: 'tick $i');
          expect(tester.binding.hasScheduledFrame, isFalse);
          tick(i);
          await tester.idle();
          playedDirty += played.where((part) => part.debugNeedsPaint).length;
          final dirtyBufferClips =
              buffered.where((part) => part.debugNeedsPaint).length;
          bufferedDirty += dirtyBufferClips;
          bufferedCounts?.add(dirtyBufferClips);
          if (playheadOffset.debugNeedsPaint) thumbDirty++;
          if (tester.binding.hasScheduledFrame) frames++;
          await tester.pump();
          if (frameHashes != null) {
            final shot = boundary.toImageSync();
            try {
              final bytes = (await tester.runAsync(
                () => shot.toByteData(format: ui.ImageByteFormat.rawRgba),
              ))!;
              frameHashes.add(
                sha256
                    .convert(
                      bytes.buffer.asUint8List(
                        bytes.offsetInBytes,
                        bytes.lengthInBytes,
                      ),
                    )
                    .toString(),
              );
            } finally {
              shot.dispose();
            }
          }
        }
        return (
          played: playedDirty,
          buffered: bufferedDirty,
          thumb: thumbDirty,
          frames: frames,
        );
      }

      Color sample(ByteData rgba, ui.Image shot, double ratio, {int dy = 0}) {
        final center = boundary.globalToLocal(track.center);
        final start = boundary.globalToLocal(track.topLeft).dx;
        final x = (start + track.width * ratio).round();
        final offset = (shot.width * (center.dy.round() + dy) + x) * 4;
        return Color.fromARGB(
          rgba.getUint8(offset + 3),
          rgba.getUint8(offset),
          rgba.getUint8(offset + 1),
          rgba.getUint8(offset + 2),
        );
      }

      // The player is visible and advancing; the same render objects persist.
      final positionWork = await measure((i) => source.tick(42000 + i * 60));
      final bufferWork = await measure(
        (i) => source.tick(43080, bufferMs: 68000 + i * 60),
      );
      final frame = boundary.toImageSync();
      try {
        final rgba = (await tester.runAsync(
          () => frame.toByteData(format: ui.ImageByteFormat.rawRgba),
        ))!;
        expect(sample(rgba, frame, 43080 / 120000, dy: 4), theme.primary);
        expect(sample(rgba, frame, .12), theme.primary);
        expect(sample(rgba, frame, .45), isNot(sample(rgba, frame, .93)));
      } finally {
        frame.dispose();
      }
      expect(find.text('0:43 / 2:00'), findsOneWidget);

      final drag = await tester.startGesture(
        Offset(track.left + track.width * .43, track.center.dy),
      );
      await drag.moveBy(Offset(track.width * .06, 0));
      await tester.pumpAndSettle();
      await drag.moveBy(Offset(track.width * .06, 0));
      await tester.pumpAndSettle();
      final labels = find.descendant(
        of: find.byType(PlayerProgressBar),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Text && (widget.data?.endsWith(' / 2:00') ?? false),
        ),
      );
      final heldLabel = tester.widget<Text>(labels).data;
      final scrubWork = await measure((i) => source.tick(45000 + i * 60));
      expect(tester.widget<Text>(labels).data, heldLabel);
      expect(controller.seeks, isEmpty);

      // Buffer progress keeps invalidating only its own track during a scrub.
      final heldBufferCounts = <int>[];
      final heldBufferHashes = <String>[];
      final scrubBufferWork = await measure(
        (i) => source.tick(46080, bufferMs: 70000 + i * 50),
        bufferedCounts: heldBufferCounts,
        frameHashes: heldBufferHashes,
      );
      expect(heldBufferHashes, hasLength(18));
      expect(heldBufferHashes.first, isNot(heldBufferHashes.last));
      expect(tester.widget<Text>(labels).data, heldLabel);
      await drag.up();
      await tester.pumpAndSettle();
      expect(controller.seeks.single.inMilliseconds, closeTo(66000, 3));
      expect(tester.widget<Text>(labels).data, '0:46 / 2:00');
      expect(tester.state(_seekBar), same(seekState));
      expect(tester.getRect(_seekTrack), track);
      debugPrint(
        'C27 checked player clip invalidations: '
        'position=$positionWork buffer=$bufferWork '
        'heldPosition=$scrubWork heldBuffer=$scrubBufferWork',
      );
      // The first seek sample fills four additional intervals across the jump.
      expect(positionWork, (played: 22, buffered: 0, thumb: 18, frames: 18));
      expect(bufferWork, (played: 0, buffered: 18, thumb: 0, frames: 18));
      expect(scrubWork, (played: 0, buffered: 0, thumb: 0, frames: 0));
      // Stock recreates the clip widgets but retains their RenderObjects.
      // Their cold clippers conservatively invalidate all six parts on the
      // first sample. Reuse preserves known widths, so only the moving clip
      // is dirty for every sample; every changing buffer frame still paints.
      expect(heldBufferCounts, [stock ? 6 : 1, ...List.filled(17, 1)]);
      expect(
        scrubBufferWork,
        (played: 0, buffered: stock ? 23 : 18, thumb: 0, frames: 18),
      );
      debugPrint(
        'PLAYBACK_RESUME09_HELD buffered=${heldBufferCounts.join(',')} '
        'rgba=${heldBufferHashes.join(',')}',
      );
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  });

  for (final videoView in [false, true]) {
    final backend = videoView ? 'VideoView' : 'MediaKit';
    testWidgets('empty buffer fills stay idle and recover on $backend', (
      tester,
    ) async {
      const stock = bool.fromEnvironment('PLAYBACK_RESUME08_BASELINE');
      final source = _FixtureMediaKit()..tick(1000, durationMs: 0, bufferMs: 0);
      final player = mk.Player(platformPlayer: source);
      final native = videoView ? (_FixtureVideoView()..tick(1000)) : null;
      final controller = _Controller(initialVideoView: videoView);
      final key = GlobalKey();
      final hashes = <String>[];

      final bufferClip = find.descendant(
        of: _seekBar,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is ClipRRect &&
              widget.clipper.runtimeType.toString() == '_TimelineClipper' &&
              (widget.child! as ColoredBox).color ==
                  Colors.white.withValues(alpha: .25),
        ),
      );
      double bufferFraction() {
        final size = tester.getSize(bufferClip);
        final clipper = tester.widget<ClipRRect>(bufferClip).clipper!;
        return clipper.getClip(size).width / size.width;
      }

      ValueNotifier<Duration>? signal() {
        // The public fields on this private geometry expose the real clock
        // notifier without adding a production-only test seam.
        final dynamic bar = tester.widget(_seekBar);
        final signals =
            bar.signals
                as ({
                  ValueListenable<Duration> position,
                  ValueListenable<Duration>? buffer,
                });
        return signals.buffer as ValueNotifier<Duration>?;
      }

      bool listening(ValueNotifier<Duration>? notifier) {
        // ignore: invalid_use_of_protected_member
        return notifier?.hasListeners ?? false;
      }

      Future<void> capture() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(key),
        );
        final image = boundary.toImageSync();
        try {
          final bytes = (await tester.runAsync(
            () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
          ))!;
          hashes.add(
            sha256
                .convert(
                  bytes.buffer.asUint8List(
                    bytes.offsetInBytes,
                    bytes.lengthInBytes,
                  ),
                )
                .toString(),
          );
        } finally {
          image.dispose();
        }
      }

      try {
        await _mount(
          tester,
          player,
          controller,
          videoView: native,
          paintBoundaryKey: key,
        );
        await tester.tapAt(_showPoint);
        await tester.pumpAndSettle();
        expect(find.text('0:01 / 0:00'), findsOneWidget);
        final idleSignal = signal();
        expect(idleSignal == null, videoView && !stock);
        expect(listening(idleSignal), stock);
        expect(bufferFraction(), 0);
        await capture();

        final eventsBefore = source.bufferEvents.deliveries;
        for (var i = 1; i <= 24; i++) {
          source.tick(1000, bufferMs: i * 175);
          await tester.idle();
          expect(tester.binding.hasScheduledFrame, isFalse);
          await tester.pump();
        }
        expect(
          source.bufferEvents.deliveries - eventsBefore,
          videoView ? 0 : 24,
        );
        expect(
          idleSignal?.value,
          videoView
              ? (stock ? Duration.zero : null)
              : const Duration(milliseconds: 4200),
        );
        await capture();
        expect(hashes[1], hashes[0]);

        // Opening a VOD timeline without a new backend buffer event must
        // recover the most recent snapshot and start repainting normally.
        if (native != null) {
          native.tick(1000, durationMs: 12000);
        } else {
          source.tick(1000, durationMs: 12000);
        }
        await tester.pumpAndSettle();
        expect(find.text('0:01 / 0:12'), findsOneWidget);
        expect(identical(signal(), idleSignal), isTrue);
        expect(listening(signal()), !videoView || stock);
        expect(bufferFraction(), closeTo(videoView ? 0 : .35, 1e-9));
        await capture();
        final smallControlBefore = source.bufferEvents.deliveries;
        source.tick(1000, bufferMs: 6000);
        await tester.idle();
        await tester.pump();
        expect(
          source.bufferEvents.deliveries - smallControlBefore,
          videoView ? 0 : 1,
        );
        expect(bufferFraction(), closeTo(videoView ? 0 : .5, 1e-9));
        await capture();
        expect(hashes[3] == hashes[2], videoView);

        // A later engine duration reset detaches the useless listeners,
        // without discarding the last MediaKit progress or the seek surface.
        if (native != null) {
          native.tick(1000, durationMs: 0);
        } else {
          source.tick(1000, durationMs: 0);
        }
        await tester.pumpAndSettle();
        expect(find.text('0:01 / 0:00'), findsOneWidget);
        expect(listening(signal()), stock);
        expect(bufferFraction(), 0);
        await capture();
        expect(hashes[4], hashes[0]);
        expect(controller.seeks, isEmpty);
        expect(tester.takeException(), isNull);
        debugPrint(
          'PLAYBACK_RESUME08 $backend notifier=${idleSignal != null} '
          'idleListening=$stock rgba=${hashes.join(',')}',
        );
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
      }
    });
  }

  for (final useVideoView in [false, true]) {
    final backend = useVideoView ? 'VideoView' : 'MediaKit';
    testWidgets('Arabic saturated seek fills stay clean on $backend', (
      tester,
    ) async {
      final mkBackend = _FixtureMediaKit()
        ..tick(3000, durationMs: 120000, bufferMs: 42000);
      final player = mk.Player(platformPlayer: mkBackend);
      final vvBackend = useVideoView
          ? (_FixtureVideoView()..tick(3000, durationMs: 120000))
          : null;
      final controller = _Controller(
        initialVideoView: useVideoView,
        segments: [
          SkipSegment(startTime: 15, endTime: 27, type: SkipType.intro),
          SkipSegment(startTime: 31.5, endTime: 35.8, type: SkipType.recap),
          SkipSegment(startTime: 100, endTime: 120, type: SkipType.outro),
        ],
      );
      final key = GlobalKey();
      var backs = 0;

      void tick(int ms, {int? durationMs, int? bufferMs}) {
        if (vvBackend != null) {
          vvBackend.tick(ms, durationMs: durationMs);
        } else {
          mkBackend.tick(ms, durationMs: durationMs, bufferMs: bufferMs);
        }
      }

      Future<String> shot() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(key),
        );
        final image = boundary.toImageSync();
        try {
          final data = (await tester.runAsync(
            () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
          ))!;
          return sha256
              .convert(
                data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
              )
              .toString();
        } finally {
          image.dispose();
        }
      }

      try {
        await _mount(
          tester,
          player,
          controller,
          videoView: vvBackend,
          paintBoundaryKey: key,
          onBack: () => backs++,
        );
        final controls = find.byType(AnimeWitcherPlayerControls);
        final l10n = AppLocalizations.of(tester.element(controls))!;
        expect(l10n.localeName, 'ar');
        await tester.tapAt(_showPoint);
        await tester.pumpAndSettle();
        expect(find.text('0:03 / 2:00'), findsOneWidget);
        final hashes = [await shot()];
        final playedFills = find.descendant(
          of: _seekBar,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is ClipRRect &&
                widget.clipper.runtimeType.toString() == '_TimelineClipper' &&
                (widget.child! as ColoredBox).color !=
                    Colors.white.withValues(alpha: .25),
          ),
        );
        final clips = tester
            .renderObjectList<RenderClipRRect>(playedFills)
            .toList(growable: false);
        expect(clips.length, 6);
        var invalidated = 0;
        for (var i = 1; i <= 18; i++) {
          expect(clips.every((clip) => !clip.debugNeedsPaint), isTrue);
          tick(3000 + 83 * i);
          await tester.idle();
          invalidated += clips.where((clip) => clip.debugNeedsPaint).length;
          await tester.pump();
        }
        expect(invalidated, 18);
        expect(find.text('0:04 / 2:00'), findsOneWidget);
        hashes.add(await shot());

        // Several backend samples can arrive before Flutter paints a frame.
        // The moving clip must paint its final (not first) fractional width.
        for (var i = 1; i <= 12; i++) {
          tick(4499 + 9 * i);
          await tester.idle();
        }
        final burstDirty = clips.where((clip) => clip.debugNeedsPaint).length;
        expect(burstDirty, 1);
        await tester.pump();
        hashes.add(await shot());

        // Cross a segment boundary in both directions, keeping the exact
        // fractional geometry, then activate the actual localized skip pill.
        final skip = find.byType(SkipPill);
        tick(14999, bufferMs: 56531);
        await tester.idle();
        await tester.pumpAndSettle();
        expect(skip, findsNothing);
        hashes.add(await shot());

        tick(15000, bufferMs: 56545);
        await tester.idle();
        await tester.pumpAndSettle();
        expect(find.text(l10n.skipIntro), findsOneWidget);
        hashes.add(await shot());

        tick(14997, bufferMs: 56548);
        await tester.idle();
        await tester.pumpAndSettle();
        expect(skip, findsNothing);
        hashes.add(await shot());

        tick(31505, bufferMs: 70283);
        await tester.idle();
        await tester.pumpAndSettle();
        expect(find.text(l10n.skipRecap), findsOneWidget);
        final skipFocus = tester.widget<SkipPill>(skip).focusNode;
        skipFocus.requestFocus();
        await tester.pumpAndSettle();
        expect(skipFocus.hasFocus, isTrue);
        hashes.add(await shot());
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(controller.seeks, [const Duration(milliseconds: 35800)]);
        await tester.pump(const Duration(milliseconds: 2001));
        tick(46017, durationMs: 121000, bufferMs: 72781);
        await tester.idle();
        await tester.pumpAndSettle();
        expect(skip, findsNothing);
        expect(find.text('0:46 / 2:01'), findsOneWidget);
        expect(skipFocus.hasFocus, isFalse);
        hashes.add(await shot());

        // The native engine can keep reporting wall-clock samples after the seek
        // track has reached its current duration. Within the same text second, no
        // playhead, fill, or readout pixels change until the clock re-enters range.
        const lowerBound = 0;
        const upperBound = 121000;
        final thumb = tester.renderObject<RenderBox>(
          find.descendant(
            of: _seekBar,
            matching: find.byWidgetPredicate(
              (widget) => widget.runtimeType.toString() == '_PlayheadOffset',
            ),
          ),
        );
        final endpointFrames = <(int, int)>[];
        for (final (endpoint, delta, label, retreat) in [
          (lowerBound, -24, '0:00 / 2:01', 600),
          (upperBound, 24, '2:01 / 2:01', upperBound - 420),
        ]) {
          tick(endpoint);
          await tester.idle();
          await tester.pumpAndSettle();
          expect(find.text(label), findsOneWidget);
          final unchangedFrame = await shot();
          var thumbDirty = 0;
          var scheduled = 0;
          for (var i = 1; i <= 18; i++) {
            expect(thumb.debugNeedsPaint, isFalse);
            expect(tester.binding.hasScheduledFrame, isFalse);
            tick(endpoint + i * delta);
            await tester.idle();
            if (thumb.debugNeedsPaint) thumbDirty++;
            if (tester.binding.hasScheduledFrame) scheduled++;
            await tester.pump();
          }
          expect(find.text(label), findsOneWidget);
          expect(await shot(), unchangedFrame);
          endpointFrames.add((thumbDirty, scheduled));

          tick(retreat);
          await tester.idle();
          expect(thumb.debugNeedsPaint, isTrue);
          await tester.pumpAndSettle();
          expect(await shot(), isNot(unchangedFrame));
        }
        const stock = bool.fromEnvironment('PLAYBACK_RESUME02_BASELINE');
        debugPrintSynchronously(
          'PLAYBACK_RESUME02 $backend endpointFrames=$endpointFrames',
        );
        expect(endpointFrames, List.filled(2, stock ? (18, 18) : (0, 0)));
        // Restore the normal seek fixture state before its tap/back assertions.
        tick(46017, bufferMs: 72781);
        await tester.idle();
        await tester.pumpAndSettle();

        final track = tester.getRect(_seekTrack);
        await tester.tapAt(
          Offset(track.left + track.width * .55, track.center.dy),
        );
        await tester.pump();
        expect(controller.seeks.length, 2);
        expect(controller.seeks.last.inMilliseconds, closeTo(66550, 3));
        tester.widget<PlayerTopBar>(find.byType(PlayerTopBar)).onBack!.call();
        expect(backs, 1);
        expect(tester.takeException(), isNull);
        debugPrint(
          'C27_TIMELINE $backend dirty=$invalidated rgba=${hashes.join(',')}',
        );
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
        vvBackend?.dispose();
      }
    });
  }

  testWidgets('TV seek steps and drag use the latest clock without relayout', (
    tester,
  ) async {
    final source = _FixtureMediaKit()
      ..tick(21030, durationMs: 120000, bufferMs: 50000);
    final player = mk.Player(platformPlayer: source);
    final controller = _Controller();
    final focus = FocusNode(debugLabel: 'test scrubber');
    var seekStarts = 0;
    var seekEnds = 0;
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            playerControllerProvider.overrideWith(() => controller),
            playerSettingsProvider.overrideWith(_Settings.new),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: PlayerLtr(
                child: PlayerProgressBar(
                  player: player,
                  isTv: true,
                  focusNode: focus,
                  onSeekStart: () => seekStarts++,
                  onSeekEnd: () => seekEnds++,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      focus.requestFocus();
      await tester.pumpAndSettle();
      expect(focus.hasFocus, isTrue);
      expect(find.text('0:21 / 2:00'), findsOneWidget);

      source.tick(22950);
      await tester.idle();
      await tester.pump();
      // The playback can advance again during the debounce without
      // overwriting the viewer's chosen target.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(find.text('0:52 / 2:00'), findsOneWidget);
      source.tick(23020);
      await tester.idle();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('0:52 / 2:00'), findsOneWidget);
      expect(controller.seeks, isEmpty);
      await tester.pump(const Duration(milliseconds: 301));
      expect(controller.seeks, [const Duration(milliseconds: 52950)]);
      expect(find.text('0:23 / 2:00'), findsOneWidget);
      expect((seekStarts, seekEnds), (1, 1));

      final rect = tester.getRect(_seekTrack);
      final drag = await tester.startGesture(
        Offset(rect.left + rect.width * .4, rect.center.dy),
      );
      await drag.moveBy(Offset(rect.width * .08, 0));
      await tester.pump();
      await drag.moveBy(Offset(rect.width * .1, 0));
      await tester.pump();
      await drag.up();
      await tester.pumpAndSettle();
      expect(controller.seeks.length, greaterThanOrEqualTo(2));
      expect(controller.seeks.last.inMilliseconds, closeTo(69600, 55));
      expect(seekStarts, seekEnds);
      expect(focus.hasFocus, isTrue);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      focus.dispose();
      await player.dispose();
    }
  });

  // Same optional, local fixture as the player Back test. No network fetch,
  // native output window, Android engine, or physical audio is required.
  final clip = Platform.environment['ANIMEWITCHER_TEST_LOCAL_CLIP'];
  final mpv = Platform.environment['ANIMEWITCHER_TEST_LIBMPV'];
  testWidgets(
    'native offline controls keep skip and seek live while clock hides',
    (tester) async {
      final previous = mk.NativePlayer.test;
      mk.NativePlayer.test = true;
      addTearDown(() => mk.NativePlayer.test = previous);
      final player = (await tester.runAsync(() async {
        mk.MediaKit.ensureInitialized(libmpv: mpv);
        final native = mk.Player(
          configuration: const mk.PlayerConfiguration(muted: true),
        );
        final ready = native.stream.position.firstWhere(
          (p) => p >= const Duration(milliseconds: 200),
        );
        await native.open(mk.Media(Uri.file(clip!).toString()));
        await ready.timeout(const Duration(seconds: 5));
        return native;
      }))!;
      final seeks = <Future<void>>[];
      final controller = _Controller(
        segments: [SkipSegment(startTime: 0, endTime: 7, type: SkipType.intro)],
        performSeek: (position) async {
          seeks.add(tester.runAsync(() => player.seek(position)));
        },
      );
      final previousHook = debugOnRebuildDirtyWidget;
      try {
        await _mount(tester, player, controller);
        final skip = find.text('تخطي المقدمة');
        for (var i = 0; i < 20 && skip.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 55)),
          );
          await tester.pump(const Duration(milliseconds: 55));
        }
        expect(skip, findsOneWidget);
        await tester.pumpAndSettle();

        final start = player.state.position;
        var seekBuilds = 0;
        debugOnRebuildDirtyWidget = (element, _) {
          if (element.widget.runtimeType.toString() == '_SeekBar') seekBuilds++;
        };
        for (var i = 0; i < 14; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 70)),
          );
          await tester.pump(const Duration(milliseconds: 70));
        }
        expect(
          player.state.position - start,
          greaterThan(const Duration(milliseconds: 550)),
        );
        expect(skip, findsOneWidget);
        debugOnRebuildDirtyWidget = previousHook;

        await tester.tapAt(_showPoint);
        await tester.pumpAndSettle();
        final passed = player.state.position.inSeconds.toString().padLeft(
          2,
          '0',
        );
        final total = player.state.duration.inSeconds.toString().padLeft(
          2,
          '0',
        );
        expect(find.text('0:$passed / 0:$total'), findsOneWidget);
        final track = tester.getRect(_seekTrack);
        await tester.tapAt(
          Offset(track.left + track.width * .6, track.center.dy),
        );
        await tester.pump();
        await Future.wait(seeks);
        await tester.runAsync(() async {
          const target = Duration(seconds: 9);
          if (player.state.position >= target) return;
          await player.stream.position
              .firstWhere((p) => p >= target)
              .timeout(const Duration(seconds: 3));
        });
        expect(
          player.state.position,
          greaterThanOrEqualTo(const Duration(seconds: 9)),
        );
        expect(
          seekBuilds,
          0,
          reason: 'Native playback should not rebuild hidden seek UI.',
        );
      } finally {
        debugOnRebuildDirtyWidget = previousHook;
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(player.dispose);
      }
    },
    skip: !Platform.isLinux || clip == null || mpv == null,
  );
}
