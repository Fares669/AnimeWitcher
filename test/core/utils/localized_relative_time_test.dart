import 'package:animewitcher/core/utils/relative_time.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('English post dates work without initializing locale data', () {
    final now = DateTime(2026, 12, 18, 12);
    String label(Duration ago, {bool english = true}) =>
        formatRelativeTime(now.subtract(ago), now: now, english: english);
    expect(formatRelativeTime(null, now: now, english: true), '');
    expect(label(const Duration(seconds: 59)), 'Just now');
    expect(label(const Duration(minutes: 1)), '1 minute ago');
    expect(label(const Duration(minutes: 2)), '2 minutes ago');
    expect(label(const Duration(hours: 1)), '1 hour ago');
    expect(label(const Duration(days: 2)), '2 days ago');
    expect(label(const Duration(days: 30)), 'Nov 18, 2026');
    expect(label(const Duration(days: 30), english: false), '18/11/2026');
  });
}
