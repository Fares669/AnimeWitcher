import 'dart:async';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:animewitcher/shared/widgets/apple_liquid_glass.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/legacy.dart';
import 'package:media_kit/media_kit.dart' hide PlayerState;
import 'package:media_kit_video/media_kit_video.dart';
import 'package:video_view/video_view.dart' as vv;
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/platform/platform_capabilities.dart';
import '../../../core/platform/tv_remote_keys.dart';
import '../../../core/utils/image_fallbacks.dart';
import '../../../core/utils/immersive_mode.dart';
import '../../../core/utils/responsive_breakpoints.dart';
import '../../../core/utils/window_controls_visibility.dart';
import '../../../core/providers/device_info_provider.dart';
import '../../../core/storage/settings_repository.dart';
import '../../../core/services/notification_service.dart';
import '../../../shared/widgets/card_flight.dart';
import '../../details/presentation/playback_launcher.dart';
import '../../settings/presentation/general_settings_provider.dart';
import '../../settings/presentation/player_settings_provider.dart';
import '../data/anime4k.dart';
import '../data/adaptive_line_source.dart';
import '../data/upscaling_preferences.dart';
import '../data/upscaling_runtime.dart';
import '../data/video_display_geometry.dart';
import 'episode_navigation.dart';
import 'widgets/animewitcher_player_controls.dart';
import 'widgets/episode_frame_readiness_builder.dart';
import 'widgets/episode_startup_artwork.dart';
import 'widgets/episode_watch_page.dart';
import 'widgets/player_ltr.dart';
import 'widgets/player_subtitle_overlay.dart';
import 'player_controller.dart';
import 'player_shortcuts.dart';
import 'player_teardown.dart';
import 'player_startup_watchdog.dart';
import 'player_platform_service.dart';
import 'player_gesture_handler.dart';
import 'subtitle_typography.dart';
import 'tizen_video_backend.dart';

class PlayerScreen extends ConsumerStatefulWidget {
  final MultimediaItem item;
  final String videoUrl;
  final String? progressUrl;
  final Episode? episode;
  final StreamResult? selectedSource;
  final Future<List<StreamResult>>? sourceResolution;
  final bool autoSelectEpisodeSource;
  /// Releases a picker-owned copy after the native player has closed it.
  final Future<void> Function()? onMediaReleased;

  const PlayerScreen({
    super.key,
    required this.item,
    required this.videoUrl,
    this.progressUrl,
    this.episode,
    this.selectedSource,
    this.sourceResolution,
    this.autoSelectEpisodeSource = false,
    this.onMediaReleased,
  });

