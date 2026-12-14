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
