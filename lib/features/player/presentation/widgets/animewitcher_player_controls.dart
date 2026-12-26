import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'package:flutter/gestures.dart' show kDoubleTapSlop, kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons_200.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart' hide PlayerState;
import 'package:screen_brightness/screen_brightness.dart';
import 'package:flutter_volume_controller/flutter_volume_controller.dart';
import 'package:video_view/video_view.dart' as vv;

import '../../../../l10n/generated/app_localizations.dart';
import '../episode_navigation.dart';
import '../playback_chrome_deadline.dart';
import '../player_controller.dart';
import '../player_shortcuts.dart';
import '../../../details/presentation/playback_launcher.dart';
import '../../../details/presentation/source_picker.dart';
import '../../../../core/services/notification_service.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../settings/presentation/player_settings_provider.dart';
import '../../../../core/providers/device_info_provider.dart';
import '../../../../core/utils/responsive_breakpoints.dart';
import '../../../../core/utils/catalog_title.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../core/utils/media_display_labels.dart';
import 'episode_chrome_motion.dart';
import 'player_stream_widgets.dart';
import 'player_control_components.dart';
import 'next_episode_overlay.dart';
import 'player_side_panel.dart';
import 'player_bottom_sheets.dart';
import 'player_osd_overlay.dart';
import 'skip_segment_overlay.dart';
import 'player_settings_panel.dart';
import 'hotstar_player_style.dart';
import '../player_platform_service.dart';
import '../player_pip.dart';
import '../../../../core/platform/platform_capabilities.dart';
import '../player_chrome_actions.dart';
import '../player_gesture_handler.dart';
import 'player_metadata_scrim.dart';
import '../../data/adaptive_line_source.dart';
import '../../data/anime4k.dart';
import '../../data/upscaling_runtime.dart' show UpscalingMutations;
import 'anime4k_player_sheet.dart';

enum _EpisodeStep { previous, next, story }

class AnimeWitcherPlayerControls extends ConsumerStatefulWidget {
  final Player? player;
  final PlayerPlatformService platformService;
  final vv.VideoController? videoViewController;
  final String? title;
  final VoidCallback? onBackPointer;
  final VoidCallback? onToggleEpisodeFullscreen;
  final Future<void> Function(Episode)? onChooseStartupEpisode;
  final ValueChanged<bool>? onPipChanged;
  final bool episodeFullscreen;
  final bool waitingForEpisodeFrame;
  final String? episodePlaybackError;

  bool get hasEpisodePage => onToggleEpisodeFullscreen != null;
  bool get inline => hasEpisodePage && !episodeFullscreen;
  final List<StreamResult>? streams;
  final StreamResult? currentStream;

  final void Function(StreamResult)? onStreamSelected;
  final void Function(BoxFit)? onResize;
  final void Function(bool)? onVisibilityChanged;

  /// Called when the chrome hides so the parent can return focus to its
  /// persistent root handler node (which lives outside the ExcludeFocus
  /// subtree). This is the single mechanism that keeps D-pad alive after the
  /// controls auto-hide â replacing the old `primaryFocus.unfocus()` dance.
  final VoidCallback? onRequestRootFocus;
  final String? backdropUrl;
  final String? logoUrl;

  const AnimeWitcherPlayerControls({
    super.key,
    required this.player,
    required this.platformService,
    this.videoViewController,
    this.title,
    this.onBackPointer,
    this.onToggleEpisodeFullscreen,
    this.onChooseStartupEpisode,
    this.onPipChanged,
    this.episodeFullscreen = false,
    this.waitingForEpisodeFrame = false,
    this.episodePlaybackError,
    this.streams,
    this.currentStream,
    this.onStreamSelected,
    this.onResize,
    this.onVisibilityChanged,
    this.onRequestRootFocus,
    this.backdropUrl,
    this.logoUrl,
    this.isLoading = false,
  });

  final bool isLoading;

  @override
  ConsumerState<AnimeWitcherPlayerControls> createState() =>
      AnimeWitcherPlayerControlsState();
}

