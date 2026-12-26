import 'dart:math' as math;

// Use the same Flutter Material widgets as the player.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show Bidi;
import 'package:media_kit_video/media_kit_video.dart';

import '../../../settings/presentation/player_settings_provider.dart';
import '../player_controller.dart';
import 'hotstar_player_style.dart';

/// The MediaKit subtitle layer; the native video_view backend renders its own.
///
/// `video_player_tizen` has no native subtitle track API yet, so passing a
/// `null` [controller] renders an empty placeholder cleanly.
class PlayerSubtitleOverlay extends ConsumerWidget {
  const PlayerSubtitleOverlay({
    super.key,
    required this.controller,
    required this.controlsVisible,
  });

  final VideoController? controller;
  final ValueListenable<bool> controlsVisible;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final videoController = controller;
    if (videoController == null ||
        ref.watch(
          playerControllerProvider.select((state) => state.useExoPlayer),
        )) {
      return const SizedBox.shrink();
    }

    final style = ref.watch(
      playerSettingsProvider.select((snapshot) {
        final settings = snapshot.asData?.value;
        final size = settings?.subtitleSize ?? 22.0;
        final opacity = settings?.subtitleBackgroundOpacity ?? 0.0;
        return (
          size: size.isFinite && size >= 0 ? size : 22.0,
          color: settings?.subtitleColor ?? 0xFFFFFFFF,
          background: settings?.subtitleBackgroundColor ?? 0x00000000,
          opacity: opacity.isFinite
              ? opacity.clamp(0.0, 1.0).toDouble()
              : const PlayerSettings().subtitleBackgroundOpacity,
        );
      }),
    );

    return _SubtitlePlacement(
      controlsVisible: controlsVisible,
      child: _DirectedSubtitleView(
        // A wrapper can be recreated without replacing its media stream.
        // SubtitleView subscribes in initState; remount only for a new player.
        key: ObjectKey(videoController.player),
        controller: videoController,
        configuration: SubtitleViewConfiguration(
          style: TextStyle(
            fontSize: style.size,
            color: Color(style.color),
            backgroundColor: Color(style.background)
                .withValues(alpha: style.opacity),
            shadows: const [
              Shadow(offset: Offset(0, 1), blurRadius: 2, color: Colors.black),
            ],
          ),
          padding: EdgeInsets.zero,
        ),
      ),
    );
  }
}

/// The transport is deliberately LTR, but that is not the direction of
/// every cue. Reuse MediaKit's subtitle render and its existing subscription.
class _DirectedSubtitleView extends SubtitleView {
  const _DirectedSubtitleView({
    required super.controller,
    required super.configuration,
    super.key,
  });

  @override
  SubtitleViewState createState() => _DirectedSubtitleViewState();
}

class _DirectedSubtitleViewState extends SubtitleViewState {
  TextDirection _cueDirection(BuildContext context) {
    // MediaKit paints the cue in one Text. Choose its paragraph direction
    // from the first strong script, not blank lines, timing or the chrome.
    for (final line in subtitle) {
      if (Bidi.startsWithRtl(line)) return TextDirection.rtl;
      if (Bidi.startsWithLtr(line)) return TextDirection.ltr;
    }
    return Directionality.of(context);
  }

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: _cueDirection(context),
    child: super.build(context),
  );
}

/// Chrome visibility and vertical position move the existing subtitle view;
/// neither changes the caption or its style.
class _SubtitlePlacement extends ConsumerWidget {
  const _SubtitlePlacement({
    required this.controlsVisible,
    required this.child,
  });

  final ValueListenable<bool> controlsVisible;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final position = ref.watch(
      playerSettingsProvider.select(
        (snapshot) => snapshot.asData?.value.subtitlePosition ?? 100.0,
      ),
    );
    final safe = MediaQuery.viewPaddingOf(context);
    final boundedPosition = position.isFinite
        ? position.clamp(0.0, 100.0).toDouble()
        : 100.0;

    return ValueListenableBuilder<bool>(
      valueListenable: controlsVisible,
      child: child,
      builder: (context, visible, child) => Positioned.fill(
        // Caption pixels never own a video or transport gesture.
        child: IgnorePointer(
          child: ClipRect(
            child: CustomSingleChildLayout(
              delegate: _CaptionLayout(
                left: math.max(20.0, safe.left),
                top: safe.top,
                right: math.max(20.0, safe.right),
                baseBottom: math.max(
                  safe.bottom,
                  visible ? HotstarPlayerStyle.bottomChromeHeight : 20.0,
                ),
                position: boundedPosition,
              ),
              // MediaKit must first lay out its natural lines at their
              // original wrap width. Only scale a cue if it can't fit above
              // the controls; don't change the style or restart its stream.
              child: LayoutBuilder(
                builder: (context, bounds) => FittedBox(
                  fit: BoxFit.scaleDown,
                  child: SizedBox(width: bounds.maxWidth, child: child),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Keep natural caption height and the MediaKit view's existing text scaling.
/// Clamp placement after the wrapped lines have actually been measured,
/// using the player surface rather than a full-screen window estimate.
class _CaptionLayout extends SingleChildLayoutDelegate {
  const _CaptionLayout({
    required this.left,
    required this.top,
    required this.right,
    required this.baseBottom,
    required this.position,
  });

  final double left;
  final double top;
  final double right;
  final double baseBottom;
  final double position;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final width = math.max(0.0, constraints.maxWidth - left - right);
    final available = constraints.maxHeight - top - baseBottom;
    return BoxConstraints(
      minWidth: width,
      maxWidth: width,
      // In an ultra-short picture-in-picture surface the transport itself
      // is hidden. Retain the cue, rather than reducing it to zero height.
      maxHeight: available > 0
          ? available
          : math.max(0.0, constraints.maxHeight - top),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final offset = (100 - position) * (size.height * 0.008);
    return Offset(
      left,
      math.max(top, size.height - baseBottom - offset - childSize.height),
    );
  }

  @override
  bool shouldRelayout(_CaptionLayout oldDelegate) =>
      left != oldDelegate.left ||
      top != oldDelegate.top ||
      right != oldDelegate.right ||
      baseBottom != oldDelegate.baseBottom ||
      position != oldDelegate.position;
}
