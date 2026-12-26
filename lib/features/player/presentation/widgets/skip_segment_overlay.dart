import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show Bidi;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:video_view/video_view.dart' as vv;

import '../../../../l10n/generated/app_localizations.dart';
import '../../../skip/data/skip_service.dart';
import '../player_controller.dart';
import '../player_gesture_handler.dart';
import '../../../settings/presentation/player_settings_provider.dart';
import 'episode_chrome_motion.dart';
import 'episode_startup_artwork.dart';
import 'player_prompt_placement.dart';
import 'player_key_activation.dart';

/// Displays a contextual "Skip Intro / Skip Recap / Skip Outro" button
/// when the current playback position falls inside a known [SkipSegment].
///
/// Position tracking is self-contained for both playback backends.
class SkipSegmentOverlay extends ConsumerStatefulWidget {
  final Player? player;
  final vv.VideoController? videoViewController;
  final List<SkipSegment> skipSegments;
  final bool isTv;
  final bool controlsVisible;
  final bool inEpisodeHeader;
  final bool touchEpisode;
  final VoidCallback? onFocusReturned;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onActiveSegmentChanged;

  const SkipSegmentOverlay({
    super.key,
    required this.player,
    required this.skipSegments,
    this.videoViewController,
    this.isTv = false,
    this.controlsVisible = false,
    this.inEpisodeHeader = false,
    this.touchEpisode = false,
    this.onFocusReturned,
    this.focusNode,
    this.onActiveSegmentChanged,
  });

  @override
  ConsumerState<SkipSegmentOverlay> createState() => _SkipSegmentOverlayState();
}

class _SkipSegmentOverlayState extends ConsumerState<SkipSegmentOverlay> {
  (SkipType, double)? _lastSkipKey;
  Timer? _skipDebounceTimer;

  FocusNode? _ownedFocusNode;
  FocusNode get _focusNode =>
      widget.focusNode ?? (_ownedFocusNode ??= FocusNode());

  SkipSegment? _activeSegment;
  // Retain the same slot while the last visible action fades out.
  SkipType? _lastCueType;

  // A segment can only enter or leave at one of its boundaries, including
  // overlaps. Between adjacent boundaries the first matching segment is
  // unchanged, so normal playback ticks can avoid reading the list.
  double _windowStart = double.infinity;
  double _windowEnd = double.negativeInfinity;

  /// Segments already auto-skipped in this episode, so seeking back into one
  /// doesn't immediately fling the viewer forward again.
  /// Keyed by kind and start time rather than by instance: the segment list
  /// is rebuilt whenever a source resolves, and a fresh instance of the same
  /// opening must still count as already skipped.
  final Set<(SkipType, double)> _autoSkipped = {};
  bool _awaitingEpisodePosition = false;

  static (SkipType, double) _segmentKey(SkipSegment s) => (s.type, s.startTime);
  StreamSubscription<Duration>? _mkPositionSub;
  vv.VideoController? _nativeClock;
  bool _listenerUpdateQueued = false;

  @override
  void initState() {
    super.initState();
    ref.listenManual(
      playerControllerProvider.select(
        (state) => (state.useExoPlayer, state.canSeek),
      ),
      (_, _) => _queueListenerUpdate(),
    );
    ref.listenManual(
      playerControllerProvider.select((state) => state.activeEpisodeUrl),
      (previous, next) {
        if (previous != null && previous != next) _startEpisode();
      },
    );
    _queueListenerUpdate();
  }

