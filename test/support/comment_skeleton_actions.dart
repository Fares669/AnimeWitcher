import 'package:animewitcher/shared/widgets/shimmer_placeholder.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The shared action contour must be two same-size count/icon pairs in RTL.
List<Rect> expectCircularSkeletonActionPairs(
  WidgetTester tester,
  Finder mask, {
  int pairs = 2,
}) {
  final bounds = tester.getRect(mask);
  final path = tester
      .widget<ShimmerPlaceholder>(mask)
      .shapeBorder
      .getOuterPath(bounds, textDirection: TextDirection.rtl);
  final contours = path
      .computeMetrics()
      .map((metric) => metric.extractPath(0, metric.length).getBounds())
      .toList();
  final actions = contours.sublist(contours.length - 2 * pairs)
    ..sort((first, second) => first.left.compareTo(second.left));
  final scale = actions[1].width / 15;
  expect(scale, inInclusiveRange(.1, 1.01));
  for (final (index, action) in actions.indexed) {
    expect(action.width, closeTo((index.isEven ? 8 : 15) * scale, .1));
    expect(action.height, closeTo(action.width, .1));
    expect(action.center.dy, closeTo(actions.first.center.dy, .1));
    expect(bounds.inflate(.01).contains(action.topLeft), isTrue);
    expect(bounds.inflate(.01).contains(action.bottomRight), isTrue);
    expect(path.contains(action.center), isTrue);
    expect(
      path.contains(
        action.topLeft + Offset(action.width * .1, action.height * .1),
      ),
      isFalse,
    );
    if (index > 0) {
      final gap = action.left - actions[index - 1].right;
      expect(gap, closeTo((index.isEven ? 14 : 4) * scale, .1));
    }
  }
  return actions;
}