class AnimeWitcherPlayerControlsState
    extends ConsumerState<AnimeWitcherPlayerControls>
    with SingleTickerProviderStateMixin {
  bool _isVisible = false;
  bool _isIpad = false;
  bool _isTv = false;
  bool _isInPip = false;
  bool _pipAvailable = false;

  ({
    List<Episode>? episodes,
    String currentUrl,
    Episode? anchor,
    bool includeFillerStory,
    ({Episode? previous, Episode? next, Episode? story}) neighbors,
  })?
  _navigationSnapshot;

  ({
    Object token,
    PlayerController controller,
    int sourceId,
    int streamIndex,
    String? activeEpisode,
    Episode? anchor,
    Episode target,
  })?
  _episodeChoice;

  ({Episode? previous, Episode? next, Episode? story}) _chromeNavigation(
    PlayerController player,
    Episode? episode,
    bool includeFillerStory,
  ) {
    final episodes = player.multimediaItem?.episodes;
    final currentUrl = episode?.url ?? player.currentEpisodeUrl ?? '';
    final before = _navigationSnapshot;
    // The controller replaces the catalogue list when switching sources/items.
    // Chrome-only changes should not repeat a scan of that catalogue.
    if (before != null &&
        identical(before.episodes, episodes) &&
        before.currentUrl == currentUrl &&
        samePlaybackEpisode(before.anchor, episode) &&
        before.includeFillerStory == includeFillerStory) {
      return before.neighbors;
    }
    final neighbors = episodeChromeNavigation(
      episodes: episodes,
      currentEpisode: episode,
      currentEpisodeUrl: currentUrl,
      includeFillerStory: includeFillerStory,
    );
    _navigationSnapshot = (
      episodes: episodes,
      currentUrl: currentUrl,
      anchor: episode,
      includeFillerStory: includeFillerStory,
      neighbors: neighbors,
    );
    return neighbors;
  }

  ({Episode episode, String label, bool english})? _episodeHeading;

  String? _episodeHeadingFor(Episode? episode) {
    if (episode == null) {
      _episodeHeading = null;
      return null;
    }
    final english = appUsesEnglish(context);
    final previous = _episodeHeading;
    // The same URL can receive new metadata. Only reuse the label for the
    // same immutable episode, not another episode judged equal by URL.
    if (previous != null &&
        identical(previous.episode, episode) &&
        previous.english == english) {
      return previous.label;
    }
    final episodeLabel = localizedEpisodeLabel(
      context,
      episode: episode.episode,
      title: episode.name,
      aniZipEnglishTitle: episode.aniZipEnglishTitle,
      isFinal: episode.isFinal,
      serverName: episode.serverName,
    );
    final primary = episodeLabel.primary.trim();
    final title = episodeLabel.secondary.trim();
    final label = primary.isEmpty
        ? title
        : title.isEmpty || primary == title
        ? primary
        : '$primary : $title';
    _episodeHeading = (episode: episode, label: label, english: english);
    return label;
  }

  late final VoidCallback _popFromTopBar = () => context.pop();
  ({
    String title,
    String? caption,
    VoidCallback onBack,
    bool isTv,
    bool episodeHeader,
    bool showScrim,
    PlayerTopBar child,
  })?
  _topBar;

  bool get _portraitWatchHeader =>
      widget.inline &&
      context.isHandset &&
      MediaQuery.orientationOf(context) == Orientation.portrait;

  // Match the episode route's orientation service for presentation. Native
  // integrations (PiP, brightness, etc.) still check the actual host OS.
  bool get _touchChrome =>
      !_isTv &&
      (widget.hasEpisodePage
          ? !kIsWeb &&
                (defaultTargetPlatform == TargetPlatform.android ||
                    defaultTargetPlatform == TargetPlatform.iOS)
          : Platform.isAndroid || Platform.isIOS);

  bool get _showRotate => ref.watch(
    playerSettingsProvider.select((s) => s.asData?.value.showRotate ?? true),
  );

  bool get _canRotate =>
      _touchChrome &&
      (widget.hasEpisodePage
          ? widget.episodeFullscreen
          : Platform.isAndroid || (Platform.isIOS && !_isIpad));

  String get _episodeRotateLabel =>
      MediaQuery.orientationOf(context) == Orientation.landscape
      ? appText(
          context,
          english: 'Rotate to portrait',
          arabic: 'تدوير إلى الوضع العمودي',
        )
      : appText(
          context,
          english: 'Rotate to landscape',
          arabic: 'تدوير إلى الوضع الأفقي',
        );

  PlayerTopBar _topBarFor(String title, String? caption) {
    final onBack = widget.onBackPointer ?? _popFromTopBar;
    final previous = _topBar;
    final episodeHeader = widget.hasEpisodePage;
    final showScrim = !_portraitWatchHeader;
    if (previous != null &&
        previous.title == title &&
        previous.caption == caption &&
        previous.onBack == onBack &&
        previous.isTv == _isTv &&
        previous.episodeHeader == episodeHeader &&
        previous.showScrim == showScrim) {
      return previous.child;
    }
    final child = PlayerTopBar(
      title: title,
      episodeLabel: caption,
      onBack: onBack,
      isTv: _isTv,
      backFocusNode: _backFocusNode,
      useEpisodeInsets: episodeHeader,
      showScrim: showScrim,
    );
    _topBar = (
      title: title,
      caption: caption,
      onBack: onBack,
      isTv: _isTv,
      episodeHeader: episodeHeader,
      showScrim: showScrim,
      child: child,
    );
    return child;
  }

  Widget _rotationButton() {
    final button = PlayerIconButton(
      icon: LucideIcons200.rotateCw,
      iconBuilder: (color, size) => RotateScreenIcon(size: size, color: color),
      tooltip: widget.hasEpisodePage
          ? _episodeRotateLabel
          : AppLocalizations.of(context)!.rotate,
      onPressed: _toggleOrientation,
      isTv: _isTv,
    );
    return widget.hasEpisodePage ? MergeSemantics(child: button) : button;
  }

  Widget _episodeFullscreenButton() => PlayerIconButton(
    key: const ValueKey<String>('episode-fullscreen'),
    icon: widget.episodeFullscreen
        ? LucideIcons200.minimize
        : LucideIcons200.maximize,
    tooltip: widget.episodeFullscreen
        ? appText(context, english: 'Exit fullscreen', arabic: 'تصغير الفيديو')
        : AppLocalizations.of(context)!.fullscreen,
    onPressed: toggleFullscreen,
  );

  void togglePlayPause() => _togglePlay();

  late final _hideDeadline = PlaybackChromeDeadline(
    _onHideDeadline,
    const Duration(seconds: 3),
  );

  // Metadata scrim (Netflix-style info panel on pause, TV/desktop only)
  final GlobalKey<PlayerMetadataScrimState> _metadataScrimKey = GlobalKey();
  bool _isLocked = false;

  // Seek animation state
  late final AnimationController _seekAnimController;
  late final Animation<double> _seekFade;
  late final Animation<double> _seekScale;
  late final _seekOverlayDeadline = PlaybackChromeDeadline(
    _clearSeekFeedback,
    const Duration(seconds: 1),
  );
  // A repeated seek (or the trailing timeout) changes only the kick. The
  // backend still drives progress independently of this animation.
  final _seekFeedback = ValueNotifier<({int seconds, bool left})?>(null);
  late final _seekOverlay = ValueListenableBuilder(
    valueListenable: _seekFeedback,
    builder: (_, feedback, _) => feedback == null
        ? const SizedBox.shrink()
        : Align(
            alignment: Alignment(feedback.left ? -0.84 : 0.84, 0),
            // On a phone the label can overlap the seek button. Leave
            // repeat taps (and picture gestures) to the controls beneath.
            child: IgnorePointer(
              child: _buildKickAnimation(feedback.seconds, feedback.left),
            ),
          ),
  );

  /// Which of fit / zoom / stretch the picture is currently drawn with.
  ///
  /// Synced from the setting rather than assumed: the screen honours the
  /// default resize mode at startup while this counter began at fit, so on
  /// any other default the first press "changed" the mode to the one already
  /// showing and the button looked dead.
  int _resizeMode = 0;

  /// Whether the desktop ⚙ panel (picture and speed) is open.
  bool _settingsOpen = false;
  bool _focusRecoverySettingsOnOpen = false;
  int _qualityVisit = 0;
  int _qualityRequest = 0;
  bool _anime4kSheetOpen = false;
  Completer<void>? _rateDialog;
  bool _blockingSurfaceActive = false;
  // Separate queues: a pending base-mode write must never block darkening.
  final _modeWrites = UpscalingMutations();
  final _lineWrites = UpscalingMutations();

  static const List<BoxFit> _resizeModes = <BoxFit>[
    BoxFit.contain,
    BoxFit.cover,
    BoxFit.fill,
  ];

  int _resizeIndexFor(String? mode) => switch (mode) {
    'Zoom' => 1,
    'Stretch' => 2,
    _ => 0,
  };
  bool _touchHeldForSpeed = false;
  double? _speedBeforeTouchHold;
  PlayerController? _touchSpeedController;

  Object? _boundBackend;
  bool get _usingNative => _boundBackend is vv.VideoController;
  final _backendSubscriptions = <StreamSubscription<dynamic>>[];
  late bool _isPlaying;
  late Duration _duration;

  final List<StreamSubscription<dynamic>> _subscriptions = [];

  PlayerPlatformService get _platformService => widget.platformService;
  Object? _windowRequest;
  late final int _deviceControlSession;
  late final PlayerGestureHandler _deviceGestureHandler;
  // This child subscribes to gesture changes itself. A clock, title, focus or
  // chrome update does not require the OSD to rebuild with the same callbacks.
  late final _osdOverlay = _makeOsd();
  late final _episodeOsd = _makeOsd(inlinePortrait: true);

  PlayerOSDVolumeOverlay _makeOsd({bool inlinePortrait = false}) =>
      PlayerOSDVolumeOverlay(
        getDuration: () => _duration,
        formatDuration: _formatDuration,
        inlinePortrait: inlinePortrait,
      );
  Offset? _tapPosition;

  /// Double taps are told apart by hand. A double-tap recognizer holds every
  /// tap under it for the double-tap timeout to see whether a second comes,
  /// which made each button, and each tap on the picture, answer about a
  /// third of a second late.
  DateTime? _lastTapAt;
  Offset? _lastTapPoint;
  bool _visibleBeforeTap = false;

  /// True, and forgets the first, when [details] completes a double tap.
  bool _isSecondTap(TapUpDetails details) {
    final now = DateTime.now();
    final last = _lastTapAt;
    final point = _lastTapPoint;
    final second =
        last != null &&
        point != null &&
        now.difference(last) <= kDoubleTapTimeout &&
        (details.globalPosition - point).distance <= kDoubleTapSlop;
    _lastTapAt = second ? null : now;
    _lastTapPoint = second ? null : details.globalPosition;
    return second;
  }

  Duration _animDuration = HotstarPlayerStyle.controlFadeDuration;
  bool _isFullscreen = false;
  bool get isFullscreen => _isFullscreen;
  // The single focus anchor: when the chrome (re)appears on TV we move focus
  // here (the bottom-row play/pause). Directional traversal handles every
  // other movement between controls â no other requestFocus calls exist.
  late final FocusNode _playFocusNode;
  late final FocusNode _backFocusNode;
  late final FocusNode _scrubFocusNode;
  late final FocusNode _nextEpFocusNode;
  late final FocusNode _skipFocusNode;
  bool _isSkipActive = false;
  ProviderSubscription<PlayerState>? _revertMessageSub;
  ProviderSubscription<dynamic>? _pipSettingsSub;

  @override
  void initState() {
    super.initState();
    final deviceProfile = ref.read(deviceProfileProvider).asData?.value;
    _isTv = deviceProfile?.isTv ?? false;
    _resizeMode = _resizeIndexFor(
      ref.read(playerSettingsProvider).asData?.value.defaultResizeMode,
    );
    _isIpad = Platform.isIOS && (deviceProfile?.isTablet ?? false);

    _deviceGestureHandler = ref.read(playerGestureHandlerProvider.notifier);
    _deviceControlSession = _deviceGestureHandler.init(
      getSettings: () async => await ref.read(playerSettingsProvider.future),
      isTv: _isTv,
      isDesktop: PlatformCapabilities.current.isDesktopOS,
      getDuration: () => _duration,
      getPosition: _positionAtSwipeStart,
      canSeek: () => ref.read(playerControllerProvider).canSeek,
      getMaxVolumeLevel: () =>
          ref.read(playerControllerProvider).supportsVolumeBoost ? 2.0 : 1.0,
      onInteraction: () {
        if (!_isVisible) {
          setState(() => _isVisible = true);
          widget.onVisibilityChanged?.call(true);
        }
        _startHideTimer();
      },
      onHideControls: () {
        _cancelHideTimer();
        if (_isVisible && mounted) {
          setState(() => _isVisible = false);
          widget.onVisibilityChanged?.call(false);
        }
      },
      onSeekRelative: (amount) async {
        _seekRelative(amount);
      },
      onSeekTo: (position) =>
          ref.read(playerControllerProvider.notifier).seekTo(position),
      getVolumeLevel: () =>
          ref.read(playerControllerProvider.notifier).getVolumeLevel(),
      setVolumeLevel: (value) =>
          ref.read(playerControllerProvider.notifier).setVolumeLevel(value),
      onVolumeChange: (step) =>
          ref.read(playerControllerProvider.notifier).changeVolume(step),
      toggleMuteLevel: () =>
          ref.read(playerControllerProvider.notifier).toggleMute(),
      onDoubleTapAnimationStart: (isLeft, tapPos, seconds) {
        _showSeekFeedback(
          isLeft: isLeft,
          seconds: seconds,
          tapPosition: tapPos,
        );
      },
    );

    _playFocusNode = FocusNode();
    _backFocusNode = FocusNode(debugLabel: 'back_button');
    _scrubFocusNode = FocusNode(debugLabel: 'controls_scrubber');
    _nextEpFocusNode = FocusNode(debugLabel: 'next_episode_prompt');
    _skipFocusNode = FocusNode(debugLabel: 'skip_segment_prompt');
    if (PlatformCapabilities.current.supportsDeviceVolume) {
      unawaited(
        FlutterVolumeController.updateShowSystemUI(false)
            .catchError((Object error) {
              if (kDebugMode) debugPrint('Volume UI: $error');
            }),
      );
      final volumeChanges = FlutterVolumeController.addListener(
        (value) {
          if (!mounted) return;
          ref.read(playerGestureHandlerProvider.notifier).syncDeviceVolume(value);
        },
        category: AudioSessionCategory.playback,
        emitOnStart: false,
      );
      volumeChanges.onError((Object error) {
        if (kDebugMode) debugPrint('Device volume listener: $error');
      });
      _subscriptions.add(volumeChanges);
    }
    if (PlatformCapabilities.current.supportsDeviceBrightness) {
      _subscriptions.add(
        ScreenBrightness().onSystemScreenBrightnessChanged.listen(
          (value) {
            if (!mounted) return;
            ref
                .read(playerGestureHandlerProvider.notifier)
                .syncDeviceBrightness(value);
          },
          onError: (Object error) {
            if (kDebugMode) debugPrint('Device brightness listener: $error');
          },
        ),
      );
    }
    _bindBackend();

    _seekAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    );
    // Curves stay attached to the same controller for the entire session.
    // These are forward-only transforms and need no status listeners.
    _seekFade = _seekAnimController.drive(
      CurveTween(curve: Curves.easeOutCubic),
    );
    _seekScale = _seekAnimController
        .drive(CurveTween(curve: Curves.easeOut))
        .drive(Tween<double>(begin: 0.94, end: 1.0));
    // The short controller animates the entrance; a separate one-second timer
    // keeps the cumulative seek value visible between repeated seeks.

    // PiP is Android phone/tablet-only — never register the handler on TV or iOS.
    _pipAvailable = Platform.isAndroid && !_isTv;
    if (_pipAvailable) {
      PlayerPip.channel.setMethodCallHandler((call) async {
        switch (call.method) {
          case 'pipModeChanged':
            final mode = PlayerPip.modeFromNative(call.arguments);
            final controller = ref.read(playerControllerProvider.notifier);
            controller.setInPip(mode.active);
            if (mounted) {
              _setPipMode(mode.active);
            }
            break;
          case 'play':
            unawaited(ref.read(playerControllerProvider.notifier).play());
            break;
          case 'pause':
            unawaited(ref.read(playerControllerProvider.notifier).pause());
            break;
          case 'seekForward':
            _seekRelative(const Duration(seconds: 10));
            break;
          case 'seekBackward':
            _seekRelative(const Duration(seconds: -10));
            break;
        }
      });
      unawaited(
        _platformService.isPipAvailable().then((available) {
          if (!mounted || available == _pipAvailable) return;
          setState(() => _pipAvailable = available);
        }),
      );
    }
    _pipSettingsSub = ref.listenManual(playerSettingsProvider, (_, _) {
      _syncPipSession();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncPipSession();
    });

    if (widget.streams != null && widget.streams!.isNotEmpty) {
      _isVisible = true;
    }
    // On TV, controls should be visible + focused on the play button as
    // soon as the player opens. Otherwise the user has to nudge â/â on
    // the remote first before the center button responds to select â
    // which is jarring on launch and breaks "press OK to start playing"
    // expectations (B-DPAD-1).
    if (_isTv) {
      _isVisible = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          widget.onVisibilityChanged?.call(true);
          _playFocusNode.requestFocus();
        }
      });
    }
    _startHideTimer();
    FocusManager.instance.addListener(_onFocusChange);

    // Surface fallback messages when the controller restores the previous
    // stream after an unsuccessful switch.
    _revertMessageSub = ref.listenManual<PlayerState>(
      playerControllerProvider,
      (before, next) {
        if (before != null) {
          final backendChanged = before.useExoPlayer != next.useExoPlayer;
          if (backendChanged ||
              before.sourceSessionId != next.sourceSessionId ||
              before.activeEpisodeUrl != next.activeEpisodeUrl ||
              !next.supportsPlaybackSpeed) {
            _invalidateRateDialog();
          }
          if (backendChanged ||
              before.sourceSessionId != next.sourceSessionId ||
              before.currentStreamIndex != next.currentStreamIndex ||
              before.activeEpisodeUrl != next.activeEpisodeUrl ||
              (!before.showEpisodeList && next.showEpisodeList) ||
              (!before.isLoading && next.isLoading) ||
              (!before.uiPhase.fullscreenBlocking &&
                  next.uiPhase.fullscreenBlocking)) {
            _cancelPictureGestures();
          } else if (before.canSeek && !next.canSeek) {
            _deviceGestureHandler.cancelHorizontalDrag();
          }
          if (backendChanged && _bindBackend()) {
            if (_isPlaying) {
              _startHideTimer();
            } else {
              _cancelHideTimer();
            }
            _syncPipSession();
            if (mounted) setState(() {});
          }
        }
        final msg = ref
            .read(playerControllerProvider.notifier)
            .consumeRevertMessage();
        if (msg != null && mounted) {
          ref.read(notificationServiceProvider).showInfo(msg);
        }
      },
    );
  }

  @override
  void didUpdateWidget(AnimeWitcherPlayerControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.platformService, widget.platformService)) {
      _windowRequest = null;
      _isFullscreen = false;
    }
    if ((identical(oldWidget.player, widget.player) &&
            identical(
              oldWidget.videoViewController,
              widget.videoViewController,
            )) ||
        !_bindBackend()) {
      return;
    }
    // A native controller may attach after the route has mounted, without
    // changing provider state. Don't publish gesture state during build.
    final active = _boundBackend;
    _cancelHideTimer();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(active, _boundBackend)) return;
      _cancelPictureGestures();
      if (_isPlaying) _startHideTimer();
      _metadataScrimKey.currentState?.resetSchedule();
      _updateOrientation();
    });
  }

  @override
  void dispose() {
    _invalidateRateDialog();
    _unbindBackend();
    final touchSpeedController = _touchSpeedController;
    if (_touchHeldForSpeed &&
        touchSpeedController != null &&
        !touchSpeedController.isDisposed) {
      unawaited(
        touchSpeedController
            .setPlaybackSpeed(_speedBeforeTouchHold ?? 1.0)
            .catchError((Object error) {
              if (kDebugMode) {
                debugPrint('Failed to restore playback speed: $error');
              }
            }),
      );
    }
    FocusManager.instance.removeListener(_onFocusChange);
    for (final s in _subscriptions) {
      s.cancel();
    }
    _subscriptions.clear();
    // Use the handler that owns this session: WidgetRef is already unmounted.
    _deviceGestureHandler.detachDeviceControls(session: _deviceControlSession);
    _pipSettingsSub?.close();
    _revertMessageSub?.close();
    _playFocusNode.dispose();
    _backFocusNode.dispose();
    _scrubFocusNode.dispose();
    _nextEpFocusNode.dispose();
    _skipFocusNode.dispose();
    _hideDeadline.cancel();
    _seekOverlayDeadline.cancel();
    _seekFeedback.dispose();
    _seekAnimController.dispose();
    if (PlatformCapabilities.current.supportsDeviceVolume) {
      unawaited(
        FlutterVolumeController.updateShowSystemUI(true)
            .catchError((Object error) {
              if (kDebugMode) debugPrint('Failed to restore volume UI: $error');
            }),
      );
    }
    // Clear the PiP method channel handler to prevent a stale handler from
    // accessing the disposed provider after the player exits.
    if (Platform.isAndroid && !_isTv) {
      unawaited(
        _platformService.updatePipSession(
          active: false,
          enabled: false,
          isPlaying: false,
        ),
      );
      PlayerPip.channel.setMethodCallHandler(null);
    }
    super.dispose();
  }

  void _updateOrientation([Size? videoViewSize]) {
    final useExo = ref.read(
      playerControllerProvider.select((s) => s.useExoPlayer),
    );
    if (useExo && widget.videoViewController != null) {
      final size = videoViewSize ?? widget.videoViewController!.videoSize.value;
      final orientation = widget.videoViewController!.orientation.value;

      if (size.width > 0 && size.height > 0) {
        // Swap dimensions if orientation is 90 or 270 degrees
        final isLandscape = orientation == 1 || orientation == 3;
        final w = isLandscape ? size.height : size.width;
        final h = isLandscape ? size.width : size.height;

        _platformService.updateOrientation(w.toInt(), h.toInt());
      }
    } else if (widget.player != null) {
      final video = widget.player!.state;
      _platformService.updateOrientation(video.width, video.height);
    }
    _syncPipSession();
  }

  (int, int)? _videoSize() {
    try {
      final useExo = ref.read(
        playerControllerProvider.select((s) => s.useExoPlayer),
      );
      if (useExo && widget.videoViewController != null) {
        final size = widget.videoViewController!.videoSize.value;
        if (size.width > 0 && size.height > 0) {
          return (size.width.round(), size.height.round());
        }
      }
      final video = widget.player?.state;
      final width = video?.width;
      final height = video?.height;
      if (width != null && height != null && width > 0 && height > 0) {
        return (width, height);
      }
    } catch (e) {
      if (kDebugMode) debugPrint('Player video size: $e');
    }
    return null;
  }

  void _syncPipSession() {
    if (!Platform.isAndroid || _isTv) return;
    try {
      final settings =
          ref.read(playerSettingsProvider).asData?.value ??
          const PlayerSettings();
      final size = _videoSize();
      unawaited(
        _platformService.updatePipSession(
          active: true,
          enabled: settings.showPip,
          isPlaying: _isPlaying,
          width: size?.$1,
          height: size?.$2,
        ),
      );
    } catch (e) {
      if (kDebugMode) debugPrint('PIP session sync: $e');
    }
  }

  Future<void> _enterPip() async {
    final controller = ref.read(playerControllerProvider.notifier);
    final size = _videoSize();

    controller.setInPip(true);
    final ok = await _platformService.enterPip(
      isPlaying: _isPlaying,
      width: size?.$1,
      height: size?.$2,
    );
    if (!ok) {
      controller.setInPip(false);
      if (mounted) {
        final l10n = AppLocalizations.of(context);
        if (l10n != null) {
          ref.read(notificationServiceProvider).showError(l10n.pipUnavailable);
        }
      }
      return;
    }
    if (mounted) _setPipMode(true);
  }

  void _setPipMode(bool active) {
    if (_isInPip == active) return;
    setState(() => _isInPip = active);
    widget.onPipChanged?.call(active);
  }

  void _toggleOrientation() {
    _platformService.toggleOrientation(context);
  }

  Future<void> playNextEpisode() => _playNextEpisodeWithSourcePicker();

  Future<void> playPreviousEpisode() => _playPreviousEpisodeWithSourcePicker();

  Future<void> _playNextEpisodeWithSourcePicker() =>
      _chooseEpisodeSource(_EpisodeStep.next);

  Future<void> _playPreviousEpisodeWithSourcePicker() =>
      _chooseEpisodeSource(_EpisodeStep.previous);

  /// Jumps past a run of filler to the next episode that carries story.
  Future<void> _playStoryEpisodeWithSourcePicker() =>
      _chooseEpisodeSource(_EpisodeStep.story);

  Future<void> _chooseEpisodeSource(_EpisodeStep step) async {
    final controller = ref.read(playerControllerProvider.notifier);
    Episode? destination() => switch (step) {
      _EpisodeStep.previous => controller.previousEpisode,
      _EpisodeStep.next => controller.nextEpisode,
      _EpisodeStep.story => controller.nextStoryEpisodeOrNull,
    };

    final episode = destination();
    final item = controller.multimediaItem;
    if (episode == null || item == null) return;
    final route = ModalRoute.of(context);
    final playback = ref.read(playerControllerProvider);
    // Compare the published session identity, which can be null before the
    // backend attaches. The imperative URL getter assumes an attached player.
    final before = playback.activeEpisodeUrl;
    final anchor = controller.currentEpisode;
    final pending = _episodeChoice;
    // The timer and transport can target the same episode in one frame,
    // before the prompt has rebuilt and paused. Do not start a second picker.
    if (pending != null &&
        identical(pending.controller, controller) &&
        pending.sourceId == playback.sourceSessionId &&
        pending.streamIndex == playback.currentStreamIndex &&
        pending.activeEpisode == before &&
        samePlaybackEpisode(pending.anchor, anchor) &&
        samePlaybackEpisode(pending.target, episode)) {
      return;
    }
    final choice = (
      token: Object(),
      controller: controller,
      sourceId: playback.sourceSessionId,
      streamIndex: playback.currentStreamIndex,
      activeEpisode: before,
      anchor: anchor,
      target: episode,
    );

    bool stillOwnsChoice() {
      if (!mounted ||
          route?.isCurrent == false ||
          !identical(_episodeChoice?.token, choice.token)) {
        return false;
      }
      final current = ref.read(playerControllerProvider.notifier);
      final active = ref.read(playerControllerProvider);
      final currentItem = current.multimediaItem;
      return identical(current, controller) &&
          active.sourceSessionId == choice.sourceId &&
          active.currentStreamIndex == choice.streamIndex &&
          active.activeEpisodeUrl == choice.activeEpisode &&
          samePlaybackEpisode(current.currentEpisode, choice.anchor) &&
          currentItem?.url == item.url &&
          currentItem?.provider == item.provider;
    }

    _cancelPictureGestures();
    _cancelHideTimer();
    setState(() => _episodeChoice = choice);
    try {
      final selected = await ref
          .read(playbackLauncherProvider)
          .chooseSourceForItem(context, item, episode.url, episode: episode);
      if (selected == null || !stillOwnsChoice()) return;
      // The list can update without an episode/session change. Never apply
      // source credentials to a different neighbor or audio variant.
      final currentTarget = destination();
      if (currentTarget == null ||
          !samePlaybackEpisode(currentTarget, choice.target)) {
        return;
      }
      if (step == _EpisodeStep.next) {
        await controller.playNextEpisode(selectedSource: selected);
      } else {
        await controller.loadEpisode(currentTarget, selectedSource: selected);
      }
    } catch (_) {
      if (!mounted ||
          !stillOwnsChoice() ||
          !samePlaybackEpisode(destination(), choice.target)) {
        return;
      }
      ref
          .read(notificationServiceProvider)
          .showError(AppLocalizations.of(context)!.playbackError);
    } finally {
      if (mounted && identical(_episodeChoice?.token, choice.token)) {
        setState(() => _episodeChoice = null);
        _startHideTimer();
      }
    }
  }

  Future<void> toggleFullscreen() async {
    final toggleEpisodeFullscreen = widget.onToggleEpisodeFullscreen;
    if (toggleEpisodeFullscreen != null) {
      toggleEpisodeFullscreen();
      return;
    }
    if (_windowRequest != null) return;
    final token = _windowRequest = Object();
    try {
      final full = await _platformService.toggleFullscreen();
      if (!mounted || !identical(_windowRequest, token)) return;
      if (_isFullscreen != full) setState(() => _isFullscreen = full);
    } finally {
      if (identical(_windowRequest, token)) _windowRequest = null;
    }
  }

  Future<void> _handleDoubleTap() async {
    if (_pictureInputBlocked) return;

    // Desktop Double Tap -> Toggle Fullscreen
    try {
      if (context.isDesktop && PlatformCapabilities.current.isDesktopOS) {
        unawaited(toggleFullscreen());
        return;
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('AnimeWitcherPlayerControls._handleDoubleTap: $e');
      }
    }

    if (_blockingSurfaceActive ||
        widget.isLoading ||
        _duration <= Duration.zero) {
      return;
    }
    if (_tapPosition != null) {
      unawaited(
        ref
            .read(playerGestureHandlerProvider.notifier)
            .handleDoubleTap(_tapPosition!, MediaQuery.sizeOf(context).width),
      );
    }
  }

  void _startTouchSpeedHold() {
    if (_pictureInputBlocked ||
        _isTv ||
        !(Platform.isAndroid || Platform.isIOS)) {
      return;
    }
    if (_touchHeldForSpeed) return;
    _touchHeldForSpeed = true;
    _speedBeforeTouchHold = ref.read(playerControllerProvider).playbackSpeed;
    final controller = ref.read(playerControllerProvider.notifier);
    _touchSpeedController = controller;
    unawaited(controller.setPlaybackSpeed(2.0));
    ref
        .read(playerGestureHandlerProvider.notifier)
        .showToast("2.0x", LucideIcons200.fastForward);
  }

  void _endTouchSpeedHold() {
    if (!_touchHeldForSpeed) return;
    final previousSpeed = _speedBeforeTouchHold ?? 1.0;
    _touchHeldForSpeed = false;
    _speedBeforeTouchHold = null;
    _touchSpeedController = null;
    unawaited(
      ref
          .read(playerControllerProvider.notifier)
          .setPlaybackSpeed(previousSpeed),
    );
    ref
        .read(playerGestureHandlerProvider.notifier)
        .showToast(
          "${previousSpeed.toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '')}x",
          LucideIcons200.play,
        );
  }

  // ... (keeping other methods same)

  /// Hand focus back to the parent's persistent root handler node when the
  /// chrome hides. The chrome subtree is `ExcludeFocus`'d while hidden, so the
  /// previously-focused control can no longer receive keys; routing focus to
  /// the always-present root node guarantees the next remote/keyboard press is
  /// seen and re-shows the controls. Replaces the old `unfocus()` dance that
  /// dropped focus into an ancestor scope outside the handler's dispatch path.
  void _returnFocusToRoot() {
    widget.onRequestRootFocus?.call();
  }

  void _toggleVisibility() {
    _animDuration = HotstarPlayerStyle.controlFadeDuration;
    setState(() {
      _isVisible = !_isVisible;
    });
    widget.onVisibilityChanged?.call(_isVisible);
    if (_isVisible) {
      _startHideTimer();
      if (_isTv) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _isVisible) {
            _playFocusNode.requestFocus();
          }
        });
      }
    } else {
      _returnFocusToRoot();
    }
  }

  void hideControls() {
    if (mounted) {
      _hideDeadline.cancel();
      setState(() => _isVisible = false);
      widget.onVisibilityChanged?.call(false);
      _returnFocusToRoot();
      // Reschedule scrim visibility on auto-hide.
      _metadataScrimKey.currentState?.resetSchedule();
    }
  }

  void showControls() {
    if (mounted) {
      setState(() => _isVisible = true);
      widget.onVisibilityChanged?.call(true);
      _startHideTimer();
      // On TV, always restore focus to the play/pause button when controls
      // become visible â autofocus only fires once when the widget first mounts,
      // so after hide/show cycles we must request focus explicitly.
      if (_isTv) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _isVisible) {
            _playFocusNode.requestFocus();
          }
        });
      }
    }
  }

  bool _episodeDrawerAvailable = false;

  /// A request only owns input while a real drawer can be shown.
  bool get _panelOpen =>
      _episodeDrawerAvailable &&
      ref.read(playerControllerProvider).showEpisodeList;

  /// Hide the chrome and suspend auto-hide so a side panel can take over. The
  /// panel handles its own focus (its current/anchor row).
  void _enterPanelMode() {
    _cancelHideTimer();
    if (_isVisible) {
      setState(() => _isVisible = false);
      widget.onVisibilityChanged?.call(false);
    }
  }

  /// Open the episodes side panel.
  void openEpisodesPanel() {
    if (!_episodeDrawerAvailable ||
        _settingsOpen ||
        _anime4kSheetOpen ||
        _rateDialog != null ||
        _episodeChoice != null ||
        _panelOpen) {
      return;
    }
    _cancelPictureGestures();
    _enterPanelMode();
    ref.read(playerControllerProvider.notifier).openEpisodeList();
  }

  /// Close the episodes panel and bring the chrome back with a fresh auto-hide.
  void closeEpisodesPanel() {
    if (!ref.read(playerControllerProvider).showEpisodeList) return;
    ref.read(playerControllerProvider.notifier).closeEpisodeList();
    showControls();
    if (!_settingsOpen && !_isTv) _returnFocusToRoot();
    if (_isTv && _blockingSurfaceActive) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            !_panelOpen &&
            !_settingsOpen &&
            _backFocusNode.context != null) {
          _backFocusNode.requestFocus();
        }
      });
    }
  }

  /// Return whether a visible drawer consumed Back, not a retired request.
  bool closeActivePanel() {
    final wasOpen = _panelOpen;
    closeEpisodesPanel();
    return wasOpen;
  }

  void _onFocusChange() {
    if (_isVisible && mounted) {
      _startHideTimer();
    }
  }

  void _startHideTimer() {
    // Hidden chrome and an active episode panel do not own an idle deadline.
    if (!_isVisible ||
        _panelOpen ||
        _anime4kSheetOpen ||
        _rateDialog != null ||
        _settingsOpen ||
        _episodeChoice != null ||
        _blockingSurfaceActive) {
      _hideDeadline.cancel();
      return;
    }
    if (!_isPlaying) {
      // Paused users own the full metadata delay, not the shorter playback
      // timeout. Hover and remote actions reuse a single trailing deadline.
      _hideDeadline.cancel();
      _metadataScrimKey.currentState?.resetSchedule();
      return;
    }
    _hideDeadline.restart();
  }

  void _onHideDeadline() {
    if (!mounted || !_isPlaying) return;
    setState(() => _isVisible = false);
    widget.onVisibilityChanged?.call(false);
    _returnFocusToRoot();
  }

  void onUserInteraction() {
    if (mounted) {
      if (_panelOpen) return; // panel owns the screen; don't surface chrome
      if (!_isVisible) {
        setState(() => _isVisible = true);
        widget.onVisibilityChanged?.call(true);
        // Controls were hidden and an action (OK / mute / resize) brought
        // them back â restore focus to the play button so the user has a
        // live anchor to navigate from. Without this, OK-while-hidden
        // showed the controls but left nothing focused, stranding D-pad.
        if (_isTv) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _isVisible) {
              _playFocusNode.requestFocus();
            }
          });
        }
      }
      _startHideTimer();
    }
  }

  /// Pure timer cancel. Previously this also force-showed the controls when
  /// they were hidden, which caused them to pop back up unexpectedly on every
  /// pause / buffer / stall / network blip (anywhere the playing-state flips
  /// to false). Cancelling the hide-timer and showing the controls are two
  /// separate concerns â keep them separate.
  void _cancelHideTimer() {
    _hideDeadline.cancel();
  }

  // The page can retain both backend objects. Only the active one owns
  // subscriptions. Rebinding depends on identity, not merely the engine flag.
  bool _bindBackend() {
    final native = ref.read(playerControllerProvider).useExoPlayer
        ? widget.videoViewController
        : null;
    final next = native ?? widget.player;
    if (identical(_boundBackend, next)) return false;
    _unbindBackend();
    _boundBackend = next;
    if (native != null) {
      _isPlaying =
          native.playbackState.value == vv.VideoControllerPlaybackState.playing;
      _duration = Duration(milliseconds: native.mediaInfo.value?.duration ?? 0);
      native.playbackState.addListener(_onVvPlaybackState);
      native.mediaInfo.addListener(_onVvMediaInfo);
      native.videoSize.addListener(_onVvGeometry);
      native.orientation.addListener(_onVvGeometry);
    } else if (widget.player != null) {
      final media = widget.player!.state;
      _isPlaying = media.playing;
      _duration = media.duration;
      final stream = widget.player!.stream;
      _backendSubscriptions.addAll([
        stream.playing.listen(
          _applyPlaying,
          onError: (Object _) => _applyPlaying(false),
        ),
        stream.duration.listen(
          _applyDuration,
          onError: (Object _) => _applyDuration(Duration.zero),
        ),
        stream.width.listen(
          (_) => _updateOrientation(),
          onError: _ignoreGeometryError,
        ),
        stream.height.listen(
          (_) => _updateOrientation(),
          onError: _ignoreGeometryError,
        ),
      ]);
    }
    return true;
  }

  // Retain the last verified orientation until the next dimensions arrive.
  void _ignoreGeometryError(Object _) {}

  void _unbindBackend() {
    final backend = _boundBackend;
    _boundBackend = null;
    if (backend is vv.VideoController) {
      backend.playbackState.removeListener(_onVvPlaybackState);
      backend.mediaInfo.removeListener(_onVvMediaInfo);
      backend.videoSize.removeListener(_onVvGeometry);
      backend.orientation.removeListener(_onVvGeometry);
    }
    for (final subscription in _backendSubscriptions) {
      unawaited(subscription.cancel());
    }
    _backendSubscriptions.clear();
  }

  void _applyPlaying(bool playing) {
    if (!mounted || playing == _isPlaying) return;
    setState(() => _isPlaying = playing);
    if (playing) {
      _startHideTimer();
    } else {
      _cancelHideTimer();
    }
    _metadataScrimKey.currentState?.resetSchedule();
    _syncPipSession();
  }

  void _applyDuration(Duration next) {
    final previous = _duration;
    _duration = next;
    if (next <= Duration.zero) {
      _deviceGestureHandler.cancelHorizontalDrag();
    } else if (mounted && previous <= Duration.zero && !_panelOpen) {
      setState(() => _isVisible = true);
      widget.onVisibilityChanged?.call(true);
      _startHideTimer();
    }
  }

  void _onVvPlaybackState() {
    if (!_usingNative) return;
    final state = widget.videoViewController?.playbackState.value;
    _applyPlaying(state == vv.VideoControllerPlaybackState.playing);
  }

  void _onVvGeometry() {
    if (_usingNative) _updateOrientation();
  }

  void _onVvMediaInfo() {
    if (!_usingNative) return;
    final info = widget.videoViewController?.mediaInfo.value;
    _applyDuration(Duration(milliseconds: info?.duration ?? 0));
    if (widget.videoViewController != null) {
      final size = widget.videoViewController!.videoSize.value;
      if (size.width > 0 && size.height > 0) {
        _updateOrientation(size);
      }
    }
  }
  // ------------------------------------

  void _togglePlay() {
    unawaited(ref.read(playerControllerProvider.notifier).togglePlayPause());
  }

  // Seek swipes only need one position at gesture start. Read the active
  // engine then rather than subscribing to every backend clock event.
  Duration _positionAtSwipeStart() {
    final controller = widget.videoViewController;
    if (controller != null && ref.read(playerControllerProvider).useExoPlayer) {
      return Duration(milliseconds: controller.position.value);
    }
    return widget.player?.state.position ?? Duration.zero;
  }

  void _seekRelative(Duration amount) {
    unawaited(ref.read(playerControllerProvider.notifier).seekRelative(amount));
    _startHideTimer();
  }

  void _toggleLock() {
    _cancelPictureGestures();
    setState(() {
      _isLocked = !_isLocked;
      _isVisible = true;
    });
    // Always start the hide timer: when unlocked, controls auto-hide as normal;
    // when locked, only the unlock button is visible and should also auto-hide.
    _startHideTimer();
  }

  // Keyboard shortcut handlers
  void toggleMute() {
    ref.read(playerGestureHandlerProvider.notifier).toggleMute();
  }

  Future<void> changeVolume(double step) async {
    await ref.read(playerGestureHandlerProvider.notifier).changeVolume(step);
  }

  void _showSeekFeedback({
    required bool isLeft,
    required int seconds,
    required Offset tapPosition,
  }) {
    final total =
        (_seekFeedback.value?.seconds ?? 0) + (isLeft ? -seconds : seconds);
    _tapPosition = tapPosition;
    _seekFeedback.value = (
      seconds: total,
      left: total == 0 ? isLeft : total < 0,
    );
    _seekAnimController.forward(from: 0.0);
    _seekOverlayDeadline.restart();
  }

  void _clearSeekFeedback() {
    if (mounted) _seekFeedback.value = null;
  }

  void triggerSeek(bool isLeft) {
    if (_blockingSurfaceActive || !ref.read(playerControllerProvider).canSeek) {
      return;
    }
    final width = MediaQuery.sizeOf(context).width;
    final settings =
        ref.read(playerSettingsProvider).asData?.value ??
        const PlayerSettings();
    final seconds = settings.seekDuration;

    // The engine first, the flourish after. Rebuilding this tree before
    // asking the player to move put a whole layout pass between the press
    // and the picture, which is felt as a delay on the button — the keyboard
    // hid it because the key repeats.
    _seekRelative(Duration(seconds: isLeft ? -seconds : seconds));

    _showSeekFeedback(
      isLeft: isLeft,
      seconds: seconds,
      tapPosition: Offset(isLeft ? width * 0.25 : width * 0.75, 100),
    );
  }

  /// Jumps to [fraction] of the way through the episode — the number keys.
  ///
  /// Silently does nothing before a duration arrives: a fraction of an unknown
  /// length is not a position, and seeking to zero would be a surprising thing
  /// for the 5 key to do.
  void seekToFraction(double fraction) {
    if (_blockingSurfaceActive ||
        _duration <= Duration.zero ||
        !ref.read(playerControllerProvider).canSeek) {
      return;
    }
    final target = Duration(
      milliseconds: (_duration.inMilliseconds * fraction.clamp(0.0, 1.0))
          .round(),
    );
    unawaited(ref.read(playerControllerProvider.notifier).seekTo(target));
    // Surface the chrome: after a jump you want to see where you landed.
    onUserInteraction();
  }

  /// Steps playback speed by a quarter — the `,` and `.` keys.
  void stepPlaybackSpeed({required bool faster}) {
    final playerState = ref.read(playerControllerProvider);
    if (!playerState.supportsPlaybackSpeed) return;
    final current = playerState.playbackSpeed;
    final next = steppedPlaybackSpeed(
      current,
      faster: faster,
      minSpeed: playerState.minSupportedPlaybackSpeed,
      maxSpeed: playerState.maxPlaybackSpeed,
    );
    // Already at the end of the range: say nothing rather than flashing a
    // toast that reports no change.
    if (next == current) return;

    unawaited(
      ref
          .read(playerControllerProvider.notifier)
          .setPlaybackSpeed(next, persist: true),
    );
    ref
        .read(playerGestureHandlerProvider.notifier)
        .showToast(
          playbackSpeedLabel(next),
          faster ? LucideIcons200.fastForward : LucideIcons200.rewind,
        );
    onUserInteraction();
  }

  // Server inventory belongs to the episode, not to the first successful
  // stream. Local playback and a standalone player have no recovery picker.
  bool get _canRecoverSource =>
      widget.hasEpisodePage &&
      ref.read(playerControllerProvider.notifier).canChooseEpisodeSource;

  /// Opens or closes the ⚙ panel — its button, and the S key.
  void toggleSettingsPanel({bool focusRecoveryOnOpen = false}) {
    if (!_settingsOpen) {
      if (_panelOpen) return;
      final settings =
          ref.read(playerSettingsProvider).asData?.value ??
          const PlayerSettings();
      final playback = ref.read(playerControllerProvider);
      if (!PlayerSettingsPanel.hasContent(
        showAnime4k: settings.showAnime4kButton && _anime4kSupported(),
        showResize: settings.showResize,
        showSpeed: playback.supportsPlaybackSpeed && settings.showPlaybackSpeed,
        hasQuality: playback.currentStream != null || _canRecoverSource,
      )) {
        return;
      }
    }
    _qualityVisit++;
    setState(() {
      _settingsOpen = !_settingsOpen;
      _focusRecoverySettingsOnOpen = _settingsOpen && focusRecoveryOnOpen;
    });
    if (_settingsOpen) {
      _cancelPictureGestures();
      // Held open while a choice is being made, not hidden mid-click.
      _cancelHideTimer();
    } else {
      onUserInteraction();
    }
  }

  /// Back closes gear before leaving the player or toggling fullscreen.
  bool closeSettingsPanel() {
    if (!_settingsOpen) return false;
    toggleSettingsPanel();
    return true;
  }

  /// Sets the picture size to one of the modes directly, as the ⚙ panel
  /// does, rather than stepping through them.
  void setResizeMode(int index) {
    if (index < 0 || index >= _resizeModes.length) return;
    setState(() => _resizeMode = index);
    widget.onResize?.call(_resizeModes[index]);
  }

  Widget _buildSettingsPanel({
    required bool supportsPlaybackSpeed,
    required double playbackSpeed,
    required double maxPlaybackSpeed,
    required bool inlinePortrait,
  }) {
    final l10n = AppLocalizations.of(context)!;
    final playerSettings = ref.watch(
      playerSettingsProvider.select((snapshot) {
        final settings = snapshot.asData?.value ?? const PlayerSettings();
        return (
          anime4kEnabled: settings.anime4kEnabled,
          showAnime4kButton: settings.showAnime4kButton,
          anime4kMode: settings.anime4kMode,
          adaptiveLines: settings.adaptiveLines,
          showResize: settings.showResize,
          showPlaybackSpeed: settings.showPlaybackSpeed,
        );
      }),
    );
    final showEnhancement =
        playerSettings.showAnime4kButton && _anime4kSupported();
    // A provider can reuse its episode URL across seasons or editions.
    // Recheck identity when a session changes without resetting inventory
    // just because a backend reconnects to the same episode.
    ref.watch(playerControllerProvider.select((s) => s.sourceSessionId));
    final qualityContext = _qualityContext();
    final panel = PlayerSettingsPanel(
      scrollInsidePanel: inlinePortrait,
      showAnime4k: showEnhancement,
      anime4kMode: playerSettings.anime4kEnabled
          ? playerSettings.anime4kMode
          : Anime4kMode.off,
      onAnime4kMode: _selectAnime4kMode,
      adaptiveLines: showEnhancement ? playerSettings.adaptiveLines : null,
      onAdaptiveLines: _selectAdaptiveLines,
      showResize: playerSettings.showResize,
      resizeIndex: _resizeMode,
      resizeLabels: [l10n.fit, l10n.zoom, l10n.stretch],
      onResize: setResizeMode,
      showSpeed: supportsPlaybackSpeed && playerSettings.showPlaybackSpeed,
      speed: playbackSpeed,
      minSpeed: ref.watch(
        playerControllerProvider.select((s) => s.minSupportedPlaybackSpeed),
      ),
      maxSpeed: maxPlaybackSpeed,
      onSpeed: (speed) => ref
          .read(playerControllerProvider.notifier)
          .setPlaybackSpeed(speed, persist: true),
      qualityLabel: _currentQualityLabel(),
      recoverSource: _blockingSurfaceActive && _canRecoverSource,
      focusRecoveryOnOpen: _focusRecoverySettingsOnOpen,
      loadQualityChoices: () => _loadQualityChoices(qualityContext),
      qualityContext: qualityContext,
      qualitySelection: _qualityDisplay?.selection,
      onDismiss: closeSettingsPanel,
    );
    return inlinePortrait ? panel : SingleChildScrollView(child: panel);
  }

  Future<void> _selectAnime4kMode(Anime4kMode mode) {
    return _modeWrites.run((current) async {
      if (!mounted) return;
      final settings = ref.read(playerSettingsProvider).asData?.value;
      if (settings == null) return;
      final notifier = ref.read(playerSettingsProvider.notifier);
      try {
        if (mode == Anime4kMode.off) {
          if (settings.anime4kEnabled) await notifier.setAnime4kEnabled(false);
          return;
        }
        if (settings.anime4kMode != mode) await notifier.setAnime4kMode(mode);
        if (mounted && current() && !settings.anime4kEnabled) {
          await notifier.setAnime4kEnabled(true);
        }
      } catch (_) {
        if (mounted && current()) _showEnhancementSaveError();
      }
    });
  }

  Future<void> _selectAdaptiveLines(AdaptiveLines value) {
    return _lineWrites.run((current) async {
      if (!mounted) return;
      // The notifier publishes after persistence. A tap on the currently
      // highlighted level can be a request to undo an in-flight choice, so
      // compare to the saved level only once the earlier write has settled.
      final settings = ref.read(playerSettingsProvider).asData?.value;
      if (settings == null || settings.adaptiveLines == value) return;
      try {
        await ref.read(playerSettingsProvider.notifier).setAdaptiveLines(value);
      } catch (_) {
        if (mounted && current()) _showEnhancementSaveError();
      }
    });
  }

  void _showEnhancementSaveError() {
    ref
        .read(notificationServiceProvider)
        .showError(
          appText(
            context,
            english: 'Could not save your selection.',
            arabic: 'تعذّر حفظ اختيارك.',
          ),
        );
  }

  void _invalidateRateDialog() {
    final dialog = _rateDialog;
    if (dialog != null && !dialog.isCompleted) dialog.complete();
  }

  Future<void> _showRateDialog() async {
    if (!mounted || _rateDialog != null) return;
    final player = ref.read(playerControllerProvider);
    if (!player.supportsPlaybackSpeed) return;
    _cancelPictureGestures();
    final dialog = _rateDialog = Completer<void>();
    _cancelHideTimer();
    try {
      await PlayerBottomSheets.showSpeedSelection(
        context: context,
        currentSpeed: player.playbackSpeed,
        minSpeed: player.minSupportedPlaybackSpeed,
        maxSpeed: player.maxPlaybackSpeed,
        invalidated: dialog.future,
        onSpeedSelected: (rate) {
          if (!mounted || dialog.isCompleted) return;
          unawaited(
            ref
                .read(playerControllerProvider.notifier)
                .setPlaybackSpeed(rate, persist: true),
          );
        },
      );
    } finally {
      _rateDialog = null;
      if (mounted) _startHideTimer();
    }
  }

  Future<void> _showAnime4kSheet(Anime4kMode mode, AdaptiveLines lines) async {
    if (_anime4kSheetOpen) return;
    _cancelPictureGestures();
    _anime4kSheetOpen = true;
    _cancelHideTimer();
    try {
      await Anime4kPlayerSheet.show(
        context: context,
        currentMode: mode,
        onModeSelected: _selectAnime4kMode,
        lineStrength: lines,
        onLineStrengthSelected: _selectAdaptiveLines,
      );
    } finally {
      _anime4kSheetOpen = false;
      if (mounted) _startHideTimer();
    }
  }

  /// A desktop button with its keyboard key under it.
  Widget _withKeyHint(Widget button, String keyName, {bool enabled = true}) =>
      enabled && _showKeyHints
      ? Column(
          mainAxisSize: MainAxisSize.min,
          children: [button, PlayerKeyHint(keyName)],
        )
      : button;

  /// Whether the desktop bar draws each button's key under it; switched off
  /// in "player controls" for a cleaner bar.
  bool get _showKeyHints =>
      ref.watch(
        playerSettingsProvider.select((s) => s.asData?.value.showKeyHints),
      ) ??
      true;

  /// The right end of the bar: picture-in-picture and rotate on a phone or
  /// tablet, then episodes (E), ⚙ (S) and fullscreen (F) on an episode page
  /// or a supported desktop. Speed, Anime4K and picture size are in the ⚙ panel,
  /// which appears only when it has content. Key names show on a desktop only.
  List<Widget> _compactActions(
    List<PlayerChromeAction> chromeActions,
    AppLocalizations l10n, {
    required bool keyHints,
  }) {
    final hasPanel = PlayerSettingsPanel.hasContent(
      showAnime4k: chromeActions.contains(PlayerChromeAction.anime4k),
      showResize: chromeActions.contains(PlayerChromeAction.resize),
      showSpeed: chromeActions.contains(PlayerChromeAction.playbackSpeed),
      // The toolbar only needs to know whether a Quality choice exists.
      // Its actual label is watched separately when the panel is open.
      hasQuality: ref.watch(
        playerControllerProvider.select((state) => state.currentStream != null),
      ),
    );
    return [
      if (chromeActions.contains(PlayerChromeAction.pip))
        PlayerIconButton(
          key: const ValueKey<String>('playerPipButton'),
          icon: LucideIcons200.pictureInPicture2,
          tooltip: l10n.pip,
          onPressed: () => unawaited(_enterPip()),
        ),
      if (chromeActions.contains(PlayerChromeAction.rotate)) _rotationButton(),
      if (chromeActions.contains(PlayerChromeAction.episodes))
        _withKeyHint(
          PlayerIconButton(
            icon: LucideIcons200.listVideo,
            tooltip: l10n.episodes,
            onPressed: openEpisodesPanel,
          ),
          'E',
          enabled: keyHints,
        ),
      if (hasPanel) _withKeyHint(_settingsButton(), 'S', enabled: keyHints),
      if (widget.hasEpisodePage)
        _withKeyHint(_episodeFullscreenButton(), 'F', enabled: keyHints),
      if (chromeActions.contains(PlayerChromeAction.desktopFullscreen))
        _withKeyHint(
          PlayerIconButton(
            icon: _isFullscreen
                ? LucideIcons200.minimize
                : LucideIcons200.maximize,
            tooltip: _isFullscreen ? l10n.windowed : l10n.fullscreen,
            onPressed: toggleFullscreen,
          ),
          'F',
          enabled: keyHints,
        ),
    ];
  }

  Widget _settingsButton({bool recovery = false}) {
    final button = PlayerIconButton(
      key: const ValueKey<String>('playerSettingsButton'),
      icon: LucideIcons200.settings,
      tooltip: appText(context, english: 'Settings', arabic: 'الإعدادات'),
      onPressed: toggleSettingsPanel,
      highlight: _settingsOpen,
    );
    if (!recovery) return button;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      includeSemantics: false,
      // Know the input that opened the picker, even if a touch lands on a
      // gear that was already focused. Leave normal button taps unchanged.
      onKeyEvent: (_, event) {
        final activation = switch (event.logicalKey) {
          LogicalKeyboardKey.enter => const SingleActivator(
            LogicalKeyboardKey.enter,
          ),
          LogicalKeyboardKey.numpadEnter => const SingleActivator(
            LogicalKeyboardKey.numpadEnter,
          ),
          LogicalKeyboardKey.space => const SingleActivator(
            LogicalKeyboardKey.space,
          ),
          LogicalKeyboardKey.select => const SingleActivator(
            LogicalKeyboardKey.select,
          ),
          _ => null,
        };
        if (activation?.accepts(event, HardwareKeyboard.instance) != true) {
          return KeyEventResult.ignored;
        }
        // A held key must not toggle the covered gear before focus settles.
        if (event is KeyDownEvent && !_settingsOpen) {
          toggleSettingsPanel(focusRecoveryOnOpen: true);
        }
        return KeyEventResult.handled;
      },
      child: button,
    );
  }

  Object _qualityContext() {
    final controller = ref.read(playerControllerProvider.notifier);
    final episode = controller.currentEpisode;
    final item = controller.multimediaItem;
    return (
      controller,
      ref.read(playerControllerProvider).activeEpisodeUrl,
      item?.provider,
      item?.url,
      episode,
      episode?.dubStatus,
    );
  }

  static PlayerQualityKey _qualityKey(
    StreamResult source,
    StreamSourceAudioMetadata metadata,
    String qualityLabel,
  ) => (
    url: source.url,
    refreshUrl: source.refreshUrl,
    rendition: (
      metadata.serverName,
      metadata.language,
      metadata.audioType,
      qualityLabel.toLowerCase(),
    ),
  );

  ({StreamResult stream, String label, PlayerQualityKey selection})?
  _qualityDisplay;

  String? _currentQualityLabel() {
    final current = ref.watch(
      playerControllerProvider.select((s) => s.currentStream),
    );
    if (current == null) {
      _qualityDisplay = null;
      return _canRecoverSource
          ? appText(context, english: 'Choose server', arabic: 'اختيار السيرفر')
          : null;
    }
    final previous = _qualityDisplay;
    if (previous != null && identical(previous.stream, current)) {
      return previous.label;
    }
    final metadata = streamSourceAudioMetadata(current);
    final quality = streamSourceQualityLabel(current);
    final label = [
      if ((current.quality ?? '').trim().isNotEmpty) quality,
      if (metadata.serverName.isNotEmpty) metadata.serverName,
    ].join(' · ');
    _qualityDisplay = (
      stream: current,
      label: label,
      selection: _qualityKey(current, metadata, quality),
    );
    return label;
  }

  /// Keep the inventory independent of current playback. Marking the active
  /// stream belongs to the panel, including if playback changes during a fetch.
  Future<List<PlayerPanelChoice>> _loadQualityChoices(Object identity) async {
    final visit = _qualityVisit;
    final sources = await ref
        .read(playerControllerProvider.notifier)
        .episodeSources();
    if (!mounted ||
        !_settingsOpen ||
        visit != _qualityVisit ||
        identity != _qualityContext()) {
      return const [];
    }
    return [
      for (final group in groupStreamSourcesByQuality(sources))
        for (final source in group.sources)
          if (source.url.trim().isNotEmpty)
            _qualityChoice(identity, visit, source, group.qualityLabel),
    ];
  }

  PlayerPanelChoice _qualityChoice(
    Object identity,
    int visit,
    StreamResult source,
    String qualityLabel,
  ) {
    final metadata = streamSourceAudioMetadata(source);
    return PlayerPanelChoice(
      label: metadata.serverName,
      sectionLabel: qualityLabel,
      language: metadata.language,
      audioType: metadata.audioType,
      selected: false,
      selectionKey: _qualityKey(source, metadata, qualityLabel),
      onTap: () => unawaited(_switchQualitySource(identity, visit, source)),
    );
  }

  Future<void> _switchQualitySource(
    Object identity,
    int visit,
    StreamResult source,
  ) async {
    if (!mounted ||
        !_settingsOpen ||
        visit != _qualityVisit ||
        identity != _qualityContext()) {
      return;
    }
    final request = ++_qualityRequest;
    if (_blockingSurfaceActive && _canRecoverSource) closeSettingsPanel();
    final initial = ref.read(playerControllerProvider);
    final controller = ref.read(playerControllerProvider.notifier);
    final episodeChoice = controller.episodeChoiceGeneration;
    final message = appText(
      context,
      english: 'This source could not be played',
      arabic: 'تعذر تشغيل هذا المصدر',
    );
    final gesture = ref.read(playerGestureHandlerProvider);
    if (gesture.showOSD &&
        gesture.osdLabel == message &&
        gesture.osdIcon == LucideIcons200.circleAlert) {
      ref.read(playerGestureHandlerProvider.notifier).dismissOSD();
    }
    try {
      if (await controller.switchToSource(source)) return;
    } catch (_) {
      // A transport failure may throw or return false. Never surface a
      // provider error (which may contain a signed URL) in the video.
    }
    if (!mounted ||
        request != _qualityRequest ||
        episodeChoice != controller.episodeChoiceGeneration ||
        identity != _qualityContext()) {
      return;
    }
    final current = ref.read(playerControllerProvider);
    if (current.sourceSessionId != initial.sourceSessionId ||
        !identical(current.currentStream, initial.currentStream)) {
      return;
    }
    ref
        .read(playerGestureHandlerProvider.notifier)
        .showToast(message, LucideIcons200.circleAlert);
  }

  bool _anime4kSupported() =>
      PlatformCapabilities.current.supportsAnime4k &&
      anime4kAvailableOn(
        isNativePlatform:
            Platform.isMacOS ||
            Platform.isWindows ||
            Platform.isLinux ||
            Platform.isAndroid ||
            Platform.isIOS,
        usingAdaptiveBackend: ref.watch(
          playerControllerProvider.select((s) => s.useExoPlayer),
        ),
      );

  void cycleResize() {
    setState(() {
      _resizeMode = (_resizeMode + 1) % _resizeModes.length;

      final l10n = AppLocalizations.of(context)!;
      final labels = [l10n.fit, l10n.zoom, l10n.stretch];

      widget.onResize?.call(_resizeModes[_resizeMode]);
      ref
          .read(playerGestureHandlerProvider.notifier)
          .showToast(labels[_resizeMode], LucideIcons200.ratio);
    });
  }

  Widget _pictureGestures({required Widget child}) => Listener(
    // Flutter ends an already-accepted drag even for PointerCancel.
    // Clear its target before the recognizer can treat it as a release.
    onPointerDown: (_) => _metadataScrimKey.currentState?.beginInput(),
    onPointerUp: (_) => _metadataScrimKey.currentState?.endInput(),
    onPointerCancel: (_) {
      _metadataScrimKey.currentState?.endInput();
      _cancelPictureGestures();
    },
    child: GestureDetector(
      onVerticalDragStart: _handleDragStart,
      onVerticalDragUpdate: _handleDragUpdate,
      onVerticalDragEnd: _handleDragEnd,
      onHorizontalDragStart: _handleHorizontalDragStart,
      onHorizontalDragUpdate: _handleHorizontalDragUpdate,
      onHorizontalDragEnd: _handleHorizontalDragEnd,
      onLongPressStart: (_) => _startTouchSpeedHold(),
      onLongPressEnd: (_) => _endTouchSpeedHold(),
      onLongPressCancel: _endTouchSpeedHold,
      child: child,
    ),
  );

  bool get _hasPictureVisibilityAction {
    if (_isInPip ||
        _settingsOpen ||
        _anime4kSheetOpen ||
        _rateDialog != null ||
        _episodeChoice != null) {
      return false;
    }
    final playback = ref.read(playerControllerProvider);
    return !playback.showEpisodeList && !playback.uiPhase.fullscreenBlocking;
  }

  Widget _buildPictureVisibilityAction(BuildContext context) {
    final wasVisible = _isVisible;
    return Semantics(
      container: true,
      button: true,
      textDirection: TextDirection.rtl,
      label: wasVisible
          ? appText(
              context,
              english: 'Hide player controls',
              arabic: 'إخفاء عناصر التحكم في المشغّل',
            )
          : appText(
              context,
              english: 'Show player controls',
              arabic: 'إظهار عناصر التحكم في المشغّل',
            ),
      onTap: () {
        // A second queued activation still means what was announced on
        // this node. Don't reverse it or simulate a picture double tap.
        if (!mounted ||
            _isVisible != wasVisible ||
            !_hasPictureVisibilityAction) {
          return;
        }
        if (wasVisible) {
          hideControls();
        } else {
          showControls();
        }
      },
    );
  }

  bool get _pictureInputBlocked =>
      _isLocked ||
      _settingsOpen ||
      _anime4kSheetOpen ||
      _rateDialog != null ||
      _episodeChoice != null ||
      _panelOpen;

  void _cancelPictureGestures() {
    _lastTapAt = null;
    _lastTapPoint = null;
    _tapPosition = null;
    _deviceGestureHandler.cancelPictureGestures();
  }

  Future<void> _handleDragStart(DragStartDetails details) async {
    if (_pictureInputBlocked) return;
    final size = MediaQuery.sizeOf(context);
    await ref
        .read(playerGestureHandlerProvider.notifier)
        .handleDragStart(details, size.width, size.height);
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    if (_pictureInputBlocked) return;
    ref.read(playerGestureHandlerProvider.notifier).handleDragUpdate(details);
  }

  void _handleDragEnd(DragEndDetails details) {
    if (_pictureInputBlocked) return;
    ref.read(playerGestureHandlerProvider.notifier).handleDragEnd(details);
  }

  // Horizontal Seek
  Future<void> _handleHorizontalDragStart(DragStartDetails details) async {
    if (_pictureInputBlocked) return;
    final size = MediaQuery.sizeOf(context);
    final bottomPadding = MediaQuery.viewPaddingOf(context).bottom;
    await ref
        .read(playerGestureHandlerProvider.notifier)
        .handleHorizontalDragStart(
          details,
          _isVisible,
          size.width,
          size.height,
          bottomPadding,
        );
  }

  void _handleHorizontalDragUpdate(DragUpdateDetails details) {
    if (_pictureInputBlocked) return;
    ref
        .read(playerGestureHandlerProvider.notifier)
        .handleHorizontalDragUpdate(details);
  }

  void _handleHorizontalDragEnd(DragEndDetails details) {
    if (_pictureInputBlocked) return;
    ref
        .read(playerGestureHandlerProvider.notifier)
        .handleHorizontalDragEnd(details);
  }

  String _formatDuration(Duration duration) => formatPlayerDuration(duration);

  Widget _buildKickAnimation(int seconds, bool left) {
    final label = seconds > 0 ? '+$seconds' : '$seconds';

    return FadeTransition(
      opacity: _seekFade,
      child: ScaleTransition(
        scale: _seekScale,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (left)
              const Icon(
                LucideIcons200.chevronsLeft,
                color: Colors.white,
                size: 34,
                shadows: HotstarPlayerStyle.glyphShadows,
              ),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
                fontSize: 28,
                fontFeatures: [FontFeature.tabularFigures()],
                shadows: HotstarPlayerStyle.glyphShadows,
              ),
            ),
            if (!left)
              const Icon(
                LucideIcons200.chevronsRight,
                color: Colors.white,
                size: 34,
                shadows: HotstarPlayerStyle.glyphShadows,
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Watch relevant player state selectively, falling back to props for initial frame
    final playerNotifier = ref.read(playerControllerProvider.notifier);
    ref.watch(playerControllerProvider.select((s) => s.episodes));
    final activeEpisodeUrl = ref.watch(
      playerControllerProvider.select((s) => s.activeEpisodeUrl),
    );
    final controllerTitle = ref.watch(
      playerControllerProvider.select((s) => s.playerTitle),
    );
    final item = playerNotifier.multimediaItem;
    final displayTitle = item == null
        ? null
        : catalogDisplayTitle(context, item);
    final title = controllerTitle.isEmpty || controllerTitle == item?.title
        ? (displayTitle ?? (widget.title ?? ''))
        : controllerTitle;

    final nextEpisode = ref.watch(
      playerControllerProvider.select(
        (s) => !s.showNextEpisodeOverlay
            ? null
            : (
                title: s.nextEpisodeTitle,
                aniZipEnglishTitle: s.nextEpisodeAniZipEnglishTitle,
                posterUrl: s.nextEpisodePosterUrl,
                rating: s.nextEpisodeRating,
                number: s.nextEpisodeNumber,
                season: s.nextEpisodeSeason,
                runtime: s.nextEpisodeRuntime,
                description: s.nextEpisodeDescription,
                isFinal: s.nextEpisodeIsFinal,
                serverName: s.nextEpisodeServerName,
              ),
      ),
    );
    final showNextEpOverlay = nextEpisode != null;
    final nextEpTitle = nextEpisode?.title;
    final showEpisodeList = ref.watch(
      playerControllerProvider.select((s) => s.showEpisodeList),
    );
    final supportsPlaybackSpeed = ref.watch(
      playerControllerProvider.select((s) => s.supportsPlaybackSpeed),
    );
    final playbackSpeed = ref.watch(
      playerControllerProvider.select((s) => s.playbackSpeed),
    );
    final maxPlaybackSpeed = ref.watch(
      playerControllerProvider.select((s) => s.maxPlaybackSpeed),
    );
    final isSeries = playerNotifier.isSeries;
    final episode = playerNotifier.currentEpisode;
    // The note is the viewer's to act on; the setting decides whether they
    // are told at all, and "skip" has already stepped past it by the time
    // the card is built.
    final fillerBehaviour = ref.watch(
      playerSettingsProvider.select(
        (snapshot) =>
            snapshot.asData?.value.fillerBehaviour ?? FillerBehaviour.note,
      ),
    );
    final showFillerNote =
        showNextEpOverlay &&
        nextEpTitle != null &&
        fillerBehaviour == FillerBehaviour.note;
    final navigation = isSeries
        ? _chromeNavigation(playerNotifier, episode, showFillerNote)
        : (previous: null, next: null, story: null);
    final showsFillerNote =
        showFillerNote && (navigation.next?.isFiller ?? false);
    final storyEpisode = navigation.story;
    final storyEpisodeLabel = storyEpisode == null
        ? null
        : storyEpisode.serverName.trim().isNotEmpty
        ? storyEpisode.serverName
        : appText(
            context,
            english: 'Episode ${storyEpisode.episode}',
            arabic: 'الحلقة ${storyEpisode.episode}',
          );
    final hasEpisodePicker = playerNotifier.hasEpisodePicker;
    final episodeLabel = _episodeHeadingFor(episode);
    final skipSegments = ref.watch(
      playerControllerProvider.select((s) => s.skipSegments),
    );
    // Keep each blocking startup/error update, but let the buffering
    // indicator own nonblocking phase updates without rebuilding all chrome.
    final blockingPhase = ref.watch(
      playerControllerProvider.select(
        (s) => s.uiPhase.fullscreenBlocking ? s.uiPhase : null,
      ),
    );
    final episodeError = widget.episodePlaybackError;
    final showStartup =
        blockingPhase != null ||
        widget.waitingForEpisodeFrame ||
        episodeError != null;
    final showSeekButtons =
        ref.watch(
          playerSettingsProvider.select((s) => s.asData?.value.showSeekButtons),
        ) ??
        true;
    final canSeek = ref.watch(
      playerControllerProvider.select((s) => s.canSeek),
    );
    final seekDuration =
        ref.watch(
          playerSettingsProvider.select((s) => s.asData?.value.seekDuration),
        ) ??
        10;
    // Guard against PiP or small window size
    final size = MediaQuery.sizeOf(context);
    final isSmallWindow = size.width < 300 || size.height < 200;
    final showEpisodes = ref.watch(
      playerSettingsProvider.select(
        (s) => s.asData?.value.showEpisodes ?? true,
      ),
    );
    final episodes = item?.episodes ?? const <Episode>[];
    final mountEpisodeDrawer =
        !widget.inline &&
        !_isInPip &&
        !isSmallWindow &&
        showEpisodes &&
        hasEpisodePicker &&
        (!showStartup || widget.hasEpisodePage);
    final episodeDrawerItem = mountEpisodeDrawer ? item : null;
    final variant = isSeries ? episode?.dubStatus : null;
    // The full-screen page can replace an in-flight episode via the same
    // action used by its inline catalogue. Do not offer a substitute from
    // another dub or a provisional resume row when the catalogue is pending.
    _episodeDrawerAvailable =
        episodeDrawerItem != null &&
        !_isLocked &&
        (!showStartup ||
            (widget.onChooseStartupEpisode != null &&
                episodes.any(
                  (row) =>
                      !row.isResumeHint &&
                      row.url.trim().isNotEmpty &&
                      !samePlaybackEpisode(row, episode) &&
                      (variant == null ||
                          variant == DubStatus.none ||
                          row.dubStatus == variant),
                )));
    final episodeDrawerOpen = _episodeDrawerAvailable && showEpisodeList;
    if (showEpisodeList && !_episodeDrawerAvailable) {
      // Resize, PiP or a catalogue change may remove the available drawer.
      // Clear its request only after build, and never close a newer opening.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_episodeDrawerAvailable) closeEpisodesPanel();
      });
    }
    final chooserOwnsScreen =
        episodeDrawerOpen ||
        (_settingsOpen && !_isLocked) ||
        _episodeChoice != null;
    final safeInsets = MediaQuery.viewPaddingOf(context);
    final inlinePortrait = _portraitWatchHeader;
    // On the narrowest phones the full 314 dp row would clip Forward.
    // Reuse the inline play size; keep both seek targets and gaps intact.
    final compactTransport =
        widget.inline ||
        (widget.hasEpisodePage && showSeekButtons && size.width < 320);
    final centeredTransport = !_isTv && (widget.inline || _touchChrome);

    // The closed/hidden panel should not retain an old stream and headers.
    if (!_settingsOpen ||
        _isLocked ||
        _isInPip ||
        isSmallWindow ||
        (showStartup && !widget.hasEpisodePage)) {
      _qualityDisplay = null;
    }
    if (_isLocked || _isInPip || isSmallWindow || showStartup) {
      _topBar = null;
    }
    if (_isInPip || isSmallWindow) {
      _blockingSurfaceActive = false;
      return const SizedBox.shrink();
    }

    _syncBlockingSurface(showStartup);
    List<Widget> settingsOverlay() => [
      Positioned.fill(
        child: Semantics(
          button: true,
          label: appText(
            context,
            english: 'Close player settings',
            arabic: 'إغلاق إعدادات المشغّل',
          ),
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: closeSettingsPanel,
          ),
        ),
      ),
      Positioned(
        right: math.max(inlinePortrait ? 12.0 : 20.0, safeInsets.right),
        left: math.max(inlinePortrait ? 12.0 : 20.0, safeInsets.left),
        top: inlinePortrait ? 10 : math.max(8.0, safeInsets.top),
        bottom: inlinePortrait
            ? 12
            : safeInsets.bottom +
                  (size.shortestSide < 600
                      ? 92
                      : HotstarPlayerStyle.bottomChromeHeight + 8),
        child: Align(
          alignment: Alignment.bottomRight,
          child: _buildSettingsPanel(
            supportsPlaybackSpeed: supportsPlaybackSpeed,
            playbackSpeed: playbackSpeed,
            maxPlaybackSpeed: maxPlaybackSpeed,
            inlinePortrait: inlinePortrait,
          ),
        ),
      ),
    ];

    // The same drawer and focus scope survive the switch from the loading
    // surface to the transport chrome when the first frame arrives.
    Widget withPlayerOverlays(Widget child) {
      if (!widget.hasEpisodePage && episodeDrawerItem == null) return child;
      final surface = Stack(
        fit: StackFit.expand,
        children: [
          ExcludeFocus(
            excluding: episodeDrawerOpen,
            child: ExcludeSemantics(excluding: episodeDrawerOpen, child: child),
          ),
          if (widget.hasEpisodePage && showStartup && _qualityRequest != 0)
            _osdOverlay,
          if (episodeDrawerItem != null)
            Positioned.fill(
              key: const ValueKey('player-episode-drawer'),
              child: PlayerSidePanel(
                isVisible: episodeDrawerOpen,
                isTv: _isTv,
                onDismiss: closeEpisodesPanel,
                child: PlayerEpisodesPanel(
                  isVisible: episodeDrawerOpen,
                  item: episodeDrawerItem,
                  isTv: _isTv,
                  onClose: closeEpisodesPanel,
                  onChooseStartupEpisode: showStartup
                      ? widget.onChooseStartupEpisode
                      : null,
                ),
              ),
            ),
          if (widget.hasEpisodePage &&
              _settingsOpen &&
              (!_isLocked || showStartup))
            ...settingsOverlay(),
        ],
      );
      // An open chooser or input lock must not yield to the iOS edge swipe.
      return widget.hasEpisodePage &&
              Theme.of(context).platform == TargetPlatform.iOS
          ? PopScope(canPop: !_pictureInputBlocked, child: surface)
          : surface;
    }

    if (showStartup) {
      return withPlayerOverlays(
        _buildLoadingUI(
          title: title,
          episodeLabel: episodeLabel,
          phase: episodeError != null
              ? PlaybackUiPhaseKind.error
              : blockingPhase?.kind ?? PlaybackUiPhaseKind.bufferingInitial,
          error: episodeError,
        ),
      );
    }

    final surface = MouseRegion(
      // Keep the cursor visible while the side panel owns the screen â the
      // chrome is hidden then, but the panel still needs a pointer.
      cursor: (_isVisible || _panelOpen)
          ? SystemMouseCursors.basic
          : SystemMouseCursors.none,
      onEnter: (_) {
        // Always show cursor when mouse enters the player area
        if (_panelOpen) return; // panel owns the screen
        if (!_isVisible) {
          setState(() => _isVisible = true);
          widget.onVisibilityChanged?.call(true);
        }
        _startHideTimer();
      },
      onHover: (_) {
        if (_panelOpen) return; // panel owns the screen
        if (!_isVisible && mounted) {
          setState(() => _isVisible = true);
          widget.onVisibilityChanged?.call(true);
        }
        _startHideTimer();
      },
      onExit: (_) {
        // Mouse left the player area (e.g. moved to another window).
        // Start the hide timer so controls auto-hide after the timeout.
        if (_isPlaying) _startHideTimer();
      },
      child: _pictureGestures(
        child: GestureDetector(
          // Coordinate-based gestures stay on the pointer path. Assistive
          // technology uses a separate, named action inside the picture.
          excludeFromSemantics: true,
          onTapUp: (details) {
            if (_panelOpen) return; // the panel's scrim owns dismiss taps
            if (_isSecondTap(details)) {
              // The first tap already showed or hid the controls at once;
              // put them back as they were, then seek or go fullscreen.
              if (_isVisible != _visibleBeforeTap && !_isLocked) {
                setState(() => _isVisible = _visibleBeforeTap);
                widget.onVisibilityChanged?.call(_isVisible);
              }
              _tapPosition = details.globalPosition;
              unawaited(_handleDoubleTap());
              return;
            }
            _visibleBeforeTap = _isVisible;
            final gestureState = ref.read(playerGestureHandlerProvider);
            if (gestureState.showOSD) {
              ref.read(playerGestureHandlerProvider.notifier).dismissOSD();
            }
            if (_isLocked) {
              setState(() => _isVisible = !_isVisible);
              widget.onVisibilityChanged?.call(_isVisible);
              if (_isVisible) _startHideTimer();
            } else {
              _toggleVisibility();
            }
          },
          behavior: HitTestBehavior.translucent,
          child: Container(
            width: double.infinity,
            height: double.infinity,
            color: Colors.transparent,
            child: Stack(
              children: [
                // The picture action sits behind the real buttons. Keep its
                // slot when a modal owns the view so chrome state stays mounted.
                Positioned.fill(
                  child: _hasPictureVisibilityAction
                      ? _buildPictureVisibilityAction(context)
                      : const SizedBox.shrink(),
                ),
                // Locked state UI
                if (_isLocked)
                  _buildLockedUI()
                else
                  _buildUnlockedUI(
                    title: title,
                    episodeLabel: episodeLabel,
                    isSeries: isSeries,
                    hasPreviousEpisode: navigation.previous != null,
                    hasNextEpisode: navigation.next != null,
                    hasEpisodePicker: _episodeDrawerAvailable,
                    canSeek: canSeek,
                    supportsPlaybackSpeed: supportsPlaybackSpeed,
                    playbackSpeed: playbackSpeed,
                  ),

                // Touch play/pause â a screen-centered overlay (not inside the
                // chrome's shorter middle band) so it lines up vertically with
                // the OSD and seek animations. Fades with the chrome.
                if (centeredTransport && !_isLocked)
                  Positioned.fill(
                    bottom: _portraitWatchHeader ? 12 : 0,
                    child: IgnorePointer(
                      ignoring: !_isVisible,
                      child: PlayerChromeFade.transport(
                        visible: _isVisible,
                        duration: _animDuration,
                        child: EpisodeTransportCenter(
                          expanded: widget.episodeFullscreen,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (showSeekButtons) ...[
                                PlayerSeekButton(
                                  forward: false,
                                  seconds: seekDuration,
                                  tooltip: appText(
                                    context,
                                    english: 'Rewind ${seekDuration}s',
                                    arabic: 'إرجاع $seekDuration ثوانٍ',
                                  ),
                                  onPressed: canSeek
                                      ? () => triggerSeek(true)
                                      : null,
                                ),
                                const SizedBox(width: 28),
                              ],
                              PlayerPlayPauseButton(
                                player: widget.player,
                                videoViewController: widget.videoViewController,
                                isLoading: widget.isLoading,
                                isTv: _isTv,
                                size: compactTransport ? 62 : 82,
                                bareSpinner: widget.hasEpisodePage,
                                onPressed: _togglePlay,
                              ),
                              if (showSeekButtons) ...[
                                const SizedBox(width: 28),
                                PlayerSeekButton(
                                  forward: true,
                                  seconds: seekDuration,
                                  tooltip: appText(
                                    context,
                                    english: 'Forward ${seekDuration}s',
                                    arabic: 'تقديم $seekDuration ثوانٍ',
                                  ),
                                  onPressed: canSeek
                                      ? () => triggerSeek(false)
                                      : null,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),

                // Persistent buffering indicator. On touch it defers to the
                // centered play/pause spinner while controls are visible; on
                // desktop/TV (play/pause in the corner) it stays centered.
                PlayerBufferingIndicator(
                  isVisible: _isVisible,
                  isTouch: centeredTransport,
                  bareSpinner: widget.hasEpisodePage,
                ),

                _seekOverlay,

                // OSD and volume overlay â only this subtree rebuilds on handler changes
                inlinePortrait ? _episodeOsd : _osdOverlay,

                // Next Episode Card (Persistent when triggered)
                if (nextEpisode != null && nextEpTitle != null)
                  Positioned.fill(
                    child: Visibility(
                      visible: !chooserOwnsScreen,
                      maintainState: true,
                      maintainAnimation: true,
                      child: Stack(
                        children: [
                          NextEpisodeOverlay(
                            // A new decision must not inherit a countdown,
                            // a pending button or an old dismissal animation.
                            // Retitling a numbered episode is cosmetic.
                            key: ValueKey((
                              activeEpisodeUrl,
                              navigation.next?.url,
                              nextEpisode.season,
                              nextEpisode.number,
                              (nextEpisode.number ?? 0) > 0
                                  ? null
                                  : nextEpTitle.trim(),
                            )),
                            focusNode: _nextEpFocusNode,
                            animeTitle: displayTitle,
                            nextEpisodeTitle: nextEpTitle,
                            nextEpisodeAniZipEnglishTitle:
                                nextEpisode.aniZipEnglishTitle,
                            nextEpisodePosterUrl: nextEpisode.posterUrl,
                            nextEpisodeRating: nextEpisode.rating,
                            nextEpisodeNumber: nextEpisode.number,
                            nextEpisodeSeason: nextEpisode.season,
                            nextEpisodeRuntime: nextEpisode.runtime,
                            nextEpisodeDescription: nextEpisode.description,
                            nextEpisodeIsFinal: nextEpisode.isFinal,
                            nextEpisodeServerName: nextEpisode.serverName,
                            nextEpisodeIsFiller: showsFillerNote,
                            skipFillerLabel: showsFillerNote
                                ? storyEpisodeLabel
                                : null,
                            onSkipFiller:
                                showsFillerNote && storyEpisodeLabel != null
                                ? _playStoryEpisodeWithSourcePicker
                                : null,
                            onPlayNext: _playNextEpisodeWithSourcePicker,
                            onDismiss: () => ref
                                .read(playerControllerProvider.notifier)
                                .dismissNextEpisodeOverlay(),
                            isTv: _isTv,
                            isPlaying: _isPlaying && !chooserOwnsScreen,
                          ),
                        ],
                      ),
                    ),
                  ),

                if (!widget.hasEpisodePage && _settingsOpen && !_isLocked)
                  ...settingsOverlay(),

                // Skip Segment Overlay (Skip Intro / Skip Recap / Skip Outro)
                // Suppressed while the next-episode prompt is active.
                // Hidden, not removed, while the ⚙ panel is open. Taking
                // it out of the tree lost track of the
                // segment it was in, and closing the panel left the button gone
                // for the rest of the opening. The overlay places itself with
                // a Positioned, so it keeps a Stack of its own to sit in:
                // wrapped directly, release builds paint the grey error box
                // over the whole player and it swallows every tap.
                if (!showNextEpOverlay && skipSegments.isNotEmpty)
                  Positioned.fill(
                    child: Visibility(
                      visible: !_settingsOpen,
                      maintainState: true,
                      maintainAnimation: true,
                      // A held cue may be replaced or expire before release.
                      // Keep the tap out of the picture recognizer even if the
                      // original InkWell is gone. Only a live pill hits this
                      // stack; fading and empty space defer to the picture.
                      child: GestureDetector(
                        excludeFromSemantics: true,
                        onTap: () {},
                        child: Stack(
                          children: [
                            SkipSegmentOverlay(
                              inEpisodeHeader: inlinePortrait,
                              touchEpisode:
                                  widget.hasEpisodePage && _touchChrome,
                              focusNode: _skipFocusNode,
                              onActiveSegmentChanged: (active) {
                                // Only the scrubber's key handler reads this;
                                // the skip overlay owns its own presentation.
                                if (mounted) _isSkipActive = active;
                              },
                              player: widget.player,
                              videoViewController: widget.videoViewController,
                              skipSegments: skipSegments,
                              isTv: _isTv,
                              controlsVisible: _isVisible,
                              onFocusReturned: () {
                                if (_isVisible) {
                                  _playFocusNode.requestFocus();
                                } else {
                                  _returnFocusToRoot();
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                // Netflix-style metadata scrim (TV / desktop only).
                // Sits over the paused video as a left-anchored gradient panel
                // with logo/title, meta line, and description. Appears after
                // 8 s of pause; hides on resume or dialog open.
                if (!widget.inline)
                  PlayerMetadataScrim(
                    key: _metadataScrimKey,
                    item: ref
                        .read(playerControllerProvider.notifier)
                        .multimediaItem,
                    episode: ref
                        .read(playerControllerProvider.notifier)
                        .currentEpisode,
                    isSeries: ref
                        .read(playerControllerProvider.notifier)
                        .isSeries,
                    isPaused: !_isPlaying,
                    isDialogOpen:
                        chooserOwnsScreen ||
                        showNextEpOverlay ||
                        _anime4kSheetOpen ||
                        _rateDialog != null ||
                        _isLocked,
                    controlsVisible: _isVisible,
                    isTv: _isTv,
                    onHidePlayerUI: hideControls,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    return withPlayerOverlays(surface);
  }

  Widget _buildActionButton({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool highlight = false,
    FocusNode? focusNode,
  }) {
    return PlayerActionButton(
      icon: icon,
      label: label,
      onTap: onTap,
      highlight: highlight,
      isTv: _isTv,
      focusNode: focusNode,
    );
  }

  Widget _buildLockedUI() {
    return ExcludeFocus(
      excluding: !_isVisible,
      child: IgnorePointer(
        ignoring: !_isVisible,
        child: AnimatedOpacity(
          opacity: _isVisible ? 1.0 : 0.0,
          duration: const Duration(milliseconds: 180),
          child: Center(
            child: _buildActionButton(
              icon: LucideIcons200.lock,
              label: AppLocalizations.of(context)!.unlock,
              onTap: _toggleLock,
              highlight: false,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildUnlockedUI({
    required String title,
    String? episodeLabel,
    required bool isSeries,
    required bool hasPreviousEpisode,
    required bool hasNextEpisode,
    required bool hasEpisodePicker,
    required bool canSeek,
    required bool supportsPlaybackSpeed,
    required double playbackSpeed,
  }) {
    final l10n = AppLocalizations.of(context)!;
    final isTouch = _touchChrome;
    final isDesktop =
        !isTouch &&
        !widget.inline &&
        PlatformCapabilities.current.isDesktopOS;
    // Subtitle appearance, buffering and other preferences are owned by
    // their own consumers. Only preferences that draw this chrome belong here.
    final playerSettings = ref.watch(
      playerSettingsProvider.select((snapshot) {
        final settings = snapshot.asData?.value ?? const PlayerSettings();
        return (
          showLock: settings.showLock,
          showEpisodeNav: settings.showEpisodeNav,
          showSeekButtons: settings.showSeekButtons,
          seekDuration: settings.seekDuration,
          showPlaybackSpeed: settings.showPlaybackSpeed,
          showPip: settings.showPip,
          showEpisodes: settings.showEpisodes,
          showResize: settings.showResize,
          showFullscreen: settings.showFullscreen,
          anime4kEnabled: settings.anime4kEnabled,
          showAnime4kButton: settings.showAnime4kButton,
          anime4kMode: settings.anime4kMode,
          anime4kQuality: settings.anime4kQuality,
          adaptiveLines: settings.adaptiveLines,
        );
      }),
    );

    // Playback placement: touch keeps the big thumb-reach triplet centered;
    // TV and desktop fold compact playback into the start of the controls row
    // (where the focus anchor lives).
    // Play, back and forward are one trio, drawn at one size: a big play
    // button flanked by two smaller marks read as one control and two
    // afterthoughts.
    const transportGlyph = 30.0;
    final seekForeground = canSeek ? null : HotstarPlayerStyle.mutedText;

    final playPause = PlayerPlayPauseButton(
      player: widget.player,
      videoViewController: widget.videoViewController,
      isLoading: widget.isLoading,
      isTv: _isTv,
      size: 52,
      iconSize: transportGlyph,
      hoverColor: Theme.of(context).colorScheme.primary,
      focusNode: _playFocusNode,
      onPressed: _togglePlay,
      // Corner button (desktop/TV) â let the centered indicator show buffering.
      showBufferingSpinner: false,
    );

    // Left cluster: touch keeps its own compact row (lock + adjacent
    // episodes; play/pause floats centered instead, see build()). TV keeps
    // a seek trio around play/pause inline, flanked by adjacent-episode
    // buttons (D-pad reading order needs everything in one row). Desktop
    // gets just a speaker+slider volume control here â its seek trio is
    // centered separately below (mouse-only interaction, so desktop only).
    final leading = <Widget>[
      if (isDesktop && !_isTv)
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const PlayerVolumeControl(),
            if (_showKeyHints) ...const [
              SizedBox(width: 6),
              PlayerKeyHint('M'),
            ],
          ],
        ),
      if (isTouch && !widget.inline) ...[
        if (playerSettings.showLock || _isLocked)
          PlayerIconButton(
            icon: _isLocked ? LucideIcons200.lock : LucideIcons200.lockOpen,
            tooltip: _isLocked ? l10n.unlock : l10n.lock,
            onPressed: _toggleLock,
            isTv: _isTv,
            highlight: _isLocked,
          ),
        if (isSeries && hasPreviousEpisode && playerSettings.showEpisodeNav)
          PlayerIconButton(
            icon: LucideIcons200.chevronsLeft,
            tooltip: appText(context, english: 'Previous', arabic: 'السابق'),
            onPressed: () => unawaited(_playPreviousEpisodeWithSourcePicker()),
            isTv: _isTv,
          ),
        if (isSeries && hasNextEpisode && playerSettings.showEpisodeNav)
          PlayerIconButton(
            icon: LucideIcons200.chevronsRight,
            tooltip: l10n.next,
            onPressed: () => unawaited(_playNextEpisodeWithSourcePicker()),
            isTv: _isTv,
          ),
      ] else if (_isTv) ...[
        if (isSeries && hasPreviousEpisode && playerSettings.showEpisodeNav)
          PlayerIconButton(
            icon: LucideIcons200.chevronsLeft,
            tooltip: appText(context, english: 'Previous', arabic: 'السابق'),
            onPressed: () => unawaited(_playPreviousEpisodeWithSourcePicker()),
            isTv: _isTv,
          ),
        if (playerSettings.showSeekButtons)
          PlayerIconButton(
            icon: LucideIcons200.rotateCcw,
            foregroundColor: seekForeground,
            iconSize: transportGlyph,
            iconBuilder: (color, size) => SeekIcon(
              forward: false,
              seconds: playerSettings.seekDuration,
              size: size,
              color: color,
            ),
            tooltip: appText(
              context,
              english: 'Rewind ${playerSettings.seekDuration}s',
              arabic: 'إرجاع ${playerSettings.seekDuration} ثوانٍ',
            ),
            // The same call the arrow keys make, so pressing the button
            // raises the cumulative signed seek mark and the ripple with it.
            onPressed: canSeek ? () => triggerSeek(true) : null,
            isTv: _isTv,
          ),
        playPause,
        if (playerSettings.showSeekButtons)
          PlayerIconButton(
            icon: LucideIcons200.rotateCw,
            foregroundColor: seekForeground,
            iconSize: transportGlyph,
            iconBuilder: (color, size) => SeekIcon(
              forward: true,
              seconds: playerSettings.seekDuration,
              size: size,
              color: color,
            ),
            tooltip: appText(
              context,
              english: 'Forward ${playerSettings.seekDuration}s',
              arabic: 'تقديم ${playerSettings.seekDuration} ثوانٍ',
            ),
            onPressed: canSeek ? () => triggerSeek(false) : null,
            isTv: _isTv,
          ),
        if (isSeries && hasNextEpisode && playerSettings.showEpisodeNav)
          PlayerIconButton(
            icon: LucideIcons200.chevronsRight,
            tooltip: l10n.next,
            onPressed: () => unawaited(_playNextEpisodeWithSourcePicker()),
            isTv: _isTv,
          ),
      ],
    ];

    // Desktop-only: the seek trio centered under the video, independent of
    // the volume control's width on the left and the action icons on the
    // right (see PlayerBottomBar's `center`).
    final center = !isDesktop || _isTv
        ? null
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (playerSettings.showSeekButtons)
                _withKeyHint(
                  PlayerIconButton(
                    icon: LucideIcons200.rotateCcw,
                    foregroundColor: seekForeground,
                    iconBuilder: (color, size) => SeekIcon(
                      forward: false,
                      seconds: playerSettings.seekDuration,
                      size: size,
                      color: color,
                    ),
                    tooltip: appText(
                      context,
                      english: 'Rewind ${playerSettings.seekDuration}s',
                      arabic: 'إرجاع ${playerSettings.seekDuration} ثوانٍ',
                    ),
                    onPressed: canSeek ? () => triggerSeek(true) : null,
                  ),
                  '←',
                ),
              _withKeyHint(playPause, 'Space'),
              if (playerSettings.showSeekButtons)
                _withKeyHint(
                  PlayerIconButton(
                    icon: LucideIcons200.rotateCw,
                    foregroundColor: seekForeground,
                    iconBuilder: (color, size) => SeekIcon(
                      forward: true,
                      seconds: playerSettings.seekDuration,
                      size: size,
                      color: color,
                    ),
                    tooltip: appText(
                      context,
                      english: 'Forward ${playerSettings.seekDuration}s',
                      arabic: 'تقديم ${playerSettings.seekDuration} ثوانٍ',
                    ),
                    onPressed: canSeek ? () => triggerSeek(false) : null,
                  ),
                  '→',
                ),
            ],
          );

    final pipSupported = PlayerPip.shouldShowButton(
      showPip: true,
      isAndroid: Platform.isAndroid,
      isTv: _isTv,
      pipAvailable: _pipAvailable,
    );
    final chromeActions = PlayerChromeActions.visible(
      showPlaybackSpeed: playerSettings.showPlaybackSpeed,
      supportsPlaybackSpeed: supportsPlaybackSpeed,
      showPip: playerSettings.showPip,
      pipSupported: pipSupported,
      showRotate: _showRotate,
      canRotate: _canRotate,
      showEpisodes: playerSettings.showEpisodes && !widget.inline,
      hasEpisodePicker: hasEpisodePicker,
      showResize: playerSettings.showResize,
      isDesktop:
          isDesktop && playerSettings.showFullscreen && !widget.hasEpisodePage,
      // The button follows the feature, not the mode. Choosing "off"
      // from its own list must not retire the control that chose it.
      anime4kOn: playerSettings.showAnime4kButton,
      anime4kSupported:
          PlatformCapabilities.current.supportsAnime4k &&
          anime4kAvailableOn(
            isNativePlatform: isDesktop || Platform.isAndroid || Platform.isIOS,
            usingAdaptiveBackend: ref.watch(
              playerControllerProvider.select((s) => s.useExoPlayer),
            ),
          ),
    );

    // The compact row below serves touch and desktop. Build this full
    // right-side action list only when the TV row actually needs it.
    late final actions = <Widget>[
      for (final action in chromeActions)
        switch (action) {
          PlayerChromeAction.playbackSpeed => PlayerIconButton(
            icon: LucideIcons200.gauge,
            tooltip:
                '${l10n.playbackSpeed}: ${playbackSpeedLabel(playbackSpeed)}',
            onPressed: _showRateDialog,
            isTv: _isTv,
          ),
          PlayerChromeAction.pip => PlayerIconButton(
            key: const ValueKey<String>('playerPipButton'),
            icon: LucideIcons200.pictureInPicture2,
            tooltip: l10n.pip,
            onPressed: () => unawaited(_enterPip()),
            isTv: _isTv,
          ),
          PlayerChromeAction.rotate => _rotationButton(),
          PlayerChromeAction.episodes => PlayerIconButton(
            icon: LucideIcons200.listVideo,
            tooltip: l10n.episodes,
            onPressed: openEpisodesPanel,
            isTv: _isTv,
          ),
          PlayerChromeAction.anime4k => PlayerIconButton(
            key: const ValueKey<String>('playerAnime4kButton'),
            icon: LucideIcons200.sparkles,
            tooltip:
                'Anime4K · ${playerSettings.anime4kEnabled ? playerSettings.anime4kMode.label : l10n.off} '
                '(${playerSettings.anime4kQuality.suffix})',
            onPressed: () => _showAnime4kSheet(
              playerSettings.anime4kEnabled
                  ? playerSettings.anime4kMode
                  : Anime4kMode.off,
              playerSettings.adaptiveLines,
            ),
            isTv: _isTv,
          ),
          PlayerChromeAction.resize => PlayerIconButton(
            // A divided rectangle, which is what an aspect ratio is. The
            // overlapping squares this replaces read as two of something at
            // the size this is drawn, and the outward arrows that would also
            // suit it are the fullscreen button two places along.
            icon: LucideIcons200.proportions,
            tooltip: l10n.resize,
            onPressed: cycleResize,
            isTv: _isTv,
          ),
          PlayerChromeAction.desktopFullscreen => PlayerIconButton(
            icon: _isFullscreen
                ? LucideIcons200.minimize
                : LucideIcons200.maximize,
            tooltip: _isFullscreen ? l10n.windowed : l10n.fullscreen,
            onPressed: toggleFullscreen,
            isTv: _isTv,
          ),
        },
    ];

    // Each bar sizes to content and paints its own scrim.
    // ExcludeFocus + IgnorePointer gate interaction while hidden;
    // ReadingOrderTraversalPolicy gives geometric D-pad navigation so focus
    // can always reach a neighbouring control. The chrome is also fully gated
    // off while the sources side panel owns the screen.
    final chromeVisible = _isVisible && !_panelOpen;
    final compactPortrait = _portraitWatchHeader;
    final bottomActions = _isTv
        ? actions
        : _compactActions(chromeActions, l10n, keyHints: isDesktop);
    return FocusTraversalGroup(
      policy: ReadingOrderTraversalPolicy(),
      child: ExcludeFocus(
        excluding: !chromeVisible,
        child: IgnorePointer(
          ignoring: !chromeVisible,
          child: PlayerChromeFade(
            visible: chromeVisible,
            duration: _animDuration,
            child: EpisodeChromeBars(
              touchEpisode: widget.hasEpisodePage && isTouch,
              expanded: widget.episodeFullscreen,
              top: _absorbGestures(
                _topBarFor(
                  widget.inline ? '' : title,
                  widget.inline ? null : episodeLabel,
                ),
              ),
              bottom: _absorbGestures(
                PlayerBottomBar(
                  isTv: _isTv,
                  isTouch: isTouch,
                  keepActionsVisible:
                      widget.episodeFullscreen && widget.hasEpisodePage,
                  compactPortrait: compactPortrait,
                  progressBar: PlayerProgressBar(
                    player: widget.player,
                    videoViewController: widget.videoViewController,
                    onSeekStart: _cancelHideTimer,
                    onSeekEnd: _startHideTimer,
                    edgeActions: compactPortrait ? bottomActions : null,
                    isTv: _isTv,
                    focusNode: _scrubFocusNode,
                    onArrowUp: () {
                      final showNextEpOverlay = ref.read(
                        playerControllerProvider.select(
                          (s) => s.showNextEpisodeOverlay,
                        ),
                      );
                      final nextEpTitle = ref.read(
                        playerControllerProvider.select(
                          (s) => s.nextEpisodeTitle,
                        ),
                      );

                      if (showNextEpOverlay && nextEpTitle != null) {
                        _nextEpFocusNode.requestFocus();
                      } else if (_isSkipActive) {
                        _skipFocusNode.requestFocus();
                      } else {
                        _backFocusNode.requestFocus();
                      }
                    },
                  ),
                  leading: leading,
                  center: center,
                  // A desktop keeps episodes, ⚙ and fullscreen on the bar;
                  // speed, Anime4K and size live in the ⚙ panel.
                  // Desktop, phone and tablet share one bar: episodes, the
                  // ⚙ panel and the window or screen controls. TV keeps its
                  // own row, built for a remote.
                  actions: bottomActions,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Absorbs taps and drags over the chrome bars so interacting with the
  /// top/bottom bars doesn't bubble up to the screen-wide gesture handler
  /// (which would toggle visibility or fire brightness/volume swipes). Deeper
  /// widgets (slider, buttons) still win the gesture arena.
  Widget _absorbGestures(Widget child) {
    // No double tap here: it would hold every button in the bars for the
    // double-tap timeout before its press went through.
    return GestureDetector(
      onTap: () {},
      onVerticalDragStart: (_) {},
      onHorizontalDragStart: (_) {},
      child: child,
    );
  }

  void _syncBlockingSurface(bool active) {
    if (_blockingSurfaceActive == active) return;
    _blockingSurfaceActive = active;
    if (active) _hideDeadline.cancel();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _isInPip || _blockingSurfaceActive != active) return;
      if (active) {
        if (_isTv &&
            !_panelOpen &&
            !_settingsOpen &&
            _backFocusNode.context != null) {
          _backFocusNode.requestFocus();
        }
      } else {
        if (_isTv && !_panelOpen && !_settingsOpen && !_anime4kSheetOpen) {
          if (_isVisible && !_isLocked && _playFocusNode.context != null) {
            _playFocusNode.requestFocus();
          } else {
            _returnFocusToRoot();
          }
        }
        _startHideTimer();
      }
    });
  }

  String _blockingSurfaceLabel(PlaybackUiPhaseKind phase) => switch (phase) {
    PlaybackUiPhaseKind.fetchingSources ||
    PlaybackUiPhaseKind.checkingSources => appText(
      context,
      english: 'Looking for playback sources',
      arabic: 'جارٍ البحث عن مصادر التشغيل',
    ),
    PlaybackUiPhaseKind.openingSource => appText(
      context,
      english: 'Opening playback source',
      arabic: 'جارٍ فتح مصدر التشغيل',
    ),
    PlaybackUiPhaseKind.switchingEngine => appText(
      context,
      english: 'Changing playback engine',
      arabic: 'جارٍ تبديل محرك التشغيل',
    ),
    PlaybackUiPhaseKind.switchingSource => appText(
      context,
      english: 'Changing playback source',
      arabic: 'جارٍ تبديل مصدر التشغيل',
    ),
    PlaybackUiPhaseKind.reconnectingLive => appText(
      context,
      english: 'Reconnecting to the live stream',
      arabic: 'جارٍ إعادة الاتصال بالبث',
    ),
    PlaybackUiPhaseKind.loadingNextEpisode => appText(
      context,
      english: 'Loading the next episode',
      arabic: 'جارٍ تحميل الحلقة التالية',
    ),
    PlaybackUiPhaseKind.error => appText(
      context,
      english: 'Could not play this source',
      arabic: 'تعذّر تشغيل المصدر',
    ),
    _ => AppLocalizations.of(context)!.loading,
  };

  // Keep the utilities in the normal bottom row's position before a
  // playable source exists, without drawing a scrubber for an empty clock.
  Widget _episodeStartupActions(bool inlinePortrait) {
    final safe = MediaQuery.viewPaddingOf(context);
    return SafeArea(
      left: false,
      top: false,
      right: false,
      bottom: !inlinePortrait,
      child: Padding(
        padding: inlinePortrait
            ? PlayerProgressBar.inlineActionsPaddingOf(context)
            : EdgeInsets.fromLTRB(
                math.max(HotstarPlayerStyle.edgeInset, safe.left),
                0,
                math.max(HotstarPlayerStyle.edgeInset, safe.right),
                6,
              ),
        child: Align(
          alignment: Alignment.centerRight,
          child: _absorbGestures(
            Row(
              mainAxisSize: MainAxisSize.min,
              textDirection: TextDirection.ltr,
              children: [
                if (_canRotate && _showRotate) _rotationButton(),
                if (_episodeDrawerAvailable)
                  PlayerIconButton(
                    icon: LucideIcons200.listVideo,
                    tooltip: AppLocalizations.of(context)!.episodes,
                    onPressed: openEpisodesPanel,
                    isTv: _isTv,
                  ),
                if (_canRecoverSource) _settingsButton(recovery: true),
                _episodeFullscreenButton(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLoadingUI({
    required String title,
    String? episodeLabel,
    required PlaybackUiPhaseKind phase,
    String? error,
  }) {
    final failed = phase == PlaybackUiPhaseKind.error;
    final label = error ?? _blockingSurfaceLabel(phase);
    final portraitWatchHeader = _portraitWatchHeader;
    final showErrorCard = portraitWatchHeader && failed;
    return GestureDetector(
      onTapUp: (details) {
        if (!_isSecondTap(details)) return;
        _tapPosition = details.globalPosition;
        unawaited(_handleDoubleTap());
      },
      behavior: HitTestBehavior.translucent,
      child: ColoredBox(
        color: portraitWatchHeader
            ? Colors.transparent
            : widget.hasEpisodePage
            ? const Color(0x40000000)
            : Colors.black,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _topBarFor(
              widget.inline ? '' : title,
              widget.inline ? null : episodeLabel,
            ),
            if (!_settingsOpen || !_canRecoverSource)
              Expanded(
                child: SafeArea(
                  top: false,
                  bottom: !widget.hasEpisodePage,
                  child: Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 8,
                      ),
                      child: Container(
                        padding: showErrorCard
                            ? const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 10,
                              )
                            : EdgeInsets.zero,
                        decoration: showErrorCard
                            ? BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.64),
                                borderRadius: BorderRadius.circular(12),
                              )
                            : null,
                        child: Semantics(
                          container: true,
                          liveRegion: true,
                          excludeSemantics: true,
                          textDirection: TextDirection.rtl,
                          label: label,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (failed)
                                const Icon(
                                  Icons.error_outline_rounded,
                                  color: Colors.redAccent,
                                  size: 34,
                                )
                              else if (MediaQuery.disableAnimationsOf(context))
                                Icon(
                                  Icons.hourglass_empty_rounded,
                                  color: Theme.of(context).colorScheme.primary,
                                  shadows: HotstarPlayerStyle.glyphShadows,
                                  size: 34,
                                )
                              else
                                SizedBox.square(
                                  dimension: widget.inline ? 26 : 34,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 3,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .primary,
                                  ),
                                ),
                              const SizedBox(height: 12),
                              Text(
                                label,
                                textDirection: TextDirection.rtl,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: HotstarPlayerStyle.primaryText,
                                  fontSize: 14,
                                  shadows: HotstarPlayerStyle.glyphShadows,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              )
            else if (widget.hasEpisodePage)
              const Spacer(),
            if (widget.hasEpisodePage)
              _episodeStartupActions(portraitWatchHeader),
          ],
        ),
      ),
    );
  }
}