  @override
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends ConsumerState<PlayerScreen>
    with WidgetsBindingObserver {
  Player? _player;
  VideoController? _videoController; // media_kit renderer
  late final vv.VideoController
  _videoViewController; // video_view (ExoPlayer/AVPlayer) or Tizen AVPlay

  final ValueNotifier<BoxFit> _videoFit = ValueNotifier(BoxFit.contain);
  // Mirrors AnimeWitcherPlayerControlsState._isVisible, fed by its
  // onVisibilityChanged callback. Starts false to match the child's
  // initial state; the child will push true once it decides controls
  // should be visible (immediately on TV; on duration-load elsewhere).
  // Used here for subtitle Y-offset computation and the TV back-to-hide
  // intercept in PopScope.
  final ValueNotifier<bool> _controlsVisible = ValueNotifier(false);

  void _syncWindowControls() {
    windowControlsHidden.value =
        (!_usesEpisodePage || _episodeFullscreen) && !_controlsVisible.value;
  }

  final GlobalKey<AnimeWitcherPlayerControlsState> _controlsKeyFinal =
      GlobalKey();

  // The persistent root key handler. It always stays focusable (it is the
  // parent of the ExcludeFocus'd chrome), so when the controls hide we route
  // focus back here and the next remote/keyboard press is guaranteed to be
  // seen â the single mechanism that keeps D-pad alive after auto-hide.
  final FocusNode _rootFocusNode = FocusNode(debugLabel: 'player_root');

  // Some TVs deliver a single Back press through two channels (a goBack
  // KeyEvent *and* a route pop). This timestamp de-dupes them so one physical
  // press performs exactly one back action â see [_consumeBack].
  DateTime? _lastBackAt;

  final _platformService = PlayerPlatformService();
  final _playerViewport = GlobalKey();

  bool _initializedWatchRoute = false;
  bool _episodeFullscreen = false;
  bool _episodeInPip = false;
  bool _choosingWatchEpisode = false;
  int? _mpvFrameSession;
  bool _videoSurfaceReady = false;
  StreamSubscription<bool>? _mpvFrameSub;
  Future<void> _windowModeChange = Future<void>.value();
  bool _episodeOwnsDesktopFullscreen = false;

  // An inline episode can be shown inside an already-fullscreen app window.
  // Only restore fullscreen that the episode actually entered itself.
  bool get _restorePlayerWindow =>
      !_usesEpisodePage || _episodeOwnsDesktopFullscreen;

  bool get _usesEpisodePage =>
      !_isTv &&
      (widget.item.contentType == MultimediaContentType.anime ||
          widget.item.contentType == MultimediaContentType.series);

  bool _isExiting = false;
  Future<void>? _exitSilence;
  ModalRoute<dynamic>? _deferredExitRoute;
  bool _isTv = false;
  bool _isTablet = false;
  bool _wasPlayingBeforeBackground = false;
  int? _spacePressSession;
  double? _speedBeforeSpaceHold;
  Timer? _spaceHoldTimer;
  bool _discardSpaceUntilRelease = false;
  late final PlayerStartupWatchdog _startupWatchdog;

  late final PlayerController _playerController;
  StreamSubscription<VideoDisplayGeometry>? _displayParams;
  final _displayWrites = UpscalingMutations();
  bool _displayScheduled = false;
  bool _displayHidden = false;
  ({int session, VideoPixelSize decoded, VideoPixelSize target})?
  _lastDisplayWrite;
  ProviderSubscription<AsyncValue<PlayerSettings>>? _settingsSub;

  @override
  void initState() {
    super.initState();
    // Count from page entry so renderer/source preparation overlaps the delay.
    final localPlaybackReady = Future<void>.delayed(
      const Duration(milliseconds: 500),
    );
    final caps = PlatformCapabilities.current;
    if (caps.supportsMediaKit) {
      MediaKit.ensureInitialized();
    }
    WidgetsBinding.instance.addObserver(this);

    // The window's caption buttons are painted over the video, so they follow
    // the player's own controls in and out of view.
    _controlsVisible.addListener(_syncWindowControls);

    final deviceProfile = ref.read(deviceProfileProvider).asData?.value;
    _isTv = caps.forcesTvMode || (deviceProfile?.isTv ?? false);
    _isTablet = deviceProfile?.isTablet ?? false;
    _syncWindowControls();

    if (_usesEpisodePage) {
      _platformService.setEpisodePageOrientation(fullscreen: false);
    } else if (!caps.isTizen) {
      holdImmersiveFullScreen(true);
    }
    if (!caps.isTizen) {
      WakelockPlus.enable();
    }

    if (caps.supportsMediaKit) {
      // Keep the renderer buffer bounded; mpv has its own adaptive demuxer cache.
      final player = Player(
        configuration: const PlayerConfiguration(
          bufferSize: 64 * 1024 * 1024, // 64 MB
        ),
      );
      _player = player;

      // Increase network timeout to allow TorrServer to pre-buffer
      if (player.platform is NativePlayer) {
        final native = player.platform as NativePlayer;
        native.setProperty('network-timeout', '120');
        native.setProperty('force-seekable', 'yes');
        // Increase metadata probing depth to match VLC (resolves missing language tags)
        native.setProperty('demuxer-lavf-probesize', '33554432'); // 32MB
        // 30s covers the worst-case HLS segment duration; shorter values cause
        // mpv to miss video tracks in streams with 30s segments.
        native.setProperty('demuxer-lavf-analyzeduration', '30');
        // Enable verbose HLS/lavf logging in debug so variant selection and
        // segment fetch errors are visible in logcat.
        if (kDebugMode) {
          native.setProperty('msg-level', 'hls=v,lavf=v,ffmpeg/demuxer=v');
        }
        // Disable native MPV subtitle rendering on the video surface.
        // media_kit sets this at creation when libass=false, but MPV resets
        // it when a new file is opened. We re-assert it here and in
        // _applyPlaybackProperties / applySubtitleSettings as well.
        native.setProperty('sub-visibility', 'no');
      }
      // Anime4K is a GPU render-stage effect. Make the shader-capable mpv
      // output explicit whenever the feature is enabled so Android cannot fall
      // back to a direct decoder surface that bypasses GLSL. Read the persisted
      // setting synchronously: PlayerSettings is async and can still be loading
      // during a cold-start player launch.
      final settingsStorage = ref.read(settingsRepositoryProvider);
      final storedAnime4kMode = Anime4kModeName.fromName(
        settingsStorage.getPlayerSetting<String>(
          'player_anime4k_mode',
          defaultValue: Anime4kMode.off.name,
        ),
      );
      final storedAnime4kEnabled = anime4kEnabledFrom(
        stored: settingsStorage.getPlayerSetting<bool>('player_anime4k_enabled'),
        mode: storedAnime4kMode,
      );
      final storedEngine = UpscalingEngine.fromStored(
        settingsStorage.getPlayerSetting<Object>(UpscalingEngine.storageKey),
        legacyAnime4kEnabled: storedAnime4kEnabled,
      );
      final forceAnime4kGpuPath =
          caps.supportsAnime4k &&
          (storedEngine == UpscalingEngine.anime4k ||
              AdaptiveLines.parse(
                    settingsStorage.getPlayerSetting<Object>(
                      AdaptiveLines.storageKey,
                    ),
                  ) !=
                  AdaptiveLines.off) &&
          (Platform.isWindows ||
              Platform.isMacOS ||
              Platform.isLinux ||
              Platform.isAndroid ||
              Platform.isIOS);
      _videoController = VideoController(
        player,
        configuration: VideoControllerConfiguration(
          vo: forceAnime4kGpuPath
              ? (Platform.isAndroid ? 'gpu' : 'libmpv')
              : null,
          // auto-safe keeps Android hardware decoding where mpv can interop it
          // safely while still routing the final image through vo=gpu.
          hwdec: forceAnime4kGpuPath && Platform.isAndroid ? 'auto-safe' : null,
        ),
      );
    }

    // Phase 8: Initialize video_view engine (ExoPlayer/AVPlayer) or Tizen AVPlay.
    _videoViewController = caps.supportsTizenVideoPlayer
        ? TizenAvPlayVideoController(autoPlay: true)
        : _platformService.createAdaptiveController();
    final mediaKitPlayer = _player;
    if (_usesEpisodePage && mediaKitPlayer != null) {
      final native = mediaKitPlayer.platform;
      if (native is NativePlayer) {
        _mpvFrameSub = native.videoFrameReady.listen((ready) {
          if (!mounted || _isExiting) return;
          final session = ready
              ? ref.read(playerControllerProvider).sourceSessionId
              : null;
          if (_mpvFrameSession == session) return;
          setState(() => _mpvFrameSession = session);
        });
      }
      unawaited(_waitForVideoSurface());
    }

    _settingsSub = ref.listenManual<AsyncValue<PlayerSettings>>(
      playerSettingsProvider,
      (_, next) {
        final settings = next.asData?.value;
        if (settings == null) return;
        if (settings.defaultResizeMode == "Zoom") {
          _videoFit.value = BoxFit.cover;
        } else if (settings.defaultResizeMode == "Stretch") {
          _videoFit.value = BoxFit.fill;
        }
      },
      fireImmediately: true,
    );

    _playerController = ref.read(playerControllerProvider.notifier);
    _rootFocusNode.addListener(_onRootFocusChanged);
    // Geometry notifications, not a frame callback or a playback-position
    // observer. The plugin may recreate its source-sized surface on ABR.
    if (mediaKitPlayer != null) {
      _displayParams = mediaKitPlayer.stream.videoParams
          .map(videoDisplayGeometry)
          .distinct()
          .listen((_) {
            _lastDisplayWrite = null;
            _scheduleDisplayGeometry();
          });
    }
    ref.listenManual(
      playerControllerProvider.select(
        (s) => (s.useExoPlayer, s.sourceSessionId, s.isLive),
      ),
      (_, _) {
        _lastDisplayWrite = null;
        _scheduleDisplayGeometry();
      },
    );
    _videoFit.addListener(_scheduleDisplayGeometry);
    _startupWatchdog = PlayerStartupWatchdog(
      listen: (onChange) {
        final subscription = ref.listenManual<PlayerState>(
          playerControllerProvider,
          (_, _) => onChange(),
        );
        return subscription.close;
      },
      hasConfirmed: () => _playerController.hasConfirmedPlaybackFrame,
      onTimeout: () {
        // The episode page has an in-place server picker. A slow or failed
        // automatic attempt must not dismiss the page or a manual choice.
        if (!mounted ||
            (_usesEpisodePage && _playerController.canChooseEpisodeSource)) {
          return;
        }
        unawaited(_handleBack());
      },
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _isExiting) return;
      _initializedWatchRoute = true;
      _syncEpisodeRotation();
      _playerController.init(
        player: _player,
        item: widget.item,
        videoUrl: widget.videoUrl,
        progressUrl: widget.progressUrl,
        episode: widget.episode,
        selectedSource: widget.selectedSource,
        sourceResolution: widget.sourceResolution,
        autoSelectEpisodeSource: widget.autoSelectEpisodeSource,
        videoViewController: _videoViewController,
        localPlaybackReady: localPlaybackReady,
      );
      _scheduleDisplayGeometry();
      if (_player != null) {
        _playerController.bindUpscalingSurface(_player!, _readAnime4kViewport);
      }
    });
  }

  Anime4kViewport? _readAnime4kViewport() {
    if (!mounted || _isExiting) return null;
    final box = _playerViewport.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    final dpr = View.of(context).devicePixelRatio;
    return (
      width: (box.size.width * dpr).round(),
      height: (box.size.height * dpr).round(),
      cover: _videoFit.value == BoxFit.cover,
    );
  }

  // libmpv has to own the final scale. Its stock Flutter surface normally
  // follows decoded dimensions, so merely setting scale=lanczos is not enough.
  // Subscribe only to source/geometry changes. Do not copy pixels into Dart.
  void _scheduleDisplayGeometry() {
    if (!mounted || _isExiting || _displayHidden || _displayScheduled) return;
    _displayScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _displayScheduled = false;
      if (!mounted || _isExiting || _displayHidden) return;
      unawaited(
        _applyDisplayGeometry().catchError((Object error) {
          if (kDebugMode)
            debugPrint('Video display sizing unavailable: $error');
        }),
      );
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _applyDisplayGeometry() => _displayWrites.run((current) async {
    bool open() => current() && mounted && !_isExiting && !_displayHidden;
    final player = _player;
    final videoController = _videoController;
    if (!open() || player == null || videoController == null) return;
    final state = ref.read(playerControllerProvider);
    final native = player.platform;
    if (state.useExoPlayer || native is! NativePlayer) return;
    final geometry = videoDisplayGeometry(player.state.videoParams);
    final swap = geometry.rotation == 90 || geometry.rotation == 270;
    final decoded = (
      width: (swap ? geometry.height : geometry.width) ?? 0,
      height: (swap ? geometry.width : geometry.height) ?? 0,
    );
    final vp = _readAnime4kViewport();
    if (vp == null || decoded.width <= 0 || decoded.height <= 0) return;
    final target = fittedVideoPixels(
      videoWidth: decoded.width,
      videoHeight: decoded.height,
      viewportWidth: vp.width,
      viewportHeight: vp.height,
      cover: vp.cover,
    );
    if (target == null) return;
    final key = (
      session: state.sourceSessionId,
      decoded: decoded,
      target: target,
    );
    if (_lastDisplayWrite == key) return;
    bool sameSource() =>
        open() &&
        !ref.read(playerControllerProvider).useExoPlayer &&
        ref.read(playerControllerProvider).sourceSessionId == key.session &&
        videoDisplayGeometry(player.state.videoParams) == geometry;
    // The pinned Android plugin tears down the old WID and seeks when it
    // changes SurfaceProducer size. Never do this to a live/nonseekable feed.
    if (Platform.isAndroid) {
      if (state.isLive ||
          (await native.getProperty('seekable')).trim() != 'yes')
        return;
      if (!sameSource()) return;
    }
    await videoController.platform.future;
    if (!sameSource()) return;
    final handle = await player.handle;
    if (!sameSource()) return;
    final ownsApplePresentation = Platform.isIOS || Platform.isMacOS;
    if (ownsApplePresentation ||
        videoController.rect.value?.width != target.width ||
        videoController.rect.value?.height != target.height) {
      // A matching Apple rect can describe a frame published before a late
      // source-size write. Establish native presentation ownership even then.
      // Keep Android's guarded path; its resize can recreate WID and seek.
      await const MethodChannel('com.alexmercerind/media_kit_video')
          .invokeMethod<void>(
            Platform.isAndroid
                ? 'VideoOutputManager.SetSurfaceSize'
                : 'VideoOutputManager.SetSize',
            {
              'handle': handle.toString(),
              'width': target.width.toString(),
              'height': target.height.toString(),
              if (ownsApplePresentation) 'animeWitcherPresentationSize': true,
            },
          );
    }
    if (sameSource()) _lastDisplayWrite = key;
  });

  @override
  void didChangeMetrics() {
    _scheduleDisplayGeometry();
    // Defer reading actual render bounds until the layout after a resize.
    if (!_playerController.observesAnime4kViewport) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_isExiting && _player != null) {
        _playerController.upscalingViewportChanged(_player!);
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_isExiting) return;
    _syncEpisodeRotation();
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.resumed) {
      _displayHidden = state != AppLifecycleState.resumed;
      if (_displayHidden) {
        _displayWrites.invalidate();
      } else {
        _lastDisplayWrite = null;
        _scheduleDisplayGeometry();
      }
      if (!_displayHidden && _player != null) {
        _playerController.upscalingViewportChanged(_player!);
      }
    }
    // Desktop platforms (Windows, macOS, Linux) do not have mobile OS background
    // restrictions or socket freezes when minimized/unfocused; users expect playback
    // to continue in the background on desktop.
    if (!Platform.isAndroid &&
        !Platform.isIOS &&
        !PlatformCapabilities.current.isTizen) {
      return;
    }

    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _playerController.setAppBackgrounded(true);
      final ctrl = ref.read(playerControllerProvider);
      _wasPlayingBeforeBackground = ctrl.useExoPlayer || _player == null
          ? _videoViewController.playbackState.value ==
                vv.VideoControllerPlaybackState.playing
          : _player!.state.playing;
      _playerController.saveProgress();

      // A backgrounded mobile app may never receive the matching key-up.
      _finishSpacePress(cancelled: true);

      if (_playerController.isInPip) {
        return;
      }

      final showPip =
          ref.read(playerSettingsProvider).asData?.value.showPip ?? true;
      final isTv = ref.read(deviceProfileProvider).asData?.value.isTv ?? false;
      final allowAutoPip =
          showPip && !isTv && Platform.isAndroid && _wasPlayingBeforeBackground;
      if (allowAutoPip) {
        // Official auto-enter PiP (Android 12+) starts while the app is
        // backgrounding. Keep the stream playing so the system can snapshot
        // it; pausing here would cancel PiP.
        return;
      } else {
        _playerController.pause(onlyWhileBackgrounded: true);
      }
    } else if (state == AppLifecycleState.resumed) {
      _playerController.setAppBackgrounded(false);
      // Wakelock: re-acquire whenever the engine is currently playing on
      // resume â not just when WE auto-paused on background. External
      // play sources (media-session play from a notification, Bluetooth
      // headphones, Android Auto) can flip playing=true while the app
      // is backgrounded; the user then foregrounds the app to a playing
      // stream with NO wakelock, and the screen sleeps during playback.
      // (H-PLAYER-4)
      final ctrl = ref.read(playerControllerProvider);
      final isCurrentlyPlaying = ctrl.useExoPlayer || _player == null
          ? _videoViewController.playbackState.value ==
                vv.VideoControllerPlaybackState.playing
          : _player!.state.playing;
      if (isCurrentlyPlaying && !PlatformCapabilities.current.isTizen) {
        WakelockPlus.enable();
      }

      // Only auto-play if we paused for backgrounding â don't override the
      // user's explicit pause-before-background intent.
      if (_wasPlayingBeforeBackground) {
        _wasPlayingBeforeBackground = false;
        if (!PlatformCapabilities.current.isTizen) {
          WakelockPlus.enable();
        }
        _playerController.play();
      }
    }
  }

  void _updateResizeMode(BoxFit mode) {
    if (mounted) {
      _videoFit.value = mode;
      if (_player != null) {
        _playerController.upscalingViewportChanged(_player!);
      }
    }
  }

  @override
  void dispose() {
    applePersistentGlassHeaderController.hide(this);
    WidgetsBinding.instance.removeObserver(this);

    // The bars come back now, directly — the same call the manga reader
    // makes on its way out, which works. This used to wait behind the
    // orientation restore below, and on iOS the phone's clock and battery
    // stayed hidden after leaving the player: whatever delayed or dropped
    // that chained call left the whole app without a status bar. The
    // chained call stays as a second word once orientation has settled.
    if (Platform.isAndroid || Platform.isIOS) {
      applyImmersiveFullScreen(false);
    }

    // Direct route removals also restore orientation; normal Back awaits this
    // before popping. The controls share this service and cannot relock it.
    unawaited(
      _restoreOrientation().then((_) {
        if (Platform.isAndroid || Platform.isIOS) {
          applyImmersiveFullScreen(false);
        }
      }),
    );

    _displayWrites.invalidate();
    unawaited(_mpvFrameSub?.cancel());
    unawaited(_displayParams?.cancel());
    _videoFit.removeListener(_scheduleDisplayGeometry);
    _settingsSub?.close();
    _startupWatchdog.close();
    _playerController.disposeController(player: _player);

    final disposal =
        _exitSilence?.then((_) => disposePlayerAfterExit(_player)) ??
        disposePlayerAfterExit(_player);
    _videoViewController.dispose();
    final onMediaReleased = widget.onMediaReleased;
    unawaited(
      onMediaReleased == null
          ? disposal
          : disposal.whenComplete(onMediaReleased),
    );
    _controlsVisible.removeListener(_syncWindowControls);
    windowControlsHidden.value = false;
    _controlsVisible.dispose();
    _videoFit.dispose();
    _rootFocusNode
      ..removeListener(_onRootFocusChanged)
      ..dispose();

    if (!PlatformCapabilities.current.isTizen) {
      WakelockPlus.disable();
    }

    // A departing player should not schedule a rate write into its teardown.
    _spaceHoldTimer?.cancel();
    if (PlatformCapabilities.current.supportsWindowManager &&
        !_isExiting &&
        _restorePlayerWindow) {
      // Normal Back already releases the window if necessary. Only a
      // direct route removal needs this legacy cleanup.
      unawaited(
        windowManager.setFullScreen(false).catchError((Object error) {
          if (kDebugMode) debugPrint('PlayerScreen.dispose: $error');
        }),
      );
    }
    super.dispose();
  }

  bool _isPlayActivationKey(KeyEvent event) =>
      event.logicalKey == LogicalKeyboardKey.select ||
      event.logicalKey == LogicalKeyboardKey.enter ||
      event.logicalKey == LogicalKeyboardKey.mediaPlayPause;

  void _onRootFocusChanged() {
    // A descendant can become primary while the root still has focus.
    if (!_rootFocusNode.hasPrimaryFocus) {
      _finishSpacePress(cancelled: true);
    }
  }

  KeyEventResult _handleSpaceKey(KeyEvent event, {required bool rootHasFocus}) {
    if (!rootHasFocus) _finishSpacePress(cancelled: true);

    if (event is KeyDownEvent && !event.synthesized) {
      // A fresh physical press can activate a focused control, even if a
      // different route received the release of the previous press.
      _discardSpaceUntilRelease = false;
      if (!rootHasFocus) return KeyEventResult.ignored;
      if (_spacePressSession == null && !_isExiting) {
        _spacePressSession = ref.read(playerControllerProvider).sourceSessionId;
        _spaceHoldTimer = Timer(
          const Duration(milliseconds: 260),
          _boostOwnedSpacePress,
        );
      }
      return KeyEventResult.handled;
    }

    // Do not let a repeat from the cancelled press activate a focused button
    // or re-arm the speed boost when focus returns before the key is released.
    if (_discardSpaceUntilRelease) {
      if (event is KeyUpEvent) _discardSpaceUntilRelease = false;
      return KeyEventResult.handled;
    }
    if (!rootHasFocus) return KeyEventResult.ignored;
    if (event is KeyRepeatEvent) _boostOwnedSpacePress();
    if (event is KeyUpEvent) {
      _finishSpacePress(cancelled: event.synthesized);
    }
    return KeyEventResult.handled;
  }

  void _boostOwnedSpacePress() {
    final session = _spacePressSession;
    if (!mounted || session == null || _speedBeforeSpaceHold != null) return;
    final playback = ref.read(playerControllerProvider);
    if (_isExiting ||
        !_rootFocusNode.hasPrimaryFocus ||
        playback.sourceSessionId != session) {
      _finishSpacePress(cancelled: true);
      return;
    }
    _spaceHoldTimer?.cancel();
    _spaceHoldTimer = null;
    _speedBeforeSpaceHold = playback.playbackSpeed;
    unawaited(_playerController.setPlaybackSpeed(2.0));
    ref
        .read(playerGestureHandlerProvider.notifier)
        .showToast('2.0x', Icons.fast_forward_rounded);
  }

  void _finishSpacePress({required bool cancelled}) {
    final session = _spacePressSession;
    if (session == null) return;
    final previous = _speedBeforeSpaceHold;
    _spacePressSession = null;
    _speedBeforeSpaceHold = null;
    _spaceHoldTimer?.cancel();
    _spaceHoldTimer = null;
    _discardSpaceUntilRelease = cancelled;

    if (!mounted ||
        _isExiting ||
        ref.read(playerControllerProvider).sourceSessionId != session) {
      return;
    }
    if (previous != null) {
      unawaited(_playerController.setPlaybackSpeed(previous));
      if (!cancelled) {
        final speed = previous
            .toStringAsFixed(1)
            .replaceAll(RegExp(r'\.0$'), '');
        ref
            .read(playerGestureHandlerProvider.notifier)
            .showToast('${speed}x', Icons.play_arrow_rounded);
      }
    } else if (!cancelled) {
      _controlsKeyFinal.currentState?.togglePlayPause();
      _controlsKeyFinal.currentState?.onUserInteraction();
    }
  }

  /// Root key handler. Deliberately small: when a control is focused it stays
  /// out of the way so native directional traversal + the focused control's
  /// own activation run; it only acts when *no* control is focused (controls
  /// hidden / video-only) or for global media shortcuts on desktop.
  ///
  /// `primaryFocus == node` means the root node itself holds focus â i.e. no
  /// chrome control is focused. This is how we tell "hidden / video-only" from
  /// "a button is focused" without any manual focus bookkeeping.
  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    final rootHasFocus = FocusManager.instance.primaryFocus == node;
    final remoteAction = classifyTvRemoteKey(
      event.logicalKey,
      keyLabel: event.character?.isNotEmpty == true
          ? event.character
          : event.logicalKey.keyLabel,
    );

    // Escape (desktop/keyboard) â dismiss via the single guarded handler.
    // Hardware/remote Back is intentionally NOT handled here: on Android/TV it
    // is delivered reliably to PopScope (the navigation channel), and the
    // redundant goBack KeyEvent must stay unhandled so the two deliveries can't
    // both act and walk past a dismissal into exiting the player. Desktop has
    // no PopScope-back, so Escape is its dismissal key.
    if (event is KeyDownEvent &&
        (event.logicalKey == LogicalKeyboardKey.escape ||
            (PlatformCapabilities.current.isTizen &&
                remoteAction == TvRemoteAction.back))) {
      if (_consumeBack()) return KeyEventResult.handled;
      if (_usesEpisodePage || PlatformCapabilities.current.isTizen) {
        unawaited(_handleBack());
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (!_isTv && event.logicalKey == LogicalKeyboardKey.space) {
      return _handleSpaceKey(event, rootHasFocus: rootHasFocus);
    }

    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }

    // Dedicated TV/media transport keys act globally regardless of focus.
    switch (remoteAction) {
      case TvRemoteAction.playPause:
        if (event is KeyDownEvent) {
          _controlsKeyFinal.currentState?.togglePlayPause();
          _controlsKeyFinal.currentState?.onUserInteraction();
        }
        return KeyEventResult.handled;
      case TvRemoteAction.play:
        if (event is KeyDownEvent) {
          unawaited(_playerController.play());
          _controlsKeyFinal.currentState?.onUserInteraction();
        }
        return KeyEventResult.handled;
      case TvRemoteAction.pause:
        if (event is KeyDownEvent) {
          unawaited(_playerController.pause());
          _controlsKeyFinal.currentState?.onUserInteraction();
        }
        return KeyEventResult.handled;
      case TvRemoteAction.stop:
        if (event is KeyDownEvent) {
          unawaited(_playerController.pause());
          unawaited(_handleBack());
        }
        return KeyEventResult.handled;
      case TvRemoteAction.rewind:
        _controlsKeyFinal.currentState?.triggerSeek(true);
        return KeyEventResult.handled;
      case TvRemoteAction.fastForward:
        _controlsKeyFinal.currentState?.triggerSeek(false);
        return KeyEventResult.handled;
      case TvRemoteAction.nextTrack:
        if (event is KeyDownEvent) {
          final controls = _controlsKeyFinal.currentState;
          if (controls != null) {
            unawaited(controls.playNextEpisode());
          }
        }
        return KeyEventResult.handled;
      case TvRemoteAction.previousTrack:
        if (event is KeyDownEvent) {
          final controls = _controlsKeyFinal.currentState;
          if (controls != null) {
            unawaited(controls.playPreviousEpisode());
          }
        }
        return KeyEventResult.handled;
      default:
        break;
    }

    // A chrome control is focused: let it activate (select/enter/space via
    // Shortcuts + Material) and let arrows drive directional traversal. On
    // desktop we still honor the media convention of â/â/â/â seeking/volume.
    if (!rootHasFocus) {
      if (!_isTv) {
        if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
          _controlsKeyFinal.currentState?.triggerSeek(true);
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
          _controlsKeyFinal.currentState?.triggerSeek(false);
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
          _controlsKeyFinal.currentState?.changeVolume(0.05);
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          _controlsKeyFinal.currentState?.changeVolume(-0.05);
          return KeyEventResult.handled;
        }
      }
      return KeyEventResult.ignored;
    }

    // From here the root has focus â no control is focused (controls hidden
    // or video-only). On TV, if controls are visible, we recover focus.
    if (_isTv && _controlsVisible.value) {
      if (event.logicalKey == LogicalKeyboardKey.arrowUp ||
          event.logicalKey == LogicalKeyboardKey.arrowDown ||
          event.logicalKey == LogicalKeyboardKey.arrowLeft ||
          event.logicalKey == LogicalKeyboardKey.arrowRight ||
          _isPlayActivationKey(event)) {
        _controlsKeyFinal.currentState?.showControls();
        return KeyEventResult.handled;
      }
    }

    if (_isTv && !_controlsVisible.value) {
      if (event.logicalKey == LogicalKeyboardKey.goBack ||
          event.logicalKey == LogicalKeyboardKey.escape) {
        return KeyEventResult.ignored;
      }
      // First press just wakes the chrome (focus lands on play/pause). It does
      // NOT toggle playback â pressing OK again, now that play/pause is focused,
      // is what pauses/plays. (Avoids the jarring "OK pauses then shows chrome".)
      _controlsKeyFinal.currentState?.showControls();
      return KeyEventResult.handled;
    }

    // Global media shortcuts (root-focused on any platform).
    if (_isPlayActivationKey(event)) {
      _controlsKeyFinal.currentState?.togglePlayPause();
      _controlsKeyFinal.currentState?.onUserInteraction();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyM) {
      _controlsKeyFinal.currentState?.toggleMute();
      _controlsKeyFinal.currentState?.onUserInteraction();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyZ) {
      _controlsKeyFinal.currentState?.cycleResize();
      _controlsKeyFinal.currentState?.onUserInteraction();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyF) {
      _controlsKeyFinal.currentState?.toggleFullscreen();
      _controlsKeyFinal.currentState?.onUserInteraction();
      return KeyEventResult.handled;
    }

    // E opens the episodes, S the ⚙ panel — the keys shown under their
    // buttons on the desktop bar.
    if (event.logicalKey == LogicalKeyboardKey.keyE) {
      _controlsKeyFinal.currentState?.openEpisodesPanel();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyS) {
      _controlsKeyFinal.currentState?.showControls();
      _controlsKeyFinal.currentState?.toggleSettingsPanel(
        focusRecoveryOnOpen: true,
      );
      return KeyEventResult.handled;
    }

    // TV with controls already visible but focus on root (rare/transient) â
    // leave arrows for traversal.
    if (_isTv) return KeyEventResult.ignored;

    // Keyboard conventions every desktop player shares. They sit below the TV
    // return deliberately: a remote has no J or number row, and the digits it
    // does have belong to its own navigation.
    if (event.logicalKey == LogicalKeyboardKey.keyK) {
      _controlsKeyFinal.currentState?.togglePlayPause();
      _controlsKeyFinal.currentState?.onUserInteraction();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyJ) {
      _controlsKeyFinal.currentState?.triggerSeek(true);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyL) {
      _controlsKeyFinal.currentState?.triggerSeek(false);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.comma ||
        event.logicalKey == LogicalKeyboardKey.period) {
      _controlsKeyFinal.currentState?.stepPlaybackSpeed(
        faster: event.logicalKey == LogicalKeyboardKey.period,
      );
      return KeyEventResult.handled;
    }
    final fraction = seekFractionForKey(event.logicalKey);
    if (fraction != null) {
      // Repeats are dropped: holding 5 should land on the halfway mark once,
      // not re-seek to it many times a second while the engine is still
      // moving there.
      if (event is KeyDownEvent) {
        _controlsKeyFinal.currentState?.seekToFraction(fraction);
      }
      return KeyEventResult.handled;
    }

    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      _controlsKeyFinal.currentState?.changeVolume(0.05);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _controlsKeyFinal.currentState?.changeVolume(-0.05);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      _controlsKeyFinal.currentState?.triggerSeek(true);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      _controlsKeyFinal.currentState?.triggerSeek(false);
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  /// The single Back-handling decision, shared by the root key handler and
  /// PopScope. Performs at most one dismissal â close the sources panel, else
  /// (on TV, while playing) hide the controls â and de-dupes the duplicate Back
  /// delivery within a short window. Returns true when the press was consumed
  /// (the caller must NOT exit); false when there's nothing left to dismiss.
  bool _consumeBack() {
    final now = DateTime.now();
    if (_lastBackAt != null &&
        now.difference(_lastBackAt!) < const Duration(milliseconds: 200)) {
      // Near-instant duplicate delivery of the same physical press â swallow
      // it. Short enough not to eat an intentional fast double-press.
      return true;
    }
    if (_controlsKeyFinal.currentState?.closeSettingsPanel() == true) {
      _lastBackAt = now;
      return true;
    }
    if (!_usesEpisodePage &&
        _controlsKeyFinal.currentState?.isFullscreen == true) {
      _lastBackAt = now;
      unawaited(_controlsKeyFinal.currentState?.toggleFullscreen());
      return true;
    }
    if (_controlsKeyFinal.currentState?.closeActivePanel() == true) {
      _lastBackAt = now;
      return true;
    }
    if (_isTv && _controlsVisible.value) {
      final isPlaying =
          ref.read(playerControllerProvider.select((s) => s.useExoPlayer)) ||
              _player == null
          ? _videoViewController.playbackState.value ==
                vv.VideoControllerPlaybackState.playing
          : _player!.state.playing;
      if (isPlaying) {
        _lastBackAt = now;
        _controlsKeyFinal.currentState?.hideControls();
        return true;
      }
    }
    return false;
  }

  Future<void> _restoreOrientation() =>
      _platformService.restoreOrientation(isTablet: _isTablet, isTv: _isTv);

  bool _hasEpisodeFrame(bool adaptive, int session) =>
      adaptive || _player == null
      ? !_videoViewController.videoSize.value.isEmpty
      : _videoSurfaceReady &&
            (_player!.platform is! NativePlayer || _mpvFrameSession == session);

  // The route still paints this page after pop, including through a return
  // from fullscreen. Retire the session and checkpoint now, but keep the
  // decoded frame and presentation until Flutter removes the outgoing route.
  void _detachPlayback(ModalRoute<dynamic>? route) {
    _isExiting = true;
    _startupWatchdog.close();
    final playback = ref.read(playerControllerProvider);
    final retain =
        _usesEpisodePage &&
        _initializedWatchRoute &&
        !_episodeInPip &&
        route != null &&
        CardFlight.isFlightRoute(route) &&
        route.reverseTransitionDuration > Duration.zero &&
        _playerController.hasInitializedPlayer &&
        identical(_playerController.playerOrNull, _player) &&
        !_playerController.isDisposed &&
        !playback.uiPhase.fullscreenBlocking &&
        playback.errorMessage == null &&
        _hasEpisodeFrame(playback.useExoPlayer, playback.sourceSessionId);
    _playerController.disposeController(
      player: _player,
      retainPresentationUntil: retain ? route.completed : null,
    );
    if (!retain) return;

    if (playback.useExoPlayer) {
      // close() would clear videoSize and drop the AVPlayer/ExoPlayer surface.
      try {
        _videoViewController.pause();
      } catch (_) {
        _closeAdaptivePlayer();
      }
      _exitSilence = stopPlayerBeforeExit(_player);
    } else {
      _exitSilence = pausePlayerForReturn(_player);
      _closeAdaptivePlayer();
    }
  }

  // Cupertino commits the pop itself. A canceled gesture never gets here.
  void _onEpisodePopped() {
    if (!mounted || _isExiting) return;
    _detachPlayback(ModalRoute.of(context));
    unawaited(_restoreOrientation());
    if (_exitSilence == null) {
      _exitSilence = stopPlayerBeforeExit(_player);
      _closeAdaptivePlayer();
    }
  }

  Future<void> _handleBack() async {
    if (!context.mounted || _isExiting) return;
    final exitRoute = ModalRoute.of(context);
    _detachPlayback(exitRoute);
    final orientationRestored = _restoreOrientation();

    // A cold or failed open has no video to retain. Interrupt it as before;
    // never leave it playing in the background or waiting on the shared lock.
    if (_exitSilence == null) {
      await stopPlayerBeforeExit(_player);
      if (!mounted) return;
      _closeAdaptivePlayer();
    }
    await orientationRestored;
    await _finishPlayerExit(exitRoute);
  }

  void _closeAdaptivePlayer() {
    try {
      // The native engine only carries live streams, but it is closed the
      // same way rather than left to whatever teardown happens later.
      _videoViewController.close();
    } catch (e) {
      if (kDebugMode) debugPrint('PlayerScreen._closeAdaptivePlayer: $e');
    }
  }

  Future<void> _finishPlayerExit(ModalRoute<dynamic>? route) async {
    if (!mounted || route == null || !route.isActive) return;
    if (PlatformCapabilities.current.supportsWindowManager) {
      await _windowModeChange;
      if (_restorePlayerWindow) {
        await restoreDesktopPlayerWindow(
          isFullScreen: windowManager.isFullScreen,
          leaveFullScreen: () => windowManager.setFullScreen(false),
          ownsWindow: () => mounted && route.isCurrent,
        );
      }
    }

    if (!mounted || !route.isActive) return;
    // Back the bars come before the route even starts leaving; dispose
    // repeats this, and once more after orientation settles.
    if (route.isCurrent && (Platform.isAndroid || Platform.isIOS)) {
      applyImmersiveFullScreen(false);
    }
    if (dismissPlayerExitRoute(route, popCurrent: () => context.pop())) return;

    // GoRouter owns its page stack. Don't remove a covered page directly;
    // when it is revealed, complete the same Back through GoRouter.
    setState(() => _deferredExitRoute = route);
  }

  void _scheduleDeferredExit(BuildContext context) {
    final route = _deferredExitRoute;
    if (route == null || ModalRoute.isCurrentOf(context) != true) return;
    _deferredExitRoute = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_finishPlayerExit(route));
    });
  }

  void _publishPersistentPlayerHeader({required bool controlsVisible}) {
    if (!mounted || !appleUsesPersistentLiquidGlassHeader) return;
    final route = ModalRoute.of(context);
    if (route?.isCurrent == false) return;

    // Keep the player registered as the top persistent header owner even when
    // its chrome is hidden. During blocking startup/error screens the Flutter
    // top bar reserves space for the native iOS control, so the native back
    // button must stay visible even before normal player controls appear.
    final playerState = ref.read(playerControllerProvider);
    final showBack =
        !_usesEpisodePage &&
        (controlsVisible ||
            playerState.uiPhase.fullscreenBlocking ||
            playerState.errorMessage != null);
    applePersistentGlassHeaderController.show(
      ApplePersistentGlassHeaderConfig(
        owner: this,
        route: route,
        onBack: showBack ? () => unawaited(_handleBack()) : null,
        backTooltip: AppLocalizations.of(context)!.goBack,
        backForegroundColor: Theme.of(context).colorScheme.primary,
        backFallbackColor: Colors.black54,
        trailingButtons: const <AppleLiquidGlassToolbarButton>[],
      ),
    );
  }

  Future<void> _waitForVideoSurface() async {
    final videoController = _videoController;
    if (videoController == null) return;
    try {
      await videoController.waitUntilFirstFrameRendered;
      if (mounted && !_isExiting) setState(() => _videoSurfaceReady = true);
    } catch (error) {
      if (kDebugMode) debugPrint('Player video surface unavailable: $error');
    }
  }

  void _syncEpisodeRotation() {
    if (!_usesEpisodePage || !_initializedWatchRoute || _isExiting) return;
    _platformService.syncEpisodeRotation(
      active:
          !_episodeInPip &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
      isTablet: _isTablet,
      isTv: _isTv,
      canRotate: _canRotateEpisode,
      onLandscape: _toggleEpisodeFullscreen,
    );
  }

  bool _canRotateEpisode() =>
      mounted &&
      !_isExiting &&
      !_episodeInPip &&
      !_playerController.isInPip &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      ModalRoute.isCurrentOf(context) == true &&
      !Navigator.of(context).userGestureInProgress;

  void _onEpisodePipChanged(bool active) {
    if (!mounted || _isExiting || _episodeInPip == active) return;
    setState(() => _episodeInPip = active);
    _syncEpisodeRotation();
  }

  void _toggleEpisodeFullscreen() {
    if (_isExiting) return;
    final fullscreen = !_episodeFullscreen;
    setState(() => _episodeFullscreen = fullscreen);
    _syncWindowControls();
    _platformService.setEpisodePageOrientation(fullscreen: fullscreen);
    _syncEpisodeRotation();
    if (Platform.isIOS || Platform.isAndroid) {
      holdImmersiveFullScreen(fullscreen);
    } else if (PlatformCapabilities.current.supportsWindowManager) {
      _windowModeChange = _windowModeChange
          .then((_) async {
            bool stillRequested() =>
                mounted && !_isExiting && fullscreen == _episodeFullscreen;
            if (!stillRequested()) return;
            if (fullscreen) {
              final alreadyFullscreen = await windowManager.isFullScreen();
              if (!stillRequested() || alreadyFullscreen) return;
              // Claim the window when issuing this request, not when the UI
              // expands. A pending minimize may be superseded by Back.
              _episodeOwnsDesktopFullscreen = true;
              try {
                await windowManager.setFullScreen(true);
              } catch (_) {
                _episodeOwnsDesktopFullscreen = false;
                rethrow;
              }
            } else if (_episodeOwnsDesktopFullscreen) {
              await windowManager.setFullScreen(false);
              _episodeOwnsDesktopFullscreen = false;
            }
          })
          .catchError((Object error) {
            if (kDebugMode) debugPrint('Player window mode: $error');
          });
    }
    _controlsKeyFinal.currentState?.showControls();
  }

  Future<void> _playFromEpisodePage(Episode episode) async {
    if (_choosingWatchEpisode || _isExiting || !_initializedWatchRoute) return;
    final route = ModalRoute.of(context);
    final item = _playerController.multimediaItem ?? widget.item;
    final initial = ref.read(playerControllerProvider);
    final anchor = _playerController.currentEpisode;

    bool ownsChoice() =>
        mounted &&
        !_isExiting &&
        route?.isCurrent != false &&
        ref.read(playerControllerProvider).sourceSessionId ==
            initial.sourceSessionId &&
        samePlaybackEpisode(anchor, _playerController.currentEpisode);

    // Only the explicit picker needs a modal lock. The inline automatic
    // request has controller ownership and can be superseded by another row.
    final automatic =
        _playerController.canChooseEpisodeSource &&
        ref.read(generalSettingsProvider).autoSelectStreamSource;
    if (!automatic) _choosingWatchEpisode = true;
    try {
      if (automatic) {
        await _playerController.replaceEpisodeAutomatically(episode);
        return;
      }
      final source = await ref
          .read(playbackLauncherProvider)
          .chooseSourceForItem(context, item, episode.url, episode: episode);
      if (source == null || !ownsChoice()) return;
      final current = _playerController.multimediaItem?.episodes
          ?.firstWhereOrNull((row) => samePlaybackEpisode(row, episode));
      await _playerController.replaceEpisode(current ?? episode, source);
    } catch (_) {
      if (mounted && ownsChoice()) {
        ref
            .read(notificationServiceProvider)
            .showError(AppLocalizations.of(context)!.playbackError);
      }
    } finally {
      if (!automatic) _choosingWatchEpisode = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    _scheduleDeferredExit(context);
    if (appleUsesPersistentLiquidGlassHeader) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _publishPersistentPlayerHeader(controlsVisible: _controlsVisible.value);
      });
    }

    final errorMessage = ref.watch(
      playerControllerProvider.select((s) => s.errorMessage),
    );
    final isLoading = ref.watch(
      playerControllerProvider.select((s) => s.isLoading),
    );

    if (errorMessage != null && !_usesEpisodePage) {
      return PlayerLtr(
        child: Scaffold(
          body: SafeArea(
            child: Stack(
              children: [
                Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.error_outline,
                          color: Colors.red,
                          size: 56,
                        ),
                        const SizedBox(height: 16),
                        Text(
                          AppLocalizations.of(context)!.playbackError,
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          errorMessage,
                          style: Theme.of(context).textTheme.bodyLarge,
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 24),
                        ElevatedButton.icon(
                          autofocus: true,
                          onPressed: _handleBack,
                          icon: const Icon(Icons.arrow_back),
                          label: Text(AppLocalizations.of(context)!.goBack),
                        ),
                      ],
                    ),
                  ),
                ),
                // iOS uses the single route-independent native back control.
                // Other platforms keep the existing local player affordance.
                if (!appleUsesPersistentLiquidGlassHeader)
                  Positioned(
                    top: 8,
                    left: 8,
                    child: AppleLiquidGlassBackButton(
                      size: 48,
                      foregroundColor: Colors.white,
                      fallbackColor: Colors.transparent,
                      tooltip: AppLocalizations.of(context)!.goBack,
                      onPressed: _handleBack,
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    }

    Future<void> popCallback(bool didPop, Object? _) async {
      if (didPop) return;
      if (_consumeBack()) return;
      await _handleBack();
    }

    if (_usesEpisodePage) {
      final playback = ref.watch(
        playerControllerProvider.select(
          (state) => (
            episodeUrl: state.activeEpisodeUrl,
            sourceSession: state.sourceSessionId,
            episodes: state.episodes,
            episodesLoading: state.isEpisodeCatalogLoading,
            blocking: state.uiPhase.fullscreenBlocking,
            useAdaptiveEngine: state.useExoPlayer,
          ),
        ),
      );
      final item = _initializedWatchRoute
          ? _playerController.multimediaItem ?? widget.item
          : widget.item;
      final episode = _initializedWatchRoute
          ? _playerController.currentEpisode ?? widget.episode
          : widget.episode;
      final episodes = _initializedWatchRoute
          ? playback.episodes
          : item.episodes ?? const <Episode>[];
      // Before init starts after the route's first frame, don't flash the
      // provisional Continue Watching row in place of the loading catalogue.
      final episodesLoading = _initializedWatchRoute
          ? playback.episodesLoading
          : episode?.isResumeHint == true &&
                item.url.trim().isNotEmpty &&
                item.provider != 'Local' &&
                item.provider != 'Remote' &&
                episodes.every((row) => row.isResumeHint);

      Widget page(bool hasFrame) {
        final waiting =
            !_initializedWatchRoute || playback.blocking || !hasFrame;
        return EpisodeWatchPage(
          item: item,
          episodes: episodes.isEmpty && episode != null ? [episode] : episodes,
          episodesLoading: episodesLoading,
          current: episode,
          expanded: _episodeFullscreen || _episodeInPip,
          inPip: _episodeInPip,
          displayTarget: _measureViewport(const SizedBox.expand()),
          onPlay: _playFromEpisodePage,
          player: _buildPlayerViewport(
            isLoading: isLoading,
            startupArtwork: waiting || errorMessage != null
                ? EpisodeStartupArtwork(
                    still: AppImageFallbacks.optional(episode?.posterUrl),
                    fallback: AppImageFallbacks.banner(
                      bannerUrl: item.bannerUrl,
                      posterUrl: item.posterUrl,
                    ),
                  )
                : null,
            waitingForEpisodeFrame: waiting,
            episodePlaybackError: _initializedWatchRoute ? errorMessage : null,
          ),
        );
      }

      final usesVideoView = playback.useAdaptiveEngine || _player == null;
      return EpisodePageBackScope(
        allowSwipe: !_episodeFullscreen && !_episodeInPip && !_isExiting,
        // A vetoed pop (e.g. Android Back with the gear open) dismisses
        // the overlay first, using the same guard as the standalone player.
        onBack: () => unawaited(popCallback(false, null)),
        onPopped: _onEpisodePopped,
        child: EpisodeFrameReadinessBuilder(
          videoViewSize: usesVideoView ? _videoViewController.videoSize : null,
          hasMediaKitFrame:
              !usesVideoView && _hasEpisodeFrame(false, playback.sourceSession),
          builder: (_, hasFrame) => page(hasFrame),
        ),
      );
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: popCallback,
      child: Scaffold(
        body: _measureViewport(_buildPlayerViewport(isLoading: isLoading)),
      ),
    );
  }

  Widget _buildPlayerViewport({
    required bool isLoading,
    Widget? startupArtwork,
    bool waitingForEpisodeFrame = false,
    String? episodePlaybackError,
  }) {
    final inlinePortrait =
        _usesEpisodePage &&
        !_episodeFullscreen &&
        !_episodeInPip &&
        context.isHandset &&
        MediaQuery.orientationOf(context) == Orientation.portrait;
    return PlayerLtr(
      child: Focus(
        focusNode: _rootFocusNode,
        autofocus: true,
        onKeyEvent: _handleKey,
        child: Shortcuts(
          shortcuts: const <ShortcutActivator, Intent>{
            SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
          },
          child: ClipRect(
            clipper: inlinePortrait ? const _PortraitPlayerClipper() : null,
            child: ColoredBox(
              color: Colors.black,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  RepaintBoundary(
                    child: ValueListenableBuilder<BoxFit>(
                      valueListenable: _videoFit,
                      builder: (_, fit, _) => Center(
                        child: Consumer(
                          builder: (context, ref, _) {
                            final useAdaptive = ref.watch(
                              playerControllerProvider.select(
                                (s) => s.useExoPlayer,
                              ),
                            );
                            final videoView = _videoViewController;
                            final videoController = _videoController;
                            final video =
                                videoView is TizenAvPlayVideoController
                                ? TizenAvPlayVideoView(
                                    controller: videoView,
                                    videoFit: fit,
                                  )
                                : useAdaptive || videoController == null
                                ? vv.VideoView(
                                    controller: videoView,
                                    videoFit: fit,
                                  )
                                : Video(
                                    controller: videoController,
                                    fit: fit,
                                    filterQuality: videoTextureFilterQuality(
                                      defaultTargetPlatform,
                                    ),
                                    subtitleViewConfiguration:
                                        const SubtitleViewConfiguration(
                                          visible: false,
                                          style: TextStyle(
                                            color: Colors.transparent,
                                          ),
                                        ),
                                    controls: (state) =>
                                        const SizedBox.shrink(),
                                  );
                            // The rail's handle can paint below the
                            // picture in the portrait watch page.
                            // Removing a wrapper on rotation also removes
                            // the actual video texture. Only switch clipping.
                            return ClipRect(
                              clipBehavior: inlinePortrait
                                  ? Clip.hardEdge
                                  : Clip.none,
                              child: video,
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                  PlayerSubtitleOverlay(
                    controller: _videoController,
                    controlsVisible: _controlsVisible,
                  ),
                  Positioned.fill(
                    child: startupArtwork ?? const SizedBox.shrink(),
                  ),
                  Positioned.fill(
                    child: RepaintBoundary(
                      child: AnimeWitcherPlayerControls(
                        platformService: _platformService,
                        key: _controlsKeyFinal,
                        isLoading: isLoading,
                        player: _player,
                        videoViewController: _videoViewController,
                        title: widget.item.title,
                        backdropUrl: widget.item.backdropImageUrl,
                        logoUrl: widget.item.logoUrl,
                        onResize: _updateResizeMode,
                        onBackPointer: _handleBack,
                        onToggleEpisodeFullscreen: _usesEpisodePage
                            ? _toggleEpisodeFullscreen
                            : null,
                        onChooseStartupEpisode: _usesEpisodePage
                            ? _playFromEpisodePage
                            : null,
                        episodeFullscreen: _episodeFullscreen,
                        waitingForEpisodeFrame: waitingForEpisodeFrame,
                        episodePlaybackError: episodePlaybackError,
                        onPipChanged: _usesEpisodePage
                            ? _onEpisodePipChanged
                            : null,
                        onRequestRootFocus: () => _rootFocusNode.requestFocus(),
                        onVisibilityChanged: (visible) {
                          if (!mounted) return;
                          _controlsVisible.value = visible;
                          _publishPersistentPlayerHeader(
                            controlsVisible: visible,
                          );
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _measureViewport(Widget child) =>
      NotificationListener<SizeChangedLayoutNotification>(
        onNotification: (_) {
          _scheduleDisplayGeometry();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !_isExiting && _player != null) {
              _playerController.upscalingViewportChanged(_player!);
            }
          });
          return false;
        },
        child: SizeChangedLayoutNotifier(key: _playerViewport, child: child),
      );
}

class _PortraitPlayerClipper extends CustomClipper<Rect> {
  const _PortraitPlayerClipper();

  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, size.width, size.height + 8);

  @override
  bool shouldReclip(_PortraitPlayerClipper oldClipper) => false;
}

class AnimeWitcherEmbeddedSubtitleView extends ConsumerStatefulWidget {
  final Player player;
  final bool controlsVisible;

  const AnimeWitcherEmbeddedSubtitleView({
    super.key,
    required this.player,
    required this.controlsVisible,
  });

  @override
  ConsumerState<AnimeWitcherEmbeddedSubtitleView> createState() =>
      _AnimeWitcherEmbeddedSubtitleViewState();
}

class _AnimeWitcherEmbeddedSubtitleViewState
    extends ConsumerState<AnimeWitcherEmbeddedSubtitleView> {
  bool _customFontLoaded = false;

  @override
  void initState() {
    super.initState();
    _loadCustomFontIfNeeded();
  }

  @override
  void didUpdateWidget(covariant AnimeWitcherEmbeddedSubtitleView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _loadCustomFontIfNeeded();
  }

  Future<void> _loadCustomFontIfNeeded() async {
    final settings = ref.read(playerSettingsProvider).value;
    if (settings == null) return;

    final path = settings.subTypefaceFilePath;
    if (path != null && path.isNotEmpty && !_customFontLoaded) {
      try {
        if (await loadCustomSubtitleFont(path) && mounted) {
          setState(() => _customFontLoaded = true);
        }
      } catch (e) {
        debugPrint("Failed to load custom font: $e");
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings =
        ref.watch(playerSettingsProvider).value ?? const PlayerSettings();

    return StreamBuilder<List<String>>(
      stream: widget.player.stream.subtitle,
      initialData: const [],
      builder: (context, snapshot) {
        final lines = snapshot.data ?? const [];
        if (lines.isEmpty) return const SizedBox.shrink();

        final textStyle = subtitleTextStyle(
          settings,
          customFontLoaded: _customFontLoaded,
        );

        final edgeColor = Color(settings.subEdgeColor);

        final alignmentCode = settings.subAlignment ?? 2;
        final alignment = switch (alignmentCode) {
          1 => Alignment.bottomLeft,
          3 => Alignment.bottomRight,
          4 => Alignment.centerLeft,
          5 => Alignment.center,
          6 => Alignment.centerRight,
          7 => Alignment.topLeft,
          8 => Alignment.topCenter,
          9 => Alignment.topRight,
          _ => Alignment.bottomCenter, // 2
        };

        final crossAxisAlignment = switch (alignmentCode) {
          1 || 4 || 7 => CrossAxisAlignment.start,
          3 || 6 || 9 => CrossAxisAlignment.end,
          _ => CrossAxisAlignment.center,
        };

        final textAlign = switch (alignmentCode) {
          1 || 4 || 7 => TextAlign.left,
          3 || 6 || 9 => TextAlign.right,
          _ => TextAlign.center,
        };

        Widget buildTextLine(String line) {
          // Clean formatting tags (like HTML tags <...> or ASS tags {...})
          var cleanedLine = line
              .replaceAll(RegExp(r'<[^>]*>'), '')
              .replaceAll(RegExp(r'\{[^}]*\}'), '')
              .trim();

          if (settings.subUpperCase) {
            cleanedLine = cleanedLine.toUpperCase();
          }

          if (cleanedLine.isEmpty) return const SizedBox.shrink();

          final List<Widget> children = [];

          // Edge type outline
          if (settings.subEdgeType == 1) {
            children.add(
              Text(
                cleanedLine,
                style: textStyle.copyWith(
                  color: null,
                  foreground: Paint()
                    ..style = PaintingStyle.stroke
                    ..strokeWidth = settings.subEdgeSize ?? 2.0
                    ..color = edgeColor,
                ),
                textAlign: textAlign,
              ),
            );
          }

          List<Shadow>? shadows;
          if (settings.subEdgeType == 2) {
            shadows = [
              Shadow(
                offset: const Offset(-1, -1),
                color: edgeColor.withValues(alpha: 0.5),
              ),
              Shadow(
                offset: const Offset(1, 1),
                color: Colors.white.withValues(alpha: 0.5),
              ),
            ];
          } else if (settings.subEdgeType == 3) {
            shadows = [
              Shadow(
                offset: const Offset(2, 2),
                blurRadius: 2.0,
                color: edgeColor,
              ),
            ];
          } else if (settings.subEdgeType == 4) {
            shadows = [
              Shadow(offset: const Offset(1, 1), color: edgeColor),
              Shadow(
                offset: const Offset(2, 2),
                color: edgeColor.withValues(alpha: 0.5),
              ),
            ];
          }

          children.add(
            Text(
              cleanedLine,
              style: textStyle.copyWith(shadows: shadows),
              textAlign: textAlign,
            ),
          );

          Widget resultLine = Stack(children: children);

          final bgColor = Color(settings.subBackgroundColor);
          if (bgColor.a > 0 && settings.subBackgroundOpacity > 0) {
            final paddingVal =
                2.0 + (settings.subBackgroundRadius ?? 0.0) * 0.5;
            resultLine = Container(
              padding: EdgeInsets.symmetric(
                horizontal: paddingVal,
                vertical: 2.0,
              ),
              decoration: BoxDecoration(
                color: bgColor.withValues(alpha: settings.subBackgroundOpacity),
                borderRadius: settings.subBackgroundRadius != null
                    ? BorderRadius.circular(settings.subBackgroundRadius!)
                    : BorderRadius.zero,
              ),
              child: resultLine,
            );
          }

          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 2.0),
            child: resultLine,
          );
        }

        return Positioned.fill(
          child: SafeArea(
            top: alignment.y < 0,
            bottom: alignment.y > 0,
            child: Padding(
              padding: EdgeInsets.only(
                left: 20.0,
                right: 20.0,
                top: 0.0,
                bottom: alignment.y > 0
                    ? (widget.controlsVisible ? 60.0 : 20.0)
                    : 0.0,
              ),
              child: Align(
                alignment: alignment,
                child: Transform.translate(
                  offset: Offset(
                    0.0,
                    alignment.y >= 0
                        ? -settings.subElevation.toDouble()
                        : settings.subElevation.toDouble(),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: crossAxisAlignment,
                    children: lines.map(buildTextLine).toList(),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
