import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../shared/widgets/shimmer_placeholder.dart';
import '../../../details/presentation/widgets/episode_action_chip.dart';

/// Chapter rows have a book icon, a name and a small download action, not an
/// episode thumbnail. One themed shimmer paints all three placeholders.
class MangaChapterLoadingRow extends StatelessWidget {
  const MangaChapterLoadingRow({
    super.key,
    required this.index,
    required this.showDownload,
  });

  final int index;
  final bool showDownload;

  // Slightly different lines without reshuffling when search or theme changes.
  static const _titleWidths = [96.0, 68.0, 114.0, 76.0, 123.0, 87.0];

  @override
  Widget build(BuildContext context) {
    final title = Theme.of(context).textTheme.titleMedium;
    final nominalFontSize = title?.fontSize ?? 16;
    final fontSize = MediaQuery.textScalerOf(context).scale(nominalFontSize);
    final leadingSize = IconTheme.of(context).size ?? 24;
    final titleHeight = fontSize * (title?.height ?? 1.4);
    final actionHeight = showDownload ? EpisodeActionChip.defaultSize : 0.0;
    final height = math.max(titleHeight, math.max(actionHeight, leadingSize));

    return ExcludeSemantics(
      child: IgnorePointer(
        child: Padding(
          // Match the horizontal and vertical padding of the real chapter row.
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          child: SizedBox(
            width: double.infinity,
            height: height,
            child: ShimmerPlaceholder(
              shapeBorder: _ChapterLoadingShape(
                leadingSize: leadingSize,
                actionSize: actionHeight,
                barHeight: fontSize * .72,
                barWidth:
                    _titleWidths[index % _titleWidths.length] *
                    fontSize /
                    nominalFontSize,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ChapterLoadingShape extends ShapeBorder {
  const _ChapterLoadingShape({
    required this.leadingSize,
    required this.actionSize,
    required this.barHeight,
    required this.barWidth,
  });

  final double leadingSize;
  final double actionSize;
  final double barHeight;
  final double barWidth;

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    // The real chapter row keeps its book and title on the right, even when
    // the app's controls around it are in English.
    final path = Path();
    if (rect.isEmpty) return path;
    double x(double offset, double width) => rect.right - offset - width;
    void bar(double start, double width, double height, double radius) {
      if (width <= 0 || height <= 0) return;
      path.addRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            x(start, width),
            rect.center.dy - height / 2,
            width,
            height,
          ),
          Radius.circular(radius),
        ),
      );
    }

    final leading = math.min(leadingSize, rect.width);
    final bookWidth = math.min(20.0, leading);
    bar((leading - bookWidth) / 2, bookWidth, 16, 4);

    final nameStart = leading + 14;
    final action = math.min(actionSize, math.max(0.0, rect.width - nameStart));
    final nameWidth = rect.width - nameStart - (action > 0 ? action + 10 : 0);
    bar(nameStart, math.min(barWidth, nameWidth), barHeight, 4);

    final dot = math.min(15.0, action);
    if (dot > 0) {
      path.addOval(
        Rect.fromLTWH(
          x(rect.width - (action + dot) / 2, dot),
          rect.center.dy - dot / 2,
          dot,
          dot,
        ),
      );
    }
    return path;
  }

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      getOuterPath(rect, textDirection: textDirection);

  @override
  ShapeBorder scale(double t) => this;

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}

  @override
  bool operator ==(Object other) =>
      other is _ChapterLoadingShape &&
      leadingSize == other.leadingSize &&
      actionSize == other.actionSize &&
      barHeight == other.barHeight &&
      barWidth == other.barWidth;

  @override
  int get hashCode => Object.hash(leadingSize, actionSize, barHeight, barWidth);
}
