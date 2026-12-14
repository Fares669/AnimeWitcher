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
    this.episodeHeaderWidth,
  });

  final Widget child;
  final bool isTv;
  final PromptVerticalAlignment alignment;

  /// The final inline video width, already inset by the episode stage.
  final double? episodeHeaderWidth;
  static const cornerBreakpoint = 360.0;

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.viewPaddingOf(context);
    final compact = MediaQuery.sizeOf(context).shortestSide < 600;
    final edge = isTv
        ? HotstarPlayerStyle.tvEdgeInset
        : HotstarPlayerStyle.edgeInset;
    if (episodeHeaderWidth case final width?) {
      // The inline 16:9 player leaves its header empty to the right of
      // Back. Below 360dp even the top of Play reaches into this row.
      final narrow = width < cornerBreakpoint;
      const afterBack =
          AppBackButton.artworkInset + AppBackButton.defaultSize + 12;
      // Play has an 86dp hit box; reserve a few more dp for focus scale.
      final left = narrow ? width / 2 + 46 : afterBack;
      return Positioned(
        top: padding.top + (narrow ? 1 : 4),
        height: 48,
        left: padding.left + left,
        // Leave headroom for the entrance slide and keyboard focus scale.
        right: padding.right + (narrow ? 10 : width * .07),
        child: Align(alignment: Alignment.centerRight, child: child),
      );
    }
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
