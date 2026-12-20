import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'shimmer_placeholder.dart';

/// Loading silhouette shared by the stream source sheet and the in-player
/// quality menu. The real number of quality groups is unknown while fetching;
/// these groups are only visual placeholders, not available options.
class SourcePickerSkeletonGroup extends StatelessWidget {
  const SourcePickerSkeletonGroup({
    super.key,
    required this.index,
    this.compact = false,
    this.loadingLabel,
  });

  static const groupCount = 2;

  final int index;
  final bool compact;

  /// Only the first group announces the loading state.
  final String? loadingLabel;

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context);
    final shape = _SourcePickerSkeletonShape(
      rtl: Directionality.of(context) == TextDirection.rtl,
      compact: compact,
      headingTop: compact ? (index == 0 ? 2 : 12) : 18,
      headingLine: scale.scale(compact ? 15 : 16) * 1.25,
      rowHeight: math.max(compact ? 48 : 56, scale.scale(14) * 1.25 + 16),
    );
    final placeholder = ShimmerPlaceholder(
      width: double.infinity,
      height: shape.height,
      shapeBorder: shape,
    );
    final label = loadingLabel;
    return label == null
        ? ExcludeSemantics(child: placeholder)
        : Semantics(
            container: true,
            excludeSemantics: true,
            liveRegion: true,
            label: label,
            child: placeholder,
          );
  }
}

/// One bounded, motion-aware shimmer per group, not one per visual piece.
class _SourcePickerSkeletonShape extends ShapeBorder {
  const _SourcePickerSkeletonShape({
    required this.rtl,
    required this.compact,
    required this.headingTop,
    required this.headingLine,
    required this.rowHeight,
  });

  static const _nameWidths = [96.0, 120.0, 83.0, 106.0];
  final bool rtl;
  final bool compact;
  final double headingTop;
  final double headingLine;
  final double rowHeight;

  double get _headingHeight => headingTop + headingLine + (compact ? 4 : 6);
  double get height => _headingHeight + _nameWidths.length * rowHeight;

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    final path = Path();
    double x(double start, double width) =>
        rtl ? rect.right - start - width : rect.left + start;

    void bar(double start, double centerY, double width, double height) {
      final w = math.min(width, rect.width - start - (compact ? 6 : 20));
      if (w <= 0) return;
      path.addRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x(start, w), centerY - height / 2, w, height),
          Radius.circular(height / 2),
        ),
      );
    }

    bar(compact ? 0 : 20, rect.top + headingTop + headingLine / 2, 56, 13);
    final actionStart = compact ? 6.0 : 36.0;
    for (final (row, nameWidth) in _nameWidths.indexed) {
      final centerY = rect.top + _headingHeight + (row + 0.5) * rowHeight;
      if (rect.width >= actionStart + 24) {
        path.addOval(Rect.fromLTWH(x(actionStart, 24), centerY - 12, 24, 24));
      }
      bar(compact ? 34 : 92, centerY, nameWidth, 12);
    }
    return path;
  }

  @override
  bool operator ==(Object other) =>
      other is _SourcePickerSkeletonShape &&
      other.rtl == rtl &&
      other.compact == compact &&
      other.headingTop == headingTop &&
      other.headingLine == headingLine &&
      other.rowHeight == rowHeight;

  @override
  int get hashCode =>
      Object.hash(rtl, compact, headingTop, headingLine, rowHeight);

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      getOuterPath(rect, textDirection: textDirection);

  @override
  ShapeBorder scale(double t) => this;

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}
}
