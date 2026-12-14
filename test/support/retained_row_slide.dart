import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// Call once the reveal has painted its first visible frame.
Future<void> expectRetainedRowSlide(WidgetTester tester, Finder row) async {
  final surface = tester.renderObject(row);
  final start = tester.getTopLeft(row);
  final profile = debugOnProfilePaint;
  var repainted = false;
  debugOnProfilePaint = (node) {
    if (node == surface) repainted = true;
    profile?.call(node);
  };
  try {
    await tester.pump(const Duration(milliseconds: 16));
  } finally {
    debugOnProfilePaint = profile;
  }

  expect(tester.renderObject(row), same(surface));
  expect(tester.getTopLeft(row).dy, greaterThan(start.dy));
  expect(repainted, isFalse, reason: 'only the existing layer should move');
}

/// The header's ink and arrow move, but the surrounding page stays still.
Future<void> expectLocalTogglePaint(
  WidgetTester tester,
  Finder toggle,
  String title,
) async {
  final header = tester.renderObject(toggle);
  final labels = tester.renderObjectList(find.text(title)).toSet();
  expect(labels, isNotEmpty);
  final painted = <RenderObject>{};
  final profile = debugOnProfilePaint;
  debugOnProfilePaint = (node) {
    painted.add(node);
    profile?.call(node);
  };
  try {
    await tester.pump(const Duration(milliseconds: 16));
  } finally {
    debugOnProfilePaint = profile;
  }
  expect(painted, contains(header));
  expect(painted.intersection(labels), isEmpty);
}
