import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:lucide_icons_flutter/lucide_icons_200.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:media_kit/media_kit.dart';
import 'package:video_view/video_view.dart' as vv;

import '../playback_chrome_deadline.dart';
import '../playback_timeline_labels.dart';
import '../player_controller.dart';
import '../player_gesture_handler.dart';
import '../../../../core/services/notification_service.dart';
import '../../../../shared/widgets/custom_widgets.dart';
import '../../../settings/presentation/player_settings_provider.dart';
import 'episode_chrome_motion.dart';
import 'hotstar_player_style.dart';
import 'player_control_components.dart';
import '../../../skip/data/skip_service.dart';

import 'package:animewitcher/core/utils/localized_text.dart';

/// Fades the controls and stops their clock updates after they disappear.
class PlayerChromeFade extends StatefulWidget {
  const PlayerChromeFade({
    super.key,
    required this.visible,
    required this.duration,
    required this.child,
  }) : _transport = false;

  /// Touch transport has its own buffering status and gesture semantics.
  const PlayerChromeFade.transport({
    super.key,
    required this.visible,
    required this.duration,
    required this.child,
  }) : _transport = true;

  final bool _transport;
  final bool visible;
  final Duration duration;
  final Widget child;

  @override
  State<PlayerChromeFade> createState() => _PlayerChromeFadeState();
}

class _PlayerChromeFadeState extends State<PlayerChromeFade> {
  late bool _updatesEnabled = widget.visible;

  @override
  void didUpdateWidget(PlayerChromeFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible) _updatesEnabled = true;
  }

  @override
  Widget build(BuildContext context) {
    final content = _PlayerChromeActivity(
      updatesEnabled: _updatesEnabled,
      child: widget.child,
    );
    return AnimatedOpacity(
      opacity: widget.visible ? 1.0 : 0.0,
      duration: widget.duration,
      onEnd: () {
        if (!widget.visible && _updatesEnabled) {
          setState(() => _updatesEnabled = false);
        }
      },
      // A fade is paint only once the chrome stops accepting input. Don't
      // expose its stale labels as destinations during that interval.
      child: widget._transport
          ? content
          : ExcludeSemantics(excluding: !widget.visible, child: content),
    );
  }
}

class _PlayerChromeActivity extends InheritedWidget {
  const _PlayerChromeActivity({
    required this.updatesEnabled,
    required super.child,
  });

  final bool updatesEnabled;

  static bool enabledOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_PlayerChromeActivity>()
          ?.updatesEnabled ??
      true;

  @override
  bool updateShouldNotify(_PlayerChromeActivity oldWidget) =>
      updatesEnabled != oldWidget.updatesEnabled;
}

/// The timeline handles clock-only updates without rebuilding the controls.
class PlayerProgressBar extends ConsumerStatefulWidget {
  static EdgeInsets inlineActionsPaddingOf(BuildContext context) {
    final safe = MediaQuery.viewPaddingOf(context);
    return EdgeInsets.fromLTRB(
      math.max(12.0, safe.left),
      0,
      math.max(4.0, safe.right),
      4,
    );
  }

  final Player? player;
  final vv.VideoController? videoViewController;
  final VoidCallback? onSeekStart;
  final VoidCallback? onSeekEnd;

  /// Actions next to the clock when the rail meets the edge of the video.
  final List<Widget>? edgeActions;

  /// On TV the scrubber becomes a focusable element: D-pad Left/Right seek by
  /// the configured step and the thumb enlarges while focused. Off TV the
  /// slider stays pointer-only (it is reached by touch/mouse, not focus).
  final bool isTv;
  final FocusNode? focusNode;
  final VoidCallback? onArrowUp;
  final VoidCallback? onArrowDown;

  const PlayerProgressBar({
    super.key,
    required this.player,
    this.videoViewController,
    this.onSeekStart,
    this.onSeekEnd,
    this.edgeActions,
    this.isTv = false,
    this.focusNode,
    this.onArrowUp,
    this.onArrowDown,
  });

  @override
  ConsumerState<PlayerProgressBar> createState() => _PlayerProgressBarState();
}

class _PlayerProgressBarState extends ConsumerState<PlayerProgressBar> {
  double? _dragValue;
  FocusNode? _ownedScrubNode;
  FocusNode get _scrubFocusNode =>
      widget.focusNode ??
      (_ownedScrubNode ??= FocusNode(debugLabel: 'scrubber'));
  static const double _sliderTrackInset = 24;
  ProviderSubscription<(int, int, bool, String?)>? _sourceSub;
  int _gestureRevision = 0;
  bool _savingClockPreference = false;

  @override
  void initState() {
    super.initState();
    _watchStreamChanges();
  }

  @override
  void didUpdateWidget(covariant PlayerProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final useNative = ref.read(playerControllerProvider).useExoPlayer;
    final oldBackend =
        (useNative ? oldWidget.videoViewController : null) ?? oldWidget.player;
    final newBackend =
        (useNative ? widget.videoViewController : null) ?? widget.player;
    // The parent can swap its playback objects without a new provider session.
    // The clock adapts, but an in-flight seek still belongs to the old object.
    if (!identical(oldBackend, newBackend) ||
        oldWidget.focusNode != widget.focusNode ||
        (oldWidget.edgeActions == null) != (widget.edgeActions == null) ||
        oldWidget.isTv != widget.isTv) {
      _invalidateScrubAfterLayout();
    }
  }

  void _invalidateScrubAfterLayout() {
    if (_dragValue == null) return;
    _dragValue = null;
    final revision = ++_gestureRevision;
    // The enclosing player may own a hide/defer timer. Notify after layout,
    // and only if a newer gesture has not taken ownership.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _dragValue == null && _gestureRevision == revision) {
        widget.onSeekEnd?.call();
      }
    });
  }

  void _watchStreamChanges() {
    _sourceSub = ref.listenManual(
      playerControllerProvider.select(
        (state) => (
          state.sourceSessionId,
          state.currentStreamIndex,
          state.useExoPlayer,
          state.activeEpisodeUrl,
        ),
      ),
      (previous, next) {
        if (previous != null && previous != next) {
          _cancelGesture(invalidate: true);
        }
      },
    );
  }

  void _cancelGesture({bool invalidate = false}) {
    if (!mounted || _dragValue == null) return;
    setState(() {
      _dragValue = null;
      if (invalidate) _gestureRevision++;
    });
    widget.onSeekEnd?.call();
  }

  @override
  void dispose() {
    _sourceSub?.close();
    _ownedScrubNode?.dispose();
    super.dispose();
  }

  Future<void> _saveClockPreference(bool showRemaining) async {
    // The label still offers the same action until persistence publishes. Keep
    // repeated taps on that label from starting identical writes.
    if (_savingClockPreference) return;
    _savingClockPreference = true;
    try {
      await ref
          .read(playerSettingsProvider.notifier)
          .setShowRemainingTime(showRemaining);
    } catch (_) {
      if (!mounted) return;
      ref
          .read(notificationServiceProvider)
          .showError(
            appText(
              context,
              english: 'Could not save your time display. Try again.',
              arabic: 'تعذّر حفظ طريقة عرض الوقت. حاول مرة أخرى.',
            ),
          );
    } finally {
      _savingClockPreference = false;
    }
  }

  Widget _buildTimeHeader({
    required bool isLive,
    required bool showRemaining,
    required bool compact,
    Widget? label,
  }) {
    final inset = compact ? 0.0 : _sliderTrackInset;
    if (isLive) {
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: inset),
        child: const Align(
          alignment: Alignment.centerLeft,
          child: _LivePlaybackBadge(),
        ),
      );
    }

    final actionLabel = showRemaining
        ? appText(
            context,
            english: 'Show elapsed time',
            arabic: 'عرض الوقت المنقضي',
          )
        : appText(
            context,
            english: 'Show remaining time',
            arabic: 'عرض الوقت المتبقي',
          );

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: inset),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Semantics(
          label: actionLabel,
          button: true,
          textDirection: TextDirection.rtl,
          child: Tooltip(
            message: actionLabel,
            excludeFromSemantics: true,
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: () => unawaited(_saveClockPreference(!showRemaining)),
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: label!,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final useExoPlayer = ref.watch(
      playerControllerProvider.select((s) => s.useExoPlayer),
    );
    final canSeek = ref.watch(
      playerControllerProvider.select((s) => s.canSeek),
    );

    final skipSegments = ref.watch(
      playerControllerProvider.select((s) => s.skipSegments),
    );

    final videoViewController = useExoPlayer
        ? widget.videoViewController
        : null;
    final isLive = ref.watch(playerControllerProvider.select((s) => s.isLive));
    final edgeActions = widget.edgeActions;
    final compact =
        edgeActions != null || EpisodeChromeMotion.movingOf(context);

    final showRemaining =
        !isLive &&
        (ref.watch(
              playerSettingsProvider.select(
                (s) => s.asData?.value.showRemainingTime,
              ),
            ) ??
            false);

    return _ProgressClock(
      // Keep the existing reset of backend-local gestures on engine switches,
      // but never remount the track on a visibility-only transition.
      key: ValueKey(videoViewController != null),
      player: widget.player,
      videoViewController: videoViewController,
      builder: (context, duration, signals) {
        final durationMs = duration.inMilliseconds.toDouble();
        final canScrub = canSeek && durationMs > 0;
        if (!canScrub && _dragValue != null) {
          // Duration can vanish without a new source ID (live recovery, for
          // example). This builder is already laying out the new clock; do
          // not keep rendering the previous preview or commit its old target.
          _invalidateScrubAfterLayout();
        }
        final fixedPosition = _dragValue == null
            ? null
            : Duration(milliseconds: _dragValue!.toInt());
        final timeHeader = _buildTimeHeader(
          compact: compact,
          isLive: isLive,
          showRemaining: showRemaining,
          label: isLive
              ? null
              : _TimelineTime(
                  duration: duration,
                  position: signals.position,
                  fixedPosition: fixedPosition,
                  showRemaining: showRemaining,
                ),
        );
        final seekBar = _SeekBar(
          // A reassigned remote must not inherit the previous focus
          // listener or a delayed seek from the previous owner.
          key: ObjectKey(_scrubFocusNode),
          focusable: widget.isTv && canScrub,
          edgeAligned: edgeActions != null,
          signals: signals,
          fixedValue: _dragValue,
          durationMs: durationMs,
          min: 0.0,
          max: durationMs > 0 ? durationMs : 1.0,
          step: 30 * 1000.0, // D-pad Left/Right jump 30 seconds.
          focusNode: _scrubFocusNode,
          onArrowUp: widget.onArrowUp,
          onArrowDown: widget.onArrowDown,
          canSeek: canScrub,
          gestureRevision: _gestureRevision,
          skipSegments: skipSegments,
          onChanged: canScrub
              ? (val) {
                  // The pointer can keep moving beyond either endpoint.
                  // The seek bar still tracks its raw X; the parent clock
                  // and track configuration need no identical target update.
                  if (_dragValue == null || _dragValue == val) return;
                  setState(() => _dragValue = val);
                }
              : null,
          onChangeStart: canScrub
              ? (val) {
                  widget.onSeekStart?.call();
                  setState(() => _dragValue = val);
                }
              : null,
          onChangeEnd: canScrub
              ? (val) {
                  if (_dragValue == null) return;
                  ref
                      .read(playerControllerProvider.notifier)
                      .seekTo(
                        Duration(
                          milliseconds: val.clamp(0, durationMs).toInt(),
                        ),
                      );
                  _cancelGesture();
                }
              : null,
          onChangeCancel: _cancelGesture,
        );
        if (edgeActions != null) {
          return Stack(
            clipBehavior: Clip.none,
            children: [
              // Give the thin line a taller touch target, with the control
              // buttons taking precedence where the targets meet.
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 24,
                child: seekBar,
              ),
              Padding(
                padding: PlayerProgressBar.inlineActionsPaddingOf(context),
                child: Row(
                  children: [
                    Expanded(child: timeHeader),
                    ...edgeActions,
                  ],
                ),
              ),
            ],
          );
        }

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            timeHeader,
            SizedBox(height: 36, child: seekBar),
          ],
        );
      },
    );
  }
}

