import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../shared/widgets/app_back_button.dart';
import 'episode_chrome_motion.dart';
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
  const EpisodeCueSlot(
    this.viewport,
    this.safe,
    this.headerWidth,
    this.motion, {
    this.preferInlineIntroPill = false,
  });
  final EpisodeChromeMotion? motion;
  final bool preferInlineIntroPill;
  static const _cueHeight = 48.0;
  static const iconAndLabelMinWidth = 140.0;
  final Size viewport;
  final EdgeInsets safe;
  final double? headerWidth;
  static const _cornerBreakpoint = 360.0;
  static const _afterBack =
      AppBackButton.artworkInset + AppBackButton.defaultSize + 12;
  bool get _landscape => viewport.width > viewport.height;
  bool get useResponsiveLabel => !_landscape;

  // The smallest portrait keeps its two-line inline button throughout
  // expansion. Even a 48dp cue reaches the top of Play in the first frame.
  bool get useCorner => headerWidth != null
      ? headerWidth! < _cornerBreakpoint
      : !_landscape && viewport.width < _cornerBreakpoint;
  bool get _useInlineIntroPill =>
      preferInlineIntroPill &&
      (headerWidth ?? 0) >= _cornerBreakpoint &&
      motion?.progress == null;
  bool get useHeaderFocusRing => headerWidth != null || useCorner;
  bool get useHeaderStyle => useHeaderFocusRing && !_useInlineIntroPill;
  double? get expandedWidth => useHeaderStyle ? null : _bounds(viewport).width;

  /// The boundary of the lower-right portrait strip, above the controls.
  /// During expansion the bottom bar shares a line with the utility buttons
  /// until the full chrome settles. Use the same safe-area interpolation as
  /// the bar while the actual picture constraint changes.
  Rect? _portraitBottomBounds(Size size) {
    if (_landscape) return null;
    final inline = headerWidth != null;
    final progress = motion?.progress;
    final t = progress == null
        ? (inline ? 0.0 : 1.0)
        : Curves.easeInOut.transform(progress.value);
    final bottomSafe = progress != null
        ? motion!.insets.bottom * t
        : inline
        ? 0.0
        : safe.bottom;
    // The inline strip contains a 60dp utility target + 4dp terminal padding.
    // The expanded slot also leaves space for the separate timeline and
    // both utility rows at narrow widths.
    const inlineFooter = 66.0;
    const expandedFooter = 180.0;
    final footer = inlineFooter + (expandedFooter - inlineFooter) * t;
    final bottom = size.height - bottomSafe - footer;
    final center = (size.height - (inline || progress != null ? 12 : 0)) / 2;
    final belowTransport = bottom - _cueHeight >= center + 34;
    // The touch transport reaches 147dp right of the center when inline,
    // or 157dp with full-sized Play. Let the cue sit alongside Forward
    // where it can't fit below; preserve a full 48dp target beside it.
    final right =
        size.width -
        (belowTransport
            ? math.max(12.0 + 8 * t, safe.right + 8)
            : math.max(8.0, safe.right + 8));
    final left = belowTransport
        ? math.max(safe.left + 12, size.width * .42)
        : size.width / 2 + (inline ? 148 : 158);
    if (bottom < _cueHeight || right - left < 48) return null;
    return Rect.fromLTRB(left, bottom - _cueHeight, right, bottom);
  }

  Rect _bounds(Size size) {
    final portraitBottom = _portraitBottomBounds(size);
    if (_useInlineIntroPill &&
        (portraitBottom?.width ?? 0) < iconAndLabelMinWidth) {
      // The short inline picture only has a narrow rail beside Forward.
      // Keep the full pill on the right, using the clear part of the header
      // if it can't fit above the bottom controls. Leave tight layouts and
      // moving chrome on their existing compact geometry.
      final left = safe.left + _afterBack;
      final right = size.width - math.max(12.0, safe.right + 8);
      final top = safe.top + 4;
      final transportTop = (size.height - 12) / 2 - 34;
      if (right - left >= iconAndLabelMinWidth &&
          top + _cueHeight <= transportTop) {
        return Rect.fromLTRB(left, top, right, top + _cueHeight);
      }
    }
    if (portraitBottom != null) return portraitBottom;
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
    final y = _portraitBottomBounds(size) != null
        ? slot.bottom - childSize.height
        : headerWidth != null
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
      oldDelegate.headerWidth != headerWidth ||
      oldDelegate.preferInlineIntroPill != preferInlineIntroPill ||
      oldDelegate.motion?.insets != motion?.insets ||
      oldDelegate.motion?.progress != motion?.progress;
}
