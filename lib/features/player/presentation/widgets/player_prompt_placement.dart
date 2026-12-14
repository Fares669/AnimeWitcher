import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../shared/widgets/app_back_button.dart';
import 'hotstar_player_style.dart';

/// Where the prompt should sit vertically.
enum PromptVerticalAlignment { bottom, center }

/// Anchors transient controls above the playback bar, but constrains them on
/// both sides of the actual player surface. Reporting padding is not enough on
/// a short landscape viewport: the card must be able to shrink and scroll.
class PlayerPromptPlacement extends StatelessWidget {
  const PlayerPromptPlacement({
    super.key,
    required this.child,
    this.isTv = false,
    this.alignment = PromptVerticalAlignment.bottom,
    this.episodeSlot,
  });

  final Widget child;
  final bool isTv;
  final PromptVerticalAlignment alignment;
  final EpisodeCueSlot? episodeSlot;

  @override
  Widget build(BuildContext context) {
    if (episodeSlot case final slot?) {
      return Positioned.fill(
        child: CustomSingleChildLayout(delegate: slot, child: child),
      );
    }
    final padding = MediaQuery.viewPaddingOf(context);
    final compact = MediaQuery.sizeOf(context).shortestSide < 600;
    final edge = isTv
        ? HotstarPlayerStyle.tvEdgeInset
        : HotstarPlayerStyle.edgeInset;
    final center = alignment == PromptVerticalAlignment.center;
    final bottom = center
        ? padding.bottom
        : padding.bottom +
              12 +
              (compact ? 60 : HotstarPlayerStyle.bottomChromeHeight);

    return Positioned(
      left: math.max(edge, padding.left),
      right: math.max(edge, padding.right),
      top: padding.top,
      bottom: bottom,
      // Align passes loose, bounded space and only participates in hit
      // testing where the prompt is actually painted.
      child: Align(
        alignment: center ? Alignment.centerRight : Alignment.bottomRight,
        child: child,
      ),
    );
  }
}

/// Position a handset skip cue in the live video frame. The frame can still
/// be growing when the chrome changes; a fixed top/bottom inset can squeeze
/// a live button to zero. Use layout, not a rebuild on each animation tick.
class EpisodeCueSlot extends SingleChildLayoutDelegate {
  const EpisodeCueSlot(this.viewport, this.safe, this.headerWidth);
  final Size viewport;
  final EdgeInsets safe;
  final double? headerWidth;
  static const _cornerBreakpoint = 360.0;
  static const _afterBack =
      AppBackButton.artworkInset + AppBackButton.defaultSize + 12;
  bool get _landscape => viewport.width > viewport.height;

  // The smallest portrait keeps its two-line inline button throughout
  // expansion. Even a 48dp cue reaches the top of Play in the first frame.
  bool get useCorner => headerWidth != null
      ? headerWidth! < _cornerBreakpoint
      : !_landscape && viewport.width < _cornerBreakpoint;
  bool get useHeaderStyle => headerWidth != null || useCorner;
  double? get expandedWidth => useHeaderStyle ? null : _bounds(viewport).width;

  Rect _bounds(Size size) {
    if (headerWidth case final width?) {
      // Preserve the inline header. On small 16:9 screens Play reaches
      // into the row; keep its 86dp target and a focus margin clear.
      final narrow = useCorner;
      final left = safe.left + (narrow ? width / 2 + 46 : _afterBack);
      final right = safe.right + (narrow ? 10 : width * .07);
      return Rect.fromLTWH(
        left,
        safe.top + (narrow ? 1 : 4),
        math.max(0.0, size.width - left - right),
        48,
      );
    }

    // Landscape's centered transport extends 157dp to the right:
    // half Play (53), a 28dp gap, then Forward (76). Allow focus scale.
    final left = _landscape
        ? size.width / 2 + 165
        : useCorner
        ? size.width / 2 + 57
        : safe.left + _afterBack;
    final space = size.width - left - safe.right;
    // A cue slides by 5% and grows 2% past either edge on focus.
    final right = math.max(
      useCorner ? 10.0 : HotstarPlayerStyle.edgeInset,
      safe.right + space * .07,
    );
    final width = math.max(0.0, size.width - left - right);
    if (!_landscape) {
      // Stay above the transport in portrait, even if controls wrap into
      // two rows below the seek bar.
      final height = math.max(50.0, size.height / 2 - 54);
      return Rect.fromLTWH(left, 1, width, height);
    }
    // Reserve the 60dp action row, 36dp seek target and 12dp clearance.
    final bottom = math.max(50.0, size.height - safe.bottom - 108);
    // The title and its episode label can reach 105dp with large text.
    // Yield that margin before ever shrinking an in-flight tap target.
    final top = math.min(safe.top + 110, bottom - 50);
    return Rect.fromLTRB(left, top, left + width, bottom);
  }

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(_bounds(constraints.biggest).size);

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final slot = _bounds(size);
    final y = headerWidth != null
        ? slot.center.dy - childSize.height / 2
        : _landscape
        ? slot.bottom - childSize.height
        : math.min(safe.top + 110, slot.bottom - childSize.height);
    return Offset(slot.right - childSize.width, y);
  }

  @override
  bool shouldRelayout(EpisodeCueSlot oldDelegate) =>
      oldDelegate.viewport != viewport ||
      oldDelegate.safe != safe ||
      oldDelegate.headerWidth != headerWidth;
}
