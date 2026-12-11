import 'dart:math' as math;

import 'package:flutter/material.dart';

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
  });

  final Widget child;
  final bool isTv;
  final PromptVerticalAlignment alignment;

  @override
  Widget build(BuildContext context) {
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