/// A status, not a timeline action. Give it its own backing so a bright
/// scene and the variable lower-chrome gradient cannot wash out the label.
class _LivePlaybackBadge extends StatelessWidget {
  const _LivePlaybackBadge();

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      excludeSemantics: true,
      textDirection: TextDirection.rtl,
      label: appText(context, english: 'Live stream', arabic: 'بث مباشر'),
      child: Container(
        constraints: const BoxConstraints(minHeight: 22),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: const Color(0xE66B1622),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: const Color(0xA6FF9B8C)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.circle, color: Color(0xFFFFA899), size: 7),
            const SizedBox(width: 5),
            Flexible(
              // Keep the full label and system text scale even if a narrow
              // player needs a second line. Don't paint beyond the pill.
              child: Text(
                appText(context, english: 'LIVE', arabic: 'مباشر'),
                textDirection: TextDirection.rtl,
                textAlign: TextAlign.right,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                  fontSize: 11,
                  letterSpacing: 0.5,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

typedef _ProgressSignals = ({
  ValueListenable<Duration> position,
  ValueListenable<Duration>? buffer,
});

/// The readout only changes at displayed-second boundaries. Unlike the
/// visual playhead this never needs to follow every backend position sample.
class _TimelineTime extends StatefulWidget {
  const _TimelineTime({
    required this.duration,
    required this.position,
    required this.fixedPosition,
    required this.showRemaining,
  });

  final Duration duration;
  final ValueListenable<Duration> position;
  final Duration? fixedPosition;
  final bool showRemaining;

  @override
  State<_TimelineTime> createState() => _TimelineTimeState();
}

class _TimelineTimeState extends State<_TimelineTime> {
  Duration get _position => widget.fixedPosition ?? widget.position.value;

  ValueListenable<Duration>? get _livePosition =>
      widget.fixedPosition == null ? widget.position : null;

  late int _second;
  late PlaybackTimelineLabels _labels;

  int _displayedSecond() => playbackDisplayedSecond(
    widget.duration,
    _position,
    showRemaining: widget.showRemaining,
  );

  void _onSample() {
    final second = _displayedSecond();
    if (_second != second) setState(() => _second = second);
  }

  @override
  void initState() {
    super.initState();
    _labels = PlaybackTimelineLabels(widget.duration);
    _second = _displayedSecond();
    _livePosition?.addListener(_onSample);
  }

  @override
  void didUpdateWidget(_TimelineTime oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.duration != widget.duration) {
      _labels = PlaybackTimelineLabels(widget.duration);
    }
    final previous = oldWidget.fixedPosition == null
        ? oldWidget.position
        : null;
    final next = _livePosition;
    if (previous != next) {
      previous?.removeListener(_onSample);
      next?.addListener(_onSample);
    }
    _second = _displayedSecond();
  }

  @override
  void dispose() {
    _livePosition?.removeListener(_onSample);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Text(
    _labels.at(_position, showRemaining: widget.showRemaining),
    // Keep the familiar single line when it fits, but don't lose the end
    // of a long timestamp when the system's large-text setting is enabled.
    maxLines: 2,
    overflow: TextOverflow.ellipsis,
    style: const TextStyle(
      color: HotstarPlayerStyle.primaryText,
      fontSize: 13,
      fontWeight: FontWeight.w700,
      fontFeatures: [FontFeature.tabularFigures()],
    ),
  );
}

/// Listens to the backend clock only while the chrome can be seen.
/// Reopening it reads the current snapshot without waiting for a new backend
/// event (e.g. paused playback). Gesture state stays mounted, and other
/// playback listeners are independent.
class _ProgressClock extends StatefulWidget {
  const _ProgressClock({
    super.key,
    required this.player,
    required this.videoViewController,
    required this.builder,
  });

  final Player? player;
  final vv.VideoController? videoViewController;
  final Widget Function(
    BuildContext context,
    Duration duration,
    _ProgressSignals signals,
  )
  builder;

  @override
  State<_ProgressClock> createState() => _ProgressClockState();
}

class _ProgressClockState extends State<_ProgressClock> {
  final _subscriptions = <StreamSubscription<Duration>>[];
  Duration _duration = Duration.zero;
  // Position ticks must not invalidate buffered geometry (or vice versa).
  // Keep each signal stable across ticks, and supply the same snapshots to
  // independently painted track parts.
  final _position = ValueNotifier(Duration.zero);
  ValueNotifier<Duration>? _buffer;
  ValueNotifier<Duration> get _mediaKitBuffer =>
      _buffer ??= ValueNotifier(Duration.zero);
  late final _ProgressSignals _mediaKitSignals = (
    position: _position,
    buffer: _mediaKitBuffer,
  );
  late final _ProgressSignals _videoViewSignals = (
    position: _position,
    buffer: null,
  );
  bool _listening = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncListening();
  }

  @override
  void didUpdateWidget(_ProgressClock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.videoViewController != widget.videoViewController ||
        (widget.videoViewController == null &&
            oldWidget.player != widget.player)) {
      _detach(oldWidget);
      _syncListening();
    }
  }

  void _syncListening() {
    final enabled = _PlayerChromeActivity.enabledOf(context);
    if (enabled == _listening) return;
    if (enabled) {
      _attach();
    } else {
      _detach(widget);
    }
  }

  void _attach() {
    _listening = true;
    final controller = widget.videoViewController;
    if (controller != null) {
      _duration = Duration(
        milliseconds: controller.mediaInfo.value?.duration ?? 0,
      );
      _position.value = Duration(milliseconds: controller.position.value);
      controller.position.addListener(_onVideoViewPosition);
      controller.mediaInfo.addListener(_onVideoViewDuration);
      return;
    }

    final player = widget.player;
    if (player == null) {
      _duration = Duration.zero;
      _position.value = Duration.zero;
      return;
    }
    final state = player.state;
    _duration = state.duration;
    _position.value = state.position;
    final buffer = _mediaKitBuffer..value = state.buffer;
    final stream = player.stream;
    _listen(stream.position, (value) => _position.value = value);
    _listen(stream.duration, _setDuration);
    _listen(stream.buffer, (value) => buffer.value = value);
  }

  void _listen(Stream<Duration> stream, ValueChanged<Duration> save) {
    _subscriptions.add(
      stream.listen(
        save,
        onError: (Object _, StackTrace _) => save(Duration.zero),
      ),
    );
  }

  void _setDuration(Duration duration) {
    if (_duration != duration) setState(() => _duration = duration);
  }

  void _onVideoViewPosition() {
    _position.value = Duration(
      milliseconds: widget.videoViewController!.position.value,
    );
  }

  void _onVideoViewDuration() {
    _setDuration(
      Duration(
        milliseconds:
            widget.videoViewController!.mediaInfo.value?.duration ?? 0,
      ),
    );
  }

  void _detach(_ProgressClock oldWidget) {
    if (!_listening) return;
    _listening = false;
    oldWidget.videoViewController?.position.removeListener(
      _onVideoViewPosition,
    );
    oldWidget.videoViewController?.mediaInfo.removeListener(
      _onVideoViewDuration,
    );
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
  }

  @override
  void dispose() {
    _detach(widget);
    _position.dispose();
    _buffer?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(
    context,
    _duration,
    widget.videoViewController == null ? _mediaKitSignals : _videoViewSignals,
  );
}

class PlayerPlayPauseButton extends StatelessWidget {
  final Player? player;
  final vv.VideoController? videoViewController;
  final bool isLoading;
  final bool isTv;
  final double size;
  final FocusNode? focusNode;
  final VoidCallback? onPressed;

  /// When false the button shows the play/pause icon even while buffering — the
  /// buffering state is surfaced by the centered [PlayerBufferingIndicator]
  /// instead. Used for the corner button on desktop/TV so the spinner isn't
  /// hidden away where it's easy to miss.
  final bool showBufferingSpinner;
  final bool bareSpinner;

  /// The glyph's own size, when it should differ from the button's circle.
  ///
  /// The transport row draws play, back and forward at one size and gives
  /// each a target wider than the mark.
  final double? iconSize;

  /// The glyph's colour. The row that carries the transport paints it in the
  /// app's accent; the centred touch button stays white over the picture.
  ///
  /// [hoverColor] is what it becomes under a pointer, if anything.
  final Color? foregroundColor;
  final Color? hoverColor;

  const PlayerPlayPauseButton({
    super.key,
    required this.player,
    this.videoViewController,
    this.isLoading = false,
    this.isTv = false,
    this.size = 82,
    this.iconSize,
    this.foregroundColor,
    this.hoverColor,
    this.focusNode,
    this.onPressed,
    this.showBufferingSpinner = true,
    this.bareSpinner = false,
  });

  @override
  Widget build(BuildContext context) {
    return Consumer(
      builder: (context, ref, _) {
        final isBuffering =
            showBufferingSpinner &&
            ref.watch(playerControllerProvider.select((s) => s.isBuffering));
        final useExoPlayer = ref.watch(
          playerControllerProvider.select((s) => s.useExoPlayer),
        );

        if (useExoPlayer && videoViewController != null) {
          return ListenableBuilder(
            listenable: videoViewController!.playbackState,
            builder: (context, _) {
              final isPlaying =
                  videoViewController!.playbackState.value ==
                  vv.VideoControllerPlaybackState.playing;
              return _buildButton(
                context,
                isPlaying: isPlaying,
                isSpinning: isBuffering,
              );
            },
          );
        }

        final activePlayer = player;
        if (activePlayer == null) {
          return _buildButton(
            context,
            isPlaying: false,
            isSpinning: isBuffering,
          );
        }

        return StreamBuilder<bool>(
          // StreamBuilder otherwise preserves the previous player's latest
          // sample until the replacement publishes a play/pause change.
          key: ObjectKey(activePlayer),
          stream: activePlayer.stream.playing,
          initialData: activePlayer.state.playing,
          builder: (context, snapshot) {
            return _buildButton(
              context,
              isPlaying: snapshot.data ?? false,
              isSpinning: isBuffering,
            );
          },
        );
      },
    );
  }

  Widget _buildButton(
    BuildContext context, {
    required bool isPlaying,
    required bool isSpinning,
  }) {
    return CustomButton(
      focusNode: focusNode,
      onPressed: onPressed ?? (player == null ? null : () => player!.playOrPause()),
      showFocusHighlight: isTv,
      shape: const CircleBorder(),
      child: Semantics(
        label: isPlaying
            ? appText(context, english: 'Pause', arabic: 'إيقاف مؤقت')
            : appText(context, english: 'Play', arabic: 'تشغيل'),
        textDirection: appUsesEnglish(context)
            ? TextDirection.ltr
            : TextDirection.rtl,
        child: SizedBox(
          width: size,
          height: size,
          child: Center(
            child: isSpinning
                ? _PlayerSpinner(bare: bareSpinner)
                : _HoverTintedIcon(
                    icon: isPlaying
                        ? LucideIcons200.pause
                        : LucideIcons200.play,
                    color: foregroundColor ?? Colors.white,
                    hoverColor: hoverColor,
                    size: iconSize ?? size * 0.88,
                  ),
          ),
        ),
      ),
    );
  }
}

/// Relative-time button shown beside [PlayerPlayPauseButton] in the touch
/// centered overlay. The desktop/TV control row uses [PlayerIconButton]
/// for the same action instead, to match the rest of that row's buttons.
class PlayerSeekButton extends StatelessWidget {
  final bool forward;
  final int seconds;
  final String tooltip;
  final VoidCallback? onPressed;
  final double size;

  const PlayerSeekButton({
    super.key,
    required this.forward,
    required this.seconds,
    required this.tooltip,
    required this.onPressed,
    this.size = 52,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: CustomButton(
        onPressed: onPressed,
        shape: const CircleBorder(),
        child: SizedBox(
          width: size,
          height: size,
          child: Center(
            child: SeekIcon(
              forward: forward,
              seconds: seconds,
              size: size * 0.55,
              color: onPressed == null
                  ? HotstarPlayerStyle.mutedText
                  : Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}

/// Persistent speaker icon + slider for mouse-driven desktop control rows —
/// touch and TV keep their existing swipe/hardware volume handling, so this
/// is only used on desktop where hover+drag makes sense.
class PlayerVolumeControl extends ConsumerStatefulWidget {
  const PlayerVolumeControl({super.key});

  @override
  ConsumerState<PlayerVolumeControl> createState() =>
      _PlayerVolumeControlState();
}

class _PlayerVolumeControlState extends ConsumerState<PlayerVolumeControl> {
  double? _volume;
  double? _dragValue;
  bool _trackFocused = false;
  double? _lastNonZero;
  bool _isEnglish = false;
  bool _startedVolumeRead = false;

  /// A level waiting for the engine to finish taking the previous one.
  ///
  /// A drag produces changes far faster than the engine can accept them, and
  /// the point of following the drag is that the sound moves with the pointer.
  /// Queueing every step would fall further behind the longer the drag ran,
  /// so only the newest is kept and everything it overtook is dropped.
  double? _pendingLevel;
  bool _committing = false;
  int _refreshSerial = 0;

  /// Device volume uses the same range regardless of the playback engine.
  double get _maxVolume =>
      ref.read(playerControllerProvider).supportsVolumeBoost ? 2.0 : 1.0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Snapshot the app language before starting native work. Async failures
    // can report themselves without looking through a deactivated context.
    _isEnglish = appUsesEnglish(context);
    if (_startedVolumeRead) return;
    _startedVolumeRead = true;
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final serial = ++_refreshSerial;
    try {
      final level = await ref
          .read(playerControllerProvider.notifier)
          .getVolumeLevel();
      if (!mounted ||
          serial != _refreshSerial ||
          _committing ||
          _dragValue != null) {
        return;
      }
      if (!level.isFinite) return;
      final clamped = level.clamp(0.0, _maxVolume);
      if (clamped > 0) _lastNonZero = clamped;
      // The tap or drag release already drew its optimistic value. Only a
      // different device reading (for example a coarse step) needs a redraw.
      if (_volume != clamped) setState(() => _volume = clamped);
    } catch (_) {
      if (!mounted || serial != _refreshSerial) return;
      ref
          .read(playerGestureHandlerProvider.notifier)
          .showToast(
            _isEnglish
                ? "Couldn't read device volume"
                : 'تعذّر قراءة صوت الجهاز',
            Icons.error_outline,
          );
    }
  }

  Future<void> _commit(double value) async {
    _refreshSerial++;
    if (_committing) {
      _pendingLevel = value;
      return;
    }
    _committing = true;
    try {
      var next = value;
      while (true) {
        if (!mounted) return;
        try {
          await ref
              .read(playerControllerProvider.notifier)
              .setVolumeLevel(next);
        } catch (_) {
          if (!mounted) return;
          // A platform rejection belongs to just this value. Never discard a
          // more recent adjustment (especially Mute) queued behind it.
          if (_pendingLevel == null) {
            setState(() => _dragValue = null);
            unawaited(_refresh());
            ref
                .read(playerGestureHandlerProvider.notifier)
                .showToast(
                  _isEnglish
                      ? "Couldn't change device volume"
                      : 'تعذّر تغيير صوت الجهاز',
                  Icons.error_outline,
                );
            return;
          }
        }
        if (!mounted) return;
        final queued = _pendingLevel;
        if (queued == null) {
          if (_dragValue == null) unawaited(_refresh());
          return;
        }
        _pendingLevel = null;
        next = queued;
      }
    } finally {
      _committing = false;
    }
  }

  double? get _level => _dragValue ?? _volume;

  void _toggleMute() {
    final current = _level;
    if (current == null) return;
    final target = current > 0 ? 0.0 : _lastNonZero;
    if (target != null) _setLevel(target);
  }

  void _stepLevel(double delta) {
    final current = _level;
    if (current != null) _setLevel(current + delta);
  }

  void _setLevel(double value, {bool dragging = false}) {
    final level = value.clamp(0.0, _maxVolume);
    if ((_dragValue ?? _volume) == level) return;
    setState(() {
      if (dragging) {
        _dragValue = level;
      } else {
        _volume = level;
        if (level > 0) _lastNonZero = level;
        _dragValue = null;
      }
    });
    unawaited(_commit(level));
  }

  void _finishDrag() {
    // The last pointer update may have arrived after the most recent paint.
    // The sound has already followed it: reconcile, never write it again.
    final level = _dragValue;
    if (level == null) return;
    setState(() {
      _volume = level;
      if (level > 0) _lastNonZero = level;
      _dragValue = null;
    });
    if (!_committing) unawaited(_refresh());
  }

  KeyEventResult _trackKey(FocusNode _, KeyEvent event) {
    final adjust = event is KeyDownEvent || event is KeyRepeatEvent;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.arrowUp:
        if (adjust) _stepLevel(.05);
      case LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.arrowDown:
        if (adjust) _stepLevel(-.05);
      case LogicalKeyboardKey.home:
        if (adjust) _setLevel(0.0);
      case LogicalKeyboardKey.end:
        if (adjust) _setLevel(_maxVolume);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  static String _percentage(double level) => '${(level * 100).round()}%';

  IconData _iconFor(double value) =>
      value <= 0.0 ? LucideIcons200.volumeX : LucideIcons200.volume2;

  /// Where on the track the recording's own level sits.
  ///
  /// Not proportional: with amplification available, the range a viewer
  /// actually adjusts in — silence to full — takes the first 60% of the
  /// track and the gain beyond it shares the rest. A linear split would put
  /// every ordinary level in the left half of a short slider.
  static const double _normalFraction = 0.6;

  double _fractionFor(double value, double maxVolume) {
    if (maxVolume <= 1.0) return (value / maxVolume).clamp(0.0, 1.0);
    if (value <= 1.0) return (value * _normalFraction).clamp(0.0, 1.0);
    return (_normalFraction +
            ((value - 1.0) / (maxVolume - 1.0)) * (1 - _normalFraction))
        .clamp(0.0, 1.0);
  }

  double _valueFor(double fraction, double maxVolume) {
    final f = fraction.clamp(0.0, 1.0);
    if (maxVolume <= 1.0) return f * maxVolume;
    if (f <= _normalFraction) return (f / _normalFraction).clamp(0.0, 1.0);
    return 1.0 +
        ((f - _normalFraction) / (1 - _normalFraction)) * (maxVolume - 1.0);
  }

  /// White until the recording's own level, then warming through amber into
  /// red — the further past it, the hotter.
  Color _boostColor(double value, double maxVolume) {
    if (value <= 1.0 || maxVolume <= 1.0) return Colors.white;
    final t = ((value - 1.0) / (maxVolume - 1.0)).clamp(0.0, 1.0);
    return Color.lerp(const Color(0xFFF97316), const Color(0xFFDC2626), t)!;
  }

  // Icons the gesture handler's OSD uses for a volume (not brightness)
  // change - keyboard shortcuts and scroll/swipe volume adjustments only
  // surface through that OSD state, so this is how the slider notices them.
  static final Set<IconData> _volumeOsdIcons = {
    Icons.volume_off,
    Icons.volume_mute,
    Icons.volume_down,
    Icons.volume_up,
    Icons.campaign,
  };

  @override
  Widget build(BuildContext context) {
    ref.listen<PlayerGestureState>(playerGestureHandlerProvider, (
      previous,
      next,
    ) {
      if (_dragValue != null) return; // don't fight an active drag
      if (!next.showOSD || next.osdValue == null) return;
      if (!_volumeOsdIcons.contains(next.osdIcon)) return;
      // A hardware key can report a fresher level while the initial read
      // (or a previous write's readback) is still crossing the platform.
      _refreshSerial++;
      final clamped = next.osdValue!.clamp(0.0, _maxVolume);
      if (clamped == _volume) return;
      setState(() {
        _volume = clamped;
        if (clamped > 0) _lastNonZero = clamped;
      });
    });

    // Keep listening to the ceiling, not to unrelated playback state.
    final supportsBoost = ref.watch(
      playerControllerProvider.select((state) => state.supportsVolumeBoost),
    );
    final maxVolume = supportsBoost ? 2.0 : 1.0;
    final level = _level?.clamp(0.0, maxVolume);
    final display = level ?? 0.0;
    final canMute = level != null && (level > 0 || _lastNonZero != null);
    // Never present a guessed device percentage. Direct track input remains
    // available if the native read stalls or the system starts muted.
    final unavailable = level == null
        ? appText(
            context,
            english: 'Volume level unavailable',
            arabic: 'مستوى الصوت غير متاح',
          )
        : null;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        PlayerIconButton(
          icon: level == null ? LucideIcons200.volume : _iconFor(display),
          tooltip:
              unavailable ??
              (display > 0
                  ? appText(context, english: 'Mute', arabic: 'كتم الصوت')
                  : canMute
                  ? appText(
                      context,
                      english: 'Unmute',
                      arabic: 'إلغاء كتم الصوت',
                    )
                  : appText(
                      context,
                      english: 'Set volume with the slider',
                      arabic: 'اضبط الصوت من شريط المستوى',
                    )),
          onPressed: canMute ? _toggleMute : null,
        ),
        // A volume level always increases toward the right. Focus owns
        // arrows here; they must not bubble to the player's seek shortcuts.
        Directionality(
          textDirection: TextDirection.ltr,
          child: Focus(
            onFocusChange: (focused) => setState(() => _trackFocused = focused),
            onKeyEvent: _trackKey,
            child: Semantics(
              container: true,
              excludeSemantics: true,
              slider: true,
              label: _isEnglish ? 'Volume level' : 'مستوى الصوت',
              textDirection: _isEnglish ? TextDirection.ltr : TextDirection.rtl,
              hint: unavailable,
              value: level == null ? null : _percentage(level),
              increasedValue: level != null && level < maxVolume
                  ? _percentage((level + .05).clamp(0.0, maxVolume))
                  : null,
              decreasedValue: level != null && level > 0
                  ? _percentage((level - .05).clamp(0.0, maxVolume))
                  : null,
              onIncrease: level != null && level < maxVolume
                  ? () => _stepLevel(.05)
                  : null,
              onDecrease: level != null && level > 0
                  ? () => _stepLevel(-.05)
                  : null,
              child: Tooltip(
                message: unavailable ?? _percentage(display),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    border: _trackFocused
                        ? Border.all(color: Colors.white, width: 2)
                        : null,
                  ),
                  child: _VolumeTrack(
                    showThumb: level != null,
                    fraction: _fractionFor(display, maxVolume),
                    boostFraction: maxVolume > 1.0 ? _normalFraction : 1.0,
                    boostColor: _boostColor(display, maxVolume),
                    boosting: display > 1.0,
                    onTap: (f) => _setLevel(_valueFor(f, maxVolume)),
                    onDrag: (f) =>
                        _setLevel(_valueFor(f, maxVolume), dragging: true),
                    onDragEnd: _finishDrag,
                  ),
                ),
              ),
            ),
          ),
        ),
        if (display > 1.0) ...[
          const SizedBox(width: 8),
          Text(
            '${(display * 100).round()}%',
            style: TextStyle(
              color: _boostColor(display, maxVolume),
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ],
    );
  }
}

class _PlayerSpinner extends StatelessWidget {
  const _PlayerSpinner({required this.bare});

  final bool bare;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    // The same spinner can live in the touch Play/Pause button or in
    // the standalone overlay. Announce the stall in either location without
    // borrowing or replacing the surrounding transport action.
    return Semantics(
      container: true,
      excludeSemantics: true,
      liveRegion: true,
      textDirection: appUsesEnglish(context)
          ? TextDirection.ltr
          : TextDirection.rtl,
      label: appText(
        context,
        english: 'Buffering',
        arabic: 'جارٍ التخزين المؤقت',
      ),
      child: SizedBox.square(
        dimension: 42,
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            // Only the standalone player uses a contrast plate. Episode
            // playback leaves the picture visible through the ring.
            color: bare ? null : const Color(0xB8000000),
          ),
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: reduceMotion
                ? const Icon(
                    Icons.hourglass_empty_rounded,
                    size: 24,
                    color: Colors.white,
                    shadows: HotstarPlayerStyle.glyphShadows,
                  )
                // Keep the touch ring mounted through a hide/show cycle.
                // After fade-out the standalone indicator owns the stall;
                // resume this ring's original phase on the first visible tick.
                : TickerMode(
                    enabled: _PlayerChromeActivity.enabledOf(context),
                    child: const CircularProgressIndicator(
                      color: Colors.white,
                      strokeWidth: 3.5,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

class PlayerBufferingIndicator extends StatelessWidget {
  final bool isVisible;

  /// On touch the play/pause button lives in the screen centre and shows its
  /// own spinner, so this indicator is suppressed while the controls are
  /// visible. On desktop/TV the play/pause button is in the corner, so the
  /// centered indicator stays shown even with controls visible — otherwise a
  /// stall is easy to miss.
  final bool isTouch;

  final bool bareSpinner;

  const PlayerBufferingIndicator({
    super.key,
    this.isVisible = false,
    this.isTouch = false,
    this.bareSpinner = false,
  });

  @override
  Widget build(BuildContext context) {
    // The touch play/pause button already paints the spinner while chrome
    // is visible. This duplicate surface does not need playback listeners.
    if (isVisible && isTouch) return const SizedBox.shrink();
    return Consumer(
      builder: (context, ref, _) {
        final isBuffering = ref.watch(
          playerControllerProvider.select((s) => s.isBuffering),
        );
        final isLoading = ref.watch(
          playerControllerProvider.select((s) => s.isLoading),
        );

        if (!isBuffering && !isLoading) return const SizedBox.shrink();
        // While the blocking loading UI is up, defer to it.
        if (isLoading) return const SizedBox.shrink();

        return IgnorePointer(
          child: Center(child: _PlayerSpinner(bare: bareSpinner)),
        );
      },
    );
  }
}

// A logical interval is independent of the current viewport. Seams, like
// pointer coordinates, are always measured in logical pixels after projection.
typedef _TrackSpan = ({_TrackInterval source, double start, double end});

class _TrackInterval {
  final double start;
  final double end;
  final bool isSkipSegment;

  _TrackInterval({
    required this.start,
    required this.end,
    required this.isSkipSegment,
  });

  // Adjacent intervals each yield one logical pixel to the seam.
  double get leftInset => start > 0 ? 1 : 0;
  double get rightInset => end < 1 ? 1 : 0;

  double filledWidth(double fraction, double width) {
    if (start == 0 && end == 1) return fraction * width;
    if (fraction <= start) return 0;
    if (fraction >= end) return width;
    // The local width already excludes the seam. Project the clock
    // through the whole interval before trimming the leading pixel.
    final relative = (fraction - start) / (end - start);
    final fullWidth = width + leftInset + rightInset;
    return (relative * fullWidth - leftInset).clamp(0.0, width);
  }
}

class _SeekBar extends StatefulWidget {
  final _ProgressSignals signals;
  final double? fixedValue;
  final double durationMs;
  final double min;
  final double max;
  final double step;
  final FocusNode? focusNode;
  final VoidCallback? onArrowUp;
  final VoidCallback? onArrowDown;
  final bool canSeek;
  final bool focusable;
  final bool edgeAligned;
  final int gestureRevision;
  final VoidCallback onChangeCancel;
  final List<SkipSegment> skipSegments;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeStart;
  final ValueChanged<double>? onChangeEnd;

  const _SeekBar({
    super.key,
    required this.focusable,
    required this.edgeAligned,
    required this.signals,
    required this.fixedValue,
    required this.durationMs,
    required this.min,
    required this.max,
    required this.step,
    this.focusNode,
    this.onArrowUp,
    this.onArrowDown,
    required this.canSeek,
    required this.gestureRevision,
    required this.onChangeCancel,
    required this.skipSegments,
    this.onChanged,
    this.onChangeStart,
    this.onChangeEnd,
  });

  double get value =>
      (fixedValue ?? signals.position.value.inMilliseconds.toDouble()).clamp(
        min,
        max,
      );

  _TrackMotion get motion => (
    signals: signals,
    fixedValue: fixedValue,
    min: min,
    max: max,
    durationMs: durationMs,
  );

  @override
  State<_SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<_SeekBar> with DpadSliderLifecycle<_SeekBar> {
  static const double _edgeRailHeight = 4;

  bool _isDragging = false;
  bool _pointerDragging = false;
  double? _pendingDpadSeek;
  PlaybackChromeDeadline? _dpadCommit;

  bool _isTrackHovered = false;
  double _hoverX = 0.0;
  double? _lastDragValue;

  @override
  FocusNode? get suppliedSliderFocusNode => widget.focusNode;

  void _handleDpadSeek(double newValue) {
    if (_pointerDragging) return;
    if (!_isDragging) {
      setState(() {
        _isDragging = true;
      });
      widget.onChangeStart?.call(newValue);
    }
    widget.onChanged?.call(newValue);

    _pendingDpadSeek = newValue;
    (_dpadCommit ??= PlaybackChromeDeadline(
      _commitDpadSeek,
      const Duration(milliseconds: 500),
    )).restart();
  }

  void _commitDpadSeek() {
    final value = _pendingDpadSeek;
    _pendingDpadSeek = null;
    if (value != null && widget.canSeek) widget.onChangeEnd?.call(value);
    setState(() => _isDragging = false);
  }

  void _cancelDpadCommit() {
    _dpadCommit?.cancel();
    _pendingDpadSeek = null;
  }

  @override
  void didUpdateWidget(_SeekBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.gestureRevision != widget.gestureRevision ||
        oldWidget.canSeek && !widget.canSeek) {
      _cancelDpadCommit();
      _isDragging = false;
      _pointerDragging = false;
      _lastDragValue = null;
      _hoverX = 0;
    }
  }

  @override
  void dispose() {
    _dpadCommit?.cancel();
    super.dispose();
  }

  void _cancelPointerDrag() {
    if (!_pointerDragging) return;
    setState(() {
      _isDragging = false;
      _pointerDragging = false;
    });
    _lastDragValue = null;
    widget.onChangeCancel();
  }

  double _getValueFromOffset(double localX, double trackWidth) {
    if (trackWidth <= 0) return widget.min;
    final ratio = (localX / trackWidth).clamp(0.0, 1.0);
    return widget.min + ratio * (widget.max - widget.min);
  }

  ({
    List<SkipSegment> segments,
    double min,
    double max,
    List<_TrackInterval> intervals,
  })?
  _trackIntervals;

  List<_TrackInterval> _logicalIntervals() {
    final cached = _trackIntervals;
    if (cached != null &&
        identical(cached.segments, widget.skipSegments) &&
        cached.min == widget.min &&
        cached.max == widget.max) {
      return cached.intervals;
    }

    // Merge and sort once per source or duration, not once per width.
    final List<_TrackInterval> intervals = [];
    if (widget.max <= widget.min || widget.skipSegments.isEmpty) {
      intervals.add(_TrackInterval(start: 0.0, end: 1.0, isSkipSegment: false));
    } else {
      final List<_TrackInterval> rawIntervals = [];
      for (final seg in widget.skipSegments) {
        final double startMs = seg.startTime * 1000.0;
        final double endMs = seg.endTime * 1000.0;
        final double startRatio = (startMs / (widget.max - widget.min)).clamp(
          0.0,
          1.0,
        );
        final double endRatio = (endMs / (widget.max - widget.min)).clamp(
          0.0,
          1.0,
        );
        if (startRatio < endRatio) {
          rawIntervals.add(
            _TrackInterval(
              start: startRatio,
              end: endRatio,
              isSkipSegment: true,
            ),
          );
        }
      }

      rawIntervals.sort((a, b) => a.start.compareTo(b.start));

      double currentX = 0.0;
      for (final seg in rawIntervals) {
        if (seg.start > currentX) {
          intervals.add(
            _TrackInterval(
              start: currentX,
              end: seg.start,
              isSkipSegment: false,
            ),
          );
        }
        final double segStart = seg.start.clamp(currentX, 1.0);
        final double segEnd = seg.end.clamp(segStart, 1.0);
        if (segStart < segEnd) {
          intervals.add(
            _TrackInterval(start: segStart, end: segEnd, isSkipSegment: true),
          );
          currentX = segEnd;
        }
      }
      if (currentX < 1.0) {
        intervals.add(
          _TrackInterval(start: currentX, end: 1.0, isSkipSegment: false),
        );
      }
    }

    _trackIntervals = (
      segments: widget.skipSegments,
      min: widget.min,
      max: widget.max,
      intervals: intervals,
    );
    return intervals;
  }

  ({List<_TrackInterval> source, double width, List<_TrackSpan> spans})?
  _projection;

  List<_TrackSpan> _visualIntervals(double width) {
    final source = _logicalIntervals();
    final previous = _projection;
    if (previous != null &&
        identical(previous.source, source) &&
        previous.width == width) {
      return previous.spans;
    }
    final spans = <_TrackSpan>[];
    for (final interval in source) {
      final start = interval.start * width + interval.leftInset;
      final end = interval.end * width - interval.rightInset;
      if (start < end) spans.add((source: interval, start: start, end: end));
    }
    _projection = (source: source, width: width, spans: spans);
    return spans;
  }

  // A segment narrower than its two seams can disappear on resize.
  // Retain the slots only when every visible segment is still the same.
  static bool _sameIntervals(List<_TrackSpan> a, List<_TrackSpan> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i].source, b[i].source)) return false;
    }
    return true;
  }

  _SeekTrackLayers? _lastTrackLayers;

  _SeekTrackLayers _trackLayers(
    List<_TrackSpan> intervals,
    _TrackMotion motion,
    int hoveredIndex,
    Color accent,
  ) {
    final previous = _lastTrackLayers;
    if (previous != null &&
        previous.extent.motion == motion &&
        previous.hoveredIndex == hoveredIndex &&
        previous.accent == accent &&
        previous.edgeAligned == widget.edgeAligned &&
        _sameIntervals(previous.intervals, intervals)) {
      return previous;
    }
    final extent = previous != null && previous.extent.motion == motion
        ? previous.extent
        : _TrackExtentCache(motion);
    final children = <LayoutId>[];
    // Keep this paint order: backgrounds first, then buffered and played.
    for (final layer in _TrackLayer.values) {
      for (var i = 0; i < intervals.length; i++) {
        final source = intervals[i].source;
        final height = widget.edgeAligned
            ? _edgeRailHeight
            : (i == hoveredIndex ? 7.0 : 5.0);
        children.add(
          LayoutId(
            id: children.length,
            child: layer == _TrackLayer.background
                ? _buildIntervalBackground(source, height)
                : _buildIntervalFill(
                    source,
                    extent,
                    height,
                    accent,
                    buffered: layer == _TrackLayer.buffered,
                  ),
          ),
        );
      }
    }
    return _lastTrackLayers = (
      extent: extent,
      intervals: intervals,
      hoveredIndex: hoveredIndex,
      accent: accent,
      edgeAligned: widget.edgeAligned,
      children: children,
    );
  }

  Widget _buildIntervalBackground(_TrackInterval interval, double height) =>
      Align(
        alignment: Alignment.center,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          curve: const Cubic(0.4, 0.0, 0.2, 1.0),
          height: height,
          width: double.infinity,
          decoration: BoxDecoration(
            borderRadius: widget.edgeAligned ? null : BorderRadius.circular(4),
            color: interval.isSkipSegment
                ? HotstarPlayerStyle.skipSegment.withValues(alpha: 0.35)
                : const Color(0x4DCFDEF6), // rgba(207, 222, 246, 0.30)
          ),
        ),
      );

  ({int second, Text child})? _tooltipLabel;

  Text _tooltipTime(double ms) {
    final second = ms.isFinite ? ms.toInt() ~/ 1000 : 0;
    final previous = _tooltipLabel;
    if (previous != null && previous.second == second) return previous.child;

    final child = Text(
      formatPlayerDuration(Duration(seconds: second)),
      style: const TextStyle(
        color: Colors.white,
        fontSize: 11,
        fontWeight: FontWeight.w700,
        fontFeatures: [FontFeature.tabularFigures()],
        height: 1.0,
      ),
    );
    _tooltipLabel = (second: second, child: child);
    return child;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: sliderNode,
      canRequestFocus: widget.focusable,
      skipTraversal: !widget.focusable,
      onKeyEvent: (node, event) {
        if (!widget.focusable) return KeyEventResult.ignored;
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }

        final logicalKey = event.logicalKey;

        // A second key press can arrive before the first preview has
        // rebuilt. Accumulate from the pending request, not the last paint.
        if (logicalKey == LogicalKeyboardKey.arrowLeft ||
            logicalKey == LogicalKeyboardKey.arrowRight) {
          final current = _pendingDpadSeek ?? widget.value;
          final step = logicalKey == LogicalKeyboardKey.arrowRight
              ? widget.step
              : -widget.step;
          final next = (current + step).clamp(widget.min, widget.max);
          if (next != current) _handleDpadSeek(next);
          return KeyEventResult.handled;
        }

        // Up arrow: move focus up
        if (logicalKey == LogicalKeyboardKey.arrowUp) {
          if (widget.onArrowUp != null) {
            widget.onArrowUp!();
            return KeyEventResult.handled;
          }
          final success = sliderNode.focusInDirection(TraversalDirection.up);
          if (!success) {
            sliderNode.previousFocus();
          }
          return KeyEventResult.handled;
        }

        // Down arrow: move focus down
        if (logicalKey == LogicalKeyboardKey.arrowDown) {
          if (widget.onArrowDown != null) {
            widget.onArrowDown!();
            return KeyEventResult.handled;
          }
          final success = sliderNode.focusInDirection(TraversalDirection.down);
          if (!success) {
            sliderNode.nextFocus();
          }
          return KeyEventResult.handled;
        }

        return KeyEventResult.ignored;
      },
      child: Container(
        decoration: widget.edgeAligned
            ? null
            : BoxDecoration(
                borderRadius: BorderRadius.circular(24),
                border: sliderFocused
                    ? Border.all(
                        color: Theme.of(context).colorScheme.primary,
                        width: 2,
                      )
                    : Border.all(color: Colors.transparent, width: 2),
              ),
        padding: widget.edgeAligned
            ? null
            : EdgeInsets.symmetric(
                horizontal: sliderFocused ? 6.0 : 8.0,
                vertical: sliderFocused ? 2.0 : 4.0,
              ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final trackWidth = constraints.maxWidth;
            final visualIntervals = _visualIntervals(trackWidth);
            final hoveredIntervalIndex = _isTrackHovered || _isDragging
                ? visualIntervals.indexWhere(
                    (interval) =>
                        _hoverX >= interval.start && _hoverX <= interval.end,
                  )
                : -1;
            final layers = _trackLayers(
              visualIntervals,
              widget.motion,
              hoveredIntervalIndex,
              Theme.of(context).colorScheme.primary,
            );
            final extent = layers.extent;

            // Thumb grows (but stays a round handle) while hovering anywhere
            // on the track or actively dragging — always visible at rest so
            // the scrubber reads as a persistent handle rather than a marker
            // that only appears on interaction.
            final bool isMorphed = _isDragging || _isTrackHovered;

            final double thumbWidth;
            final double thumbHeight;
            final double thumbRadius;
            final double thumbOpacity;

            if (isMorphed) {
              thumbWidth = 18.0;
              thumbHeight = 18.0;
              thumbRadius = 9.0;
              thumbOpacity = 1.0;
            } else if (sliderFocused) {
              thumbWidth = 16.0;
              thumbHeight = 16.0;
              thumbRadius = 8.0;
              thumbOpacity = 1.0;
            } else {
              thumbWidth = 14.0;
              thumbHeight = 14.0;
              thumbRadius = 7.0;
              thumbOpacity = 1.0;
            }

            return MouseRegion(
              onEnter: (_) {
                if (widget.canSeek) {
                  setState(() => _isTrackHovered = true);
                }
              },
              onExit: (_) {
                setState(() {
                  _isTrackHovered = false;
                  _hoverX = 0.0;
                });
              },
              onHover: (event) {
                final x = event.localPosition.dx;
                if (widget.canSeek && _hoverX != x) {
                  setState(() => _hoverX = x);
                }
              },
              cursor: widget.canSeek
                  ? SystemMouseCursors.click
                  : SystemMouseCursors.basic,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragStart: widget.canSeek
                    ? (details) {
                        _cancelDpadCommit();
                        setState(() {
                          _isDragging = true;
                          _pointerDragging = true;
                          _hoverX = details.localPosition.dx;
                        });
                        final val = _getValueFromOffset(
                          details.localPosition.dx,
                          trackWidth,
                        );
                        _lastDragValue = val;
                        widget.onChangeStart?.call(val);
                      }
                    : null,
                onHorizontalDragUpdate: widget.canSeek
                    ? (details) {
                        if (!_pointerDragging) return;
                        setState(() {
                          _hoverX = details.localPosition.dx;
                        });
                        final val = _getValueFromOffset(
                          details.localPosition.dx,
                          trackWidth,
                        );
                        _lastDragValue = val;
                        widget.onChanged?.call(val);
                      }
                    : null,
                onHorizontalDragEnd: widget.canSeek
                    ? (details) {
                        if (!_pointerDragging) return;
                        setState(() {
                          _isDragging = false;
                          _pointerDragging = false;
                        });
                        widget.onChangeEnd?.call(
                          _lastDragValue ?? widget.value,
                        );
                        _lastDragValue = null;
                      }
                    : null,
                onHorizontalDragCancel: widget.canSeek
                    ? _cancelPointerDrag
                    : null,
                onTapUp: widget.canSeek
                    ? (details) {
                        if (_pendingDpadSeek != null) {
                          _cancelDpadCommit();
                          setState(() => _isDragging = false);
                        }
                        final val = _getValueFromOffset(
                          details.localPosition.dx,
                          trackWidth,
                        );
                        widget.onChangeStart?.call(val);
                        widget.onChanged?.call(val);
                        widget.onChangeEnd?.call(val);
                      }
                    : null,
                child: Listener(
                  behavior: HitTestBehavior.translucent,
                  // Raw cancel fires before the ancestor drag recognizer,
                  // which can otherwise report end for an already-won drag.
                  onPointerCancel: (_) => _cancelPointerDrag(),
                  child: Container(
                    width: double.infinity,
                    padding: widget.edgeAligned
                        ? null
                        : const EdgeInsets.symmetric(vertical: 12),
                    child: CustomMultiChildLayout(
                      delegate: _SeekLayout(
                        visualIntervals,
                        hoverX: _hoverX,
                        edgeHeight: widget.edgeAligned ? _edgeRailHeight : null,
                      ),
                      children: [
                        ...layers.children,

                        // 3.5 Hover Vertical Line (only when hovered and not dragging)
                        if (_isTrackHovered && !_isDragging)
                          (() {
                            final height = hoveredIntervalIndex == -1
                                ? 8.0
                                : 7.0;

                            return LayoutId(
                              id: _SeekOverlay.marker,
                              child: FractionalTranslation(
                                translation: const Offset(-0.5, 0.0),
                                child: Align(
                                  alignment: Alignment.center,
                                  child: Container(
                                    width: 1.5,
                                    height: height,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            );
                          }()),

                        // 3.6 Hover/Drag Timestamp Tooltip (visible on hover and during active drag)
                        if (_isTrackHovered || _isDragging)
                          (() {
                            final x =
                                (_pendingDpadSeek == null
                                        ? _hoverX
                                        : extent.fraction(buffered: false) *
                                              trackWidth)
                                    .clamp(0.0, trackWidth);
                            final fraction = trackWidth == 0
                                ? 0.0
                                : x / trackWidth;
                            final time =
                                _pendingDpadSeek?.clamp(
                                  widget.min,
                                  widget.max,
                                ) ??
                                _getValueFromOffset(x, trackWidth);
                            // The old fixed 20px margin could not contain a
                            // long clock and inverted on a tiny viewport.
                            // Place the complete pill above the track and
                            // let its own width determine both endpoints.
                            return LayoutId(
                              id: _SeekOverlay.time,
                              child: Align(
                                heightFactor: 1,
                                alignment: Alignment(fraction * 2 - 1, 0),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10.0,
                                    vertical: 5.0,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(
                                      0xE61A1A1A,
                                    ), // rgba(26, 26, 26, 0.9) - dark grey
                                    borderRadius: BorderRadius.circular(
                                      16.0,
                                    ), // Pill shape
                                    border: Border.all(
                                      color: Colors.white.withValues(
                                        alpha: 0.15,
                                      ),
                                      width: 0.5,
                                    ),
                                    boxShadow: [
                                      BoxShadow(
                                        color: Colors.black.withValues(
                                          alpha: 0.25,
                                        ),
                                        blurRadius: 4.0,
                                        offset: const Offset(0.0, 2.0),
                                      ),
                                    ],
                                  ),
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: _tooltipTime(time),
                                  ),
                                ),
                              ),
                            );
                          }()),

                        // The thumb also follows the clock in paint. Its
                        // independently animated hover/focus size is unchanged.
                        if (widget.canSeek)
                          LayoutId(
                            id: _SeekOverlay.thumb,
                            child: IgnorePointer(
                              child: _PlayheadOffset(
                                extent: extent,
                                trackWidth: trackWidth,
                                child: FractionalTranslation(
                                  translation: Offset(
                                    -0.5,
                                    widget.edgeAligned ? 0.5 : 0,
                                  ),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 150),
                                    curve: const Cubic(0.4, 0.0, 0.2, 1.0),
                                    width: thumbWidth,
                                    height: thumbHeight,
                                    decoration: BoxDecoration(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .primary
                                          .withValues(alpha: thumbOpacity),
                                      borderRadius: BorderRadius.circular(
                                        thumbRadius,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildIntervalFill(
    _TrackInterval interval,
    _TrackExtentCache extent,
    double height,
    Color accent, {
    required bool buffered,
  }) {
    return Align(
      alignment: Alignment.center,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        curve: const Cubic(0.4, 0.0, 0.2, 1.0),
        height: height,
        width: double.infinity,
        child: ClipRRect(
          clipper: _TimelineClipper(
            extent,
            interval,
            buffered: buffered,
            radius: widget.edgeAligned ? Radius.zero : const Radius.circular(4),
          ),
          child: ColoredBox(
            color: buffered
                ? Colors.white.withValues(alpha: 0.25)
                : interval.isSkipSegment
                ? HotstarPlayerStyle.skipSegment
                : accent,
          ),
        ),
      ),
    );
  }
}

enum _TrackLayer { background, buffered, played }

enum _SeekOverlay { marker, time, thumb }

/// Keep layer slots mounted while fullscreen motion changes the track width.
/// Animated rail heights still determine their own vertical placement.
class _SeekLayout extends MultiChildLayoutDelegate {
  _SeekLayout(this.spans, {required this.hoverX, required this.edgeHeight});

  final List<_TrackSpan> spans;
  final double hoverX;
  final double? edgeHeight;

  @override
  void performLayout(Size size) {
    void place(Object id, double left, {double? width, double? bottom}) {
      final child = layoutChild(id, BoxConstraints.tightFor(width: width));
      final top = bottom == null
          ? (size.height - child.height) / 2
          : size.height - bottom - child.height;
      positionChild(id, Offset(left, top));
    }

    final edge = edgeHeight;
    final bottom = edge == null ? null : 0.0;
    var id = 0;
    for (var i = 0; i < _TrackLayer.values.length; i++) {
      for (final span in spans) {
        place(id++, span.start, width: span.end - span.start, bottom: bottom);
      }
    }
    if (hasChild(_SeekOverlay.marker)) {
      place(_SeekOverlay.marker, hoverX, bottom: bottom);
    }
    if (hasChild(_SeekOverlay.time)) {
      place(_SeekOverlay.time, 0, width: size.width, bottom: 20);
    }
    if (hasChild(_SeekOverlay.thumb)) {
      place(_SeekOverlay.thumb, 0, bottom: edge == null ? null : edge / 2);
    }
  }

  @override
  bool shouldRelayout(_SeekLayout oldDelegate) =>
      oldDelegate.spans != spans ||
      oldDelegate.hoverX != hoverX ||
      oldDelegate.edgeHeight != edgeHeight;
}

typedef _SeekTrackLayers = ({
  _TrackExtentCache extent,
  List<_TrackSpan> intervals,
  int hoveredIndex,
  Color accent,
  bool edgeAligned,
  List<LayoutId> children,
});

/// Clock inputs do not change when the player grows or shrinks.
typedef _TrackMotion = ({
  _ProgressSignals signals,
  double? fixedValue,
  double min,
  double max,
  double durationMs,
});

extension on _TrackMotion {
  // A drag or D-pad preview has a fixed playhead. Playback still updates
  // its snapshot, but it can no longer change that playhead's pixels.
  ValueListenable<Duration>? get livePlayhead =>
      fixedValue == null ? signals.position : null;
}

/// Share normalization across all fills and the thumb. Those render objects
/// observe the same sample, even when several samples arrive before a frame.
class _TrackExtentCache {
  _TrackExtentCache(this.motion)
    : liveBuffer = motion.durationMs > 0 ? motion.signals.buffer : null;

  final _TrackMotion motion;
  // With no known duration, the buffered fill is always empty. Keep the
  // MediaKit snapshot current for when duration arrives, without dispatching
  // unusable samples to every clip. VideoView does not supply buffer data.
  final ValueListenable<Duration>? liveBuffer;
  int? _positionMs;
  int? _bufferMs;
  double? _played;
  double _buffered = 0.0;

  double fraction({required bool buffered}) {
    if (buffered) {
      final buffer = liveBuffer;
      if (buffer == null) return 0.0;
      final ms = buffer.value.inMilliseconds;
      if (_bufferMs != ms) {
        _bufferMs = ms;
        _buffered = _bufferFraction(ms);
      }
      return _buffered;
    }
    final fixed = motion.fixedValue;
    if (fixed != null) return _played ??= _playedFraction(fixed);

    final ms = motion.signals.position.value.inMilliseconds;
    if (_positionMs != ms) {
      _positionMs = ms;
      _played = _playedFraction(ms);
    }
    return _played!;
  }

  double _bufferFraction(int ms) => (ms / motion.durationMs).clamp(0.0, 1.0);

  double _playedFraction(num ms) {
    final range = motion.max - motion.min;
    return range > 0 ? ((ms - motion.min) / range).clamp(0.0, 1.0) : 0.0;
  }
}

class _TimelineClipper extends CustomClipper<RRect> {
  _TimelineClipper(
    this.extent,
    this.interval, {
    required this.buffered,
    required this.radius,
  }) : _signal = buffered ? extent.liveBuffer : extent.motion.livePlayhead;

  final _TrackExtentCache extent;
  final _TrackInterval interval;
  final bool buffered;
  final Radius radius;
  final ValueListenable<Duration>? _signal;
  double? _laidOutWidth;
  double? _lastClipWidth;

  // Each instance belongs to exactly one ClipRRect. Follow that render
  // object's attachment rather than keeping any clock listeners alive.
  VoidCallback? _invalidate;

  @override
  void addListener(VoidCallback listener) {
    assert(_invalidate == null);
    _invalidate = listener;
    _signal?.addListener(_onSample);
  }

  @override
  void removeListener(VoidCallback listener) {
    assert(_invalidate == listener);
    _signal?.removeListener(_onSample);
    _invalidate = null;
    _laidOutWidth = null;
    _lastClipWidth = null;
  }

  double _clipWidth(double width) =>
      interval.filledWidth(extent.fraction(buffered: buffered), width);

  void _onSample() {
    final laidOutWidth = _laidOutWidth;
    if (laidOutWidth != null) {
      final next = _clipWidth(laidOutWidth);
      // A clock sample cannot change an already full or still empty fill
      // unless it crosses that interval. Keep the exact fractional clip
      // in the moving interval; no rounding or sampling changes.
      if (_lastClipWidth == next) return;
      _lastClipWidth = next;
    }
    _invalidate?.call();
  }

  @override
  RRect getClip(Size size) {
    _laidOutWidth = size.width;
    final width = _clipWidth(size.width);
    _lastClipWidth = width;
    return RRect.fromRectAndRadius(
      Rect.fromLTWH(0, 0, width, size.height),
      radius,
    );
  }

  @override
  bool shouldReclip(_TimelineClipper oldClipper) =>
      oldClipper.extent.motion != extent.motion ||
      oldClipper.interval != interval ||
      oldClipper.buffered != buffered ||
      oldClipper.radius != radius;
}

class _PlayheadOffset extends SingleChildRenderObjectWidget {
  const _PlayheadOffset({
    required this.extent,
    required this.trackWidth,
    required super.child,
  });

  final double trackWidth;

  final _TrackExtentCache extent;

  @override
  _RenderPlayheadOffset createRenderObject(BuildContext context) =>
      _RenderPlayheadOffset(extent, trackWidth);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPlayheadOffset renderObject,
  ) {
    renderObject
      ..extent = extent
      ..trackWidth = trackWidth;
  }
}

/// The thumb is decorative (the whole track handles pointer/keyboard input).
/// Its translation cannot affect layout or hit testing.
class _RenderPlayheadOffset extends RenderProxyBox {
  _RenderPlayheadOffset(this._extent, this._trackWidth);

  double _trackWidth;
  set trackWidth(double width) {
    if (width == _trackWidth) return;
    _trackWidth = width;
    markNeedsPaint();
  }

  _TrackExtentCache _extent;
  double? _paintedEdge;

  void _onPositionChanged() {
    // Outside the timeline the thumb is already clamped. Avoid requesting a
    // frame for another sample that cannot change its painted offset. Leave
    // the in-range path free of extra normalization work.
    final edge = _paintedEdge;
    if (edge != null && edge == _extent.fraction(buffered: false)) return;
    markNeedsPaint();
  }

  set extent(_TrackExtentCache value) {
    if (identical(value, _extent)) return;
    final oldMotion = _extent.motion;
    _extent = value;
    if (value.motion == oldMotion) return;
    final previous = oldMotion.livePlayhead;
    final next = value.motion.livePlayhead;
    if (attached && previous != next) {
      previous?.removeListener(_onPositionChanged);
      next?.addListener(_onPositionChanged);
    }
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _extent.motion.livePlayhead?.addListener(_onPositionChanged);
  }

  @override
  void detach() {
    _extent.motion.livePlayhead?.removeListener(_onPositionChanged);
    _paintedEdge = null;
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final thumb = child;
    if (thumb == null) return;
    final fraction = _extent.fraction(buffered: false);
    _paintedEdge = fraction == 0.0 || fraction == 1.0 ? fraction : null;
    final dx = fraction * _trackWidth;
    context.paintChild(thumb, offset + Offset(dx, 0));
  }
}

/// The volume track, drawn rather than themed.
///
/// A [Slider] paints one colour either side of its thumb, and this track has
/// three things to say: the level so far, how much of that is amplification
/// the recording never carried, and the room left. Two rounded bars and a dot
/// say all three, and the whole strip answers a click anywhere along it.
class _VolumeTrack extends StatelessWidget {
  const _VolumeTrack({
    required this.showThumb,
    required this.fraction,
    required this.boostFraction,
    required this.boostColor,
    required this.boosting,
    required this.onTap,
    required this.onDrag,
    required this.onDragEnd,
  });

  final bool showThumb;
  final double fraction;

  /// Where the recording's own level sits along the track.
  final double boostFraction;
  final Color boostColor;
  final bool boosting;
  final ValueChanged<double> onTap;
  final ValueChanged<double> onDrag;
  final VoidCallback onDragEnd;

  static const double _width = 108;
  static const double _height = 8;
  static const double _thumb = 14;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final filled = (_width * fraction).clamp(0.0, _width);
    final breakStop = fraction <= 0
        ? 0.0
        : (boostFraction / fraction).clamp(0.0, 1.0);

    // The whole strip is the target, not the eight-point bar: a level is
    // worth hitting without aiming.
    return SizedBox(
      width: _width,
      height: 44,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (details) => onTap(_at(details.localPosition.dx)),
        onHorizontalDragStart: (details) =>
            onDrag(_at(details.localPosition.dx)),
        onHorizontalDragUpdate: (details) =>
            onDrag(_at(details.localPosition.dx)),
        onHorizontalDragEnd: (_) => onDragEnd(),
        onHorizontalDragCancel: onDragEnd,
        child: Stack(
          alignment: Alignment.centerLeft,
          clipBehavior: Clip.none,
          children: [
            Container(
              height: _height,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(999),
              ),
            ),
            // The stretch of track that is amplification, marked before it is
            // reached. A viewer should be able to see where the recording's
            // own level ends without having to push past it first.
            if (boostFraction < 1)
              Positioned(
                left: _width * boostFraction,
                right: 0,
                child: Container(
                  height: _height,
                  decoration: BoxDecoration(
                    color: const Color(0xFFDC2626).withValues(alpha: 0.32),
                    borderRadius: const BorderRadius.horizontal(
                      right: Radius.circular(999),
                    ),
                  ),
                ),
              ),
            SizedBox(
              width: filled,
              child: Container(
                height: _height,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: boosting ? null : accent.withValues(alpha: 0.92),
                  gradient: boosting
                      ? LinearGradient(
                          stops: <double>[breakStop, breakStop, 1],
                          colors: <Color>[
                            accent.withValues(alpha: 0.92),
                            const Color(0xFFF97316),
                            boostColor,
                          ],
                        )
                      : null,
                ),
              ),
            ),
            if (showThumb)
              Positioned(
                left: filled - _thumb / 2,
                child: Container(
                  width: _thumb,
                  height: _thumb,
                  decoration: BoxDecoration(
                    color: boosting ? boostColor : accent,
                    shape: BoxShape.circle,
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x99000000),
                        blurRadius: 8,
                        offset: Offset(0, 2),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  double _at(double dx) => (dx / _width).clamp(0.0, 1.0);
}

/// An icon that answers the pointer with a colour.
///
/// The buttons around it are [PlayerIconButton]s, which do this for
/// themselves; play and pause draw their own glyph and had nothing to say
/// when the pointer arrived.
class _HoverTintedIcon extends StatefulWidget {
  const _HoverTintedIcon({
    required this.icon,
    required this.color,
    required this.size,
    this.hoverColor,
  });

  final IconData icon;
  final Color color;
  final Color? hoverColor;
  final double size;

  @override
  State<_HoverTintedIcon> createState() => _HoverTintedIconState();
}

class _HoverTintedIconState extends State<_HoverTintedIcon> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final hover = widget.hoverColor;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 120),
        child: Icon(
          widget.icon,
          key: ValueKey<bool>(_hovered && hover != null),
          color: _hovered && hover != null ? hover : widget.color,
          size: widget.size,
        ),
      ),
    );
  }
}