  void _queueListenerUpdate() {
    if (_listenerUpdateQueued) return;
    _listenerUpdateQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _listenerUpdateQueued = false;
      _rebindPosition();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _unbindPosition() {
    _nativeClock?.position.removeListener(_onVvPositionChanged);
    _nativeClock = null;
    unawaited(_mkPositionSub?.cancel());
    _mkPositionSub = null;
  }

  void _rebindPosition() {
    _unbindPosition();
    _windowStart = double.infinity;
    _windowEnd = double.negativeInfinity;
    final state = ref.read(playerControllerProvider);
    if (!state.canSeek) {
      _announceSegment(null);
      return;
    }
    if (state.useExoPlayer) {
      final videoView = widget.videoViewController;
      if (videoView == null) {
        // The retiring MediaKit player's clock does not belong to this
        // source. Wait for the selected renderer instead of borrowing it.
        _announceSegment(null);
        return;
      }
      _nativeClock = videoView;
      videoView.position.addListener(_onVvPositionChanged);
    } else {
      final player = widget.player;
      if (player == null) {
        _announceSegment(null);
        return;
      }
      _mkPositionSub = player.stream.position.listen((position) {
        if (!_listenerUpdateQueued) {
          _onClockTick(position.inMilliseconds / 1000.0);
        }
      });
    }
    if (!_awaitingEpisodePosition) _checkCurrentPosition();
  }

  void _startEpisode() {
    _awaitingEpisodePosition = true;
    _skipDebounceTimer?.cancel();
    _lastSkipKey = null;
    _autoSkipped.clear();
    _windowStart = double.infinity;
    _windowEnd = double.negativeInfinity;
    _announceSegment(null);
  }

  @override
  void didUpdateWidget(SkipSegmentOverlay old) {
    super.didUpdateWidget(old);
    if (old.videoViewController != widget.videoViewController ||
        old.player != widget.player) {
      _queueListenerUpdate();
    }
    if (old.skipSegments != widget.skipSegments &&
        !_listenerUpdateQueued &&
        !_awaitingEpisodePosition) {
      _windowStart = double.infinity;
      _windowEnd = double.negativeInfinity;
      _checkCurrentPosition();
    }
  }

  @override
  void dispose() {
    _skipDebounceTimer?.cancel();
    if ((widget.focusNode ?? _ownedFocusNode)?.hasFocus == true) {
      widget.onFocusReturned?.call();
    }
    _ownedFocusNode?.dispose();
    _unbindPosition();
    super.dispose();
  }

  double? get _currentPositionSec {
    final native = _nativeClock;
    if (native != null) return native.position.value / 1000.0;
    final player = widget.player;
    if (_mkPositionSub == null || player == null) return null;
    return player.state.position.inMilliseconds / 1000.0;
  }

  void _checkCurrentPosition() {
    final position = _currentPositionSec;
    if (position != null) _checkPosition(position);
  }

  void _onVvPositionChanged() {
    if (_listenerUpdateQueued) return;
    final position = _currentPositionSec;
    if (position != null) _onClockTick(position);
  }

  void _onClockTick(double positionSec) {
    // Metadata may arrive while the backend still reports the previous
    // episode's cached position. Wait for the next event before entering
    // another episode's first segment.
    _awaitingEpisodePosition = false;
    _checkPosition(positionSec);
  }

  void _checkPosition(double positionSec) {
    if (positionSec >= _windowStart && positionSec < _windowEnd) return;

    var lower = double.negativeInfinity;
    var upper = double.infinity;
    SkipSegment? newSegment;
    for (final seg in widget.skipSegments) {
      final start = seg.startTime;
      final end = seg.endTime;
      if (start <= positionSec) {
        if (start > lower) lower = start;
      } else if (start < upper) {
        upper = start;
      }
      if (end <= positionSec) {
        if (end > lower) lower = end;
      } else if (end < upper) {
        upper = end;
      }
      if (newSegment == null && positionSec >= start && positionSec < end) {
        newSegment = seg;
      }
    }
    _windowStart = lower;
    _windowEnd = upper;

    if (!_announceSegment(newSegment) || newSegment == null) return;
    // Auto-skip acts once per segment. Seeking back into one must not
    // immediately yank the viewer forward again. Credits are a separate
    // preference because the action also raises the next-episode prompt.
    final settings = ref.read(playerSettingsProvider).asData?.value;
    final autoSkipAllowed = switch (newSegment.type) {
      SkipType.intro || SkipType.recap => settings?.autoSkipIntro ?? false,
      SkipType.outro => settings?.autoSkipCredits ?? false,
      _ => false,
    };
    if (newSegment.allowAutoSkip &&
        autoSkipAllowed &&
        _autoSkipped.add(_segmentKey(newSegment))) {
      _handleSkip(newSegment);
    }
  }

  bool _announceSegment(SkipSegment? segment) {
    if (identical(segment, _activeSegment)) return false;
    if (segment == null &&
        (widget.focusNode ?? _ownedFocusNode)?.hasFocus == true) {
      widget.onFocusReturned?.call();
    }
    setState(() {
      _activeSegment = segment;
      if (segment != null) _lastCueType = segment.type;
    });
    widget.onActiveSegmentChanged?.call(segment != null);
    return true;
  }

  void _handleSkip(SkipSegment segment) {
    final key = _segmentKey(segment);
    // Focus and assistive callbacks can outlive the clock until the next
    // frame. Don't dispatch a seek or advance episodes from that stale cue.
    if (!mounted ||
        _listenerUpdateQueued ||
        !identical(_activeSegment, segment) ||
        _lastSkipKey == key ||
        !ref.read(playerControllerProvider).canSeek) {
      return;
    }

    _lastSkipKey = key;
    final controller = ref.read(playerControllerProvider.notifier);
    unawaited(
      controller.seekTo(
        Duration(milliseconds: (segment.endTime * 1000).toInt()),
      ),
    );
    if (segment.type == SkipType.outro) controller.forceNextEpisodeOverlay();

    _skipDebounceTimer?.cancel();
    _skipDebounceTimer = Timer(const Duration(seconds: 2), () {
      _lastSkipKey = null;
    });
  }

  String _labelForType(SkipType type, AppLocalizations l10n) {
    return switch (type) {
      SkipType.intro => l10n.skipIntro,
      SkipType.outro => l10n.skipOutro,
      SkipType.recap => l10n.skipRecap,
      SkipType.unknown => l10n.skip,
    };
  }

  @override
  Widget build(BuildContext context) {
    if (widget.skipSegments.isEmpty) return const SizedBox.shrink();
    return _buildButton(_activeSegment);
  }

  Widget _buildButton(SkipSegment? activeSegment) {
    final size = MediaQuery.sizeOf(context);
    final isCompact = size.shortestSide < 600;

    // Use the same safe, settled width as the native target. Listening to
    // animated constraints here would rebuild the prompt on every resize.
    final headerWidth = widget.inEpisodeHeader
        ? context
                  .dependOnInheritedWidgetOfExactType<EpisodeArtworkViewport>()
                  ?.width ??
              size.width
        : null;
    final slot = widget.inEpisodeHeader || (widget.touchEpisode && isCompact)
        ? EpisodeCueSlot(
            size,
            MediaQuery.viewPaddingOf(context),
            headerWidth,
            EpisodeChromeMotion.maybeOf(context),
            preferInlineIntroPill: _lastCueType == SkipType.intro,
          )
        : null;
    final cue = AnimatedSwitcher(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 300),
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.centerRight,
        children: [
          // When a new action appears, release the previous widget before
          // attaching the same borrowed focus node. Only a disappearing
          // pill needs a visual tail, and it must not react to input.
          if (activeSegment == null)
            for (final fading in previous)
              IgnorePointer(
                child: ExcludeSemantics(child: ExcludeFocus(child: fading)),
              ),
          if (current != null) current,
        ],
      ),
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, animation) {
        return FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: Offset(slot != null ? .05 : .15, 0),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        );
      },
      // Only the real cue needs a transition. An empty widget here would
      // tick a second fade and slide on exit, then retain the idle layer.
      child: activeSegment != null
          ? KeyedSubtree(
              // Switch transitions only between action-present and empty.
              // Replacing an active section first unmounts its button.
              key: const ValueKey('skip_present'),
              child: SkipPill(
                key: ValueKey('skip_${activeSegment.type.name}'),
                label: _labelForType(
                  activeSegment.type,
                  AppLocalizations.of(context)!,
                ),
                focusNode: _focusNode,
                isTv: widget.isTv,
                isCompact: isCompact,
                controlsVisible: widget.controlsVisible,
                episodeSlot: slot,
                onPressed: () => _handleSkip(activeSegment),
              ),
            )
          : null,
    );
    // The level rail and swipe readout are transient overlays, not a second
    // set of buttons over the lower cue. Keep the same active cue mounted.
    final gestureOwnsPicture =
        slot != null &&
        size.width < size.height &&
        ref.watch(
          playerGestureHandlerProvider.select(
            (state) =>
                state.swipeSeekValue != null ||
                (state.showOSD && state.osdValue != null),
          ),
        );
    return PlayerPromptPlacement(
      isTv: widget.isTv,
      episodeSlot: slot,
      child: Visibility(
        visible: !gestureOwnsPicture,
        maintainState: true,
        maintainAnimation: true,
        child: cue,
      ),
    );
  }
}

