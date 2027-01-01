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
  test('relative time equality buckets follow all displayed boundaries', () {
    final date = DateTime(2026, 1, 1, 12);
    Object? bucket(Duration age) => relativeTimeBucket(date, now: date.add(age));
    String label(Duration age, bool english) =>
        formatRelativeTime(date, english: english, now: date.add(age));
    expect(relativeTimeBucket(null, now: date), isNull);
    expect(bucket(const Duration(days: -2)), bucket(Duration.zero));
    expect(bucket(Duration.zero), bucket(const Duration(seconds: 59)));
    for (final (before, after, previousEnglish, nextEnglish, previousArabic, nextArabic) in [
      (const Duration(seconds: 59), const Duration(minutes: 1), 'Just now', '1 minute ago', 'الآن', 'منذ دقيقة'),
      (const Duration(minutes: 1, seconds: 59), const Duration(minutes: 2), '1 minute ago', '2 minutes ago', 'منذ دقيقة', 'منذ دقيقتين'),
      (const Duration(minutes: 59, seconds: 59), const Duration(hours: 1), '59 minutes ago', '1 hour ago', 'منذ 59 دقيقة', 'منذ ساعة'),
      (const Duration(hours: 1, minutes: 59, seconds: 59), const Duration(hours: 2), '1 hour ago', '2 hours ago', 'منذ ساعة', 'منذ ساعتين'),
      (const Duration(hours: 23, minutes: 59, seconds: 59), const Duration(days: 1), '23 hours ago', '1 day ago', 'منذ 23 ساعة', 'منذ يوم'),
      (const Duration(days: 1, hours: 23, minutes: 59, seconds: 59), const Duration(days: 2), '1 day ago', '2 days ago', 'منذ يوم', 'منذ يومين'),
      (const Duration(days: 29, hours: 23, minutes: 59, seconds: 59), const Duration(days: 30), '29 days ago', 'Jan 1, 2026', 'منذ 29 يوم', '01/01/2026'),
    ]) {
      expect(bucket(before), isNot(bucket(after)));
      expect(label(before, true), previousEnglish);
      expect(label(after, true), nextEnglish);
      expect(label(before, false), previousArabic);
      expect(label(after, false), nextArabic);
      expect(bucket(after), bucket(after + const Duration(seconds: 1)));
    }
    expect(bucket(const Duration(days: 30)), bucket(const Duration(days: 365)));
  });
}