/// The actual pill-shaped skip button. Public so the first-launch setup can
/// show the real one in its player preview.
class SkipPill extends StatelessWidget {
  final String label;
  final FocusNode focusNode;
  final bool isTv;
  final bool isCompact;
  final bool controlsVisible;
  final EpisodeCueSlot? episodeSlot;
  final VoidCallback onPressed;

  const SkipPill({
    super.key,
    required this.label,
    required this.focusNode,
    required this.isTv,
    required this.isCompact,
    required this.controlsVisible,
    this.episodeSlot,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final borderRadius = BorderRadius.circular(isCompact ? 8 : 10);
    final buttonHeight = isCompact ? 48.0 : 52.0;
    final focusMotion = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 150);

    final inEpisodeHeader = episodeSlot?.useHeaderStyle ?? false;
    final paintHeaderFocusRing = episodeSlot?.useHeaderFocusRing ?? false;
    final expandedWidth = episodeSlot?.expandedWidth;
    Widget content({required bool corner, required double ringInset}) {
      final narrow =
          expandedWidth != null &&
          expandedWidth < EpisodeCueSlot.iconAndLabelMinWidth;
      final text = Text(
        corner ? label.replaceFirst(' ', '\n') : label,
        semanticsLabel: corner ? label : null,
        textAlign: corner || narrow ? TextAlign.center : null,
        textDirection: Bidi.startsWithRtl(label)
            ? TextDirection.rtl
            : TextDirection.ltr,
        style: TextStyle(
          color: Colors.white,
          fontSize: isCompact ? 13 : 15,
          fontWeight: FontWeight.w800,
        ),
      );
      final Widget message;
      if (corner || inEpisodeHeader) {
        message = FittedBox(fit: BoxFit.scaleDown, child: text);
      } else if (expandedWidth case final width?) {
        // Wrap before shrinking. Deduct the ring, padding and (unless
        // narrow) the decorative icon from the available width.
        final available = width - (narrow ? 10 : 56);
        message = FittedBox(
          fit: BoxFit.scaleDown,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: math.max(104, available)),
            child: text,
          ),
        );
      } else {
        message = text;
      }
      return Padding(
        padding: inEpisodeHeader || narrow || corner
            ? EdgeInsets.symmetric(
                horizontal: corner || narrow ? 4 : 10,
                vertical: 4,
              )
            : EdgeInsets.symmetric(
                horizontal: (isCompact ? 14 : 18) + ringInset,
                vertical: 8,
              ),
        child: corner || narrow
            ? message
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.skip_next_rounded,
                    color: Colors.white,
                    size: 20,
                  ),
                  SizedBox(width: isCompact ? 6 : 8),
                  Flexible(child: message),
                ],
              ),
      );
    }

    return FocusTraversalGroup(
      child: Focus(
        focusNode: focusNode,
        autofocus: isTv && controlsVisible,
        canRequestFocus: controlsVisible,
        onKeyEvent: (_, event) => handlePlayerActivationKey(event, onPressed),
        child: Builder(
          builder: (context) {
            final isFocused = Focus.of(context).hasFocus;
            final border = Border.all(
              color: isFocused
                  ? Theme.of(context).colorScheme.primary
                  : Colors.white.withValues(alpha: 0.22),
              width: isFocused ? 2 : 1,
            );
            // Match the fullscreen edge-to-label spacing without letting
            // Ink's border padding consume the inline 48dp touch target.
            final ringInset = paintHeaderFocusRing && !inEpisodeHeader
                ? border.top.width
                : 0.0;
            return AnimatedScale(
              scale: isFocused ? 1.04 : 1.0,
              duration: focusMotion,
              curve: Curves.easeOut,
              child: AnimatedContainer(
                duration: focusMotion,
                // The header has exactly 48dp. Paint its focus ring over the
                // fill rather than consuming the button’s touch area.
                foregroundDecoration: paintHeaderFocusRing
                    ? BoxDecoration(borderRadius: borderRadius, border: border)
                    : null,
                decoration: BoxDecoration(
                  borderRadius: borderRadius,
                  // Keep focus paint inside the status-safe header.
                  boxShadow: isFocused && !paintHeaderFocusRing
                      ? [
                          BoxShadow(
                            color: Theme.of(context).colorScheme.primary
                                .withValues(alpha: 0.55),
                            blurRadius: 16,
                            spreadRadius: 1,
                          ),
                        ]
                      : null,
                ),
                child: Material(
                  color: Colors.transparent,
                  child: Ink(
                    decoration: BoxDecoration(
                      // Keep the small white label legible on a bright frame.
                      color: Colors.black.withValues(alpha: 0.60),
                      borderRadius: borderRadius,
                      border: paintHeaderFocusRing ? null : border,
                    ),
                    child: InkWell(
                      borderRadius: borderRadius,
                      // The outer focus node owns activation; InkWell
                      // still handles pointer and accessibility taps.
                      canRequestFocus: false,
                      onTap: onPressed,
                      focusColor: Theme.of(context).colorScheme.primary
                          .withValues(alpha: 0.24),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: buttonHeight,
                          minWidth: episodeSlot != null ? 48 : 0,
                        ),
                        child: episodeSlot?.useResponsiveLabel ?? false
                            ? LayoutBuilder(
                                builder: (context, bounds) => content(
                                  corner:
                                      bounds.maxWidth < 100 ||
                                      (episodeSlot?.useCorner ?? false),
                                  ringInset: ringInset,
                                ),
                              )
                            : content(
                                corner: episodeSlot?.useCorner ?? false,
                                ringInset: ringInset,
                              ),
                      ),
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
}
