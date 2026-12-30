enum _RelativeTimeUnit { justNow, minute, hour, day, calendar }

_RelativeTimeUnit _relativeTimeUnit(Duration elapsed) {
  if (elapsed.inMinutes < 1) return _RelativeTimeUnit.justNow;
  if (elapsed.inHours < 1) return _RelativeTimeUnit.minute;
  if (elapsed.inDays < 1) return _RelativeTimeUnit.hour;
  if (elapsed.inDays < 30) return _RelativeTimeUnit.day;
  return _RelativeTimeUnit.calendar;
}

/// Locale-independent equality token for a rendered relative-date label.
/// Compare only while the UI language is unchanged. Dependency updates still
/// render translations normally. Uses the formatter's exact thresholds.
Object? relativeTimeBucket(DateTime? date, {DateTime? now}) {
  if (date == null) return null;
  final elapsed = (now ?? DateTime.now()).difference(date);
  final unit = _relativeTimeUnit(elapsed);
  if (unit == _RelativeTimeUnit.calendar) {
    final local = date.toLocal();
    return (unit, local.year, local.month, local.day);
  }
  return (unit, switch (unit) {
    _RelativeTimeUnit.minute => elapsed.inMinutes,
    _RelativeTimeUnit.hour => elapsed.inHours,
    _RelativeTimeUnit.day => elapsed.inDays,
    _ => 0,
  });
}

/// App-owned date labels use the selected UI language; the content stays
/// exactly as provided. Arabic keeps the original catalogue convention.
String formatRelativeTime(
  DateTime? date, {
  required bool english,
  DateTime? now,
}) {
  if (!english) return formatArabicRelativeTime(date, now: now);
  if (date == null) return '';
  final elapsed = (now ?? DateTime.now()).difference(date);

  String ago(int count, String unit) =>
      '$count $unit${count == 1 ? '' : 's'} ago';

  switch (_relativeTimeUnit(elapsed)) {
    case _RelativeTimeUnit.justNow:
      return 'Just now';
    case _RelativeTimeUnit.minute:
      return ago(elapsed.inMinutes, 'minute');
    case _RelativeTimeUnit.hour:
      return ago(elapsed.inHours, 'hour');
    case _RelativeTimeUnit.day:
      return ago(elapsed.inDays, 'day');
    case _RelativeTimeUnit.calendar:
      final local = date.toLocal();
      const months = <String>[
        'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
        'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
      ];
      return '${months[local.month - 1]} ${local.day}, ${local.year}';
  }
}

/// Arabic relative time matching AnimeWitcher's catalog cards
/// (`منذ ساعتين`, `منذ 12 ساعة`).
String formatArabicRelativeTime(DateTime? date, {DateTime? now}) {
  if (date == null) return '';
  final elapsed = (now ?? DateTime.now()).difference(date);
  final safe = elapsed.isNegative ? Duration.zero : elapsed;

  switch (_relativeTimeUnit(safe)) {
    case _RelativeTimeUnit.justNow:
      return 'الآن';
    case _RelativeTimeUnit.minute:
      return _arabicUnits(safe.inMinutes, 'دقيقة', 'دقيقتين', 'دقائق');
    case _RelativeTimeUnit.hour:
      return _arabicUnits(safe.inHours, 'ساعة', 'ساعتين', 'ساعات');
    case _RelativeTimeUnit.day:
      return _arabicUnits(safe.inDays, 'يوم', 'يومين', 'أيام');
    case _RelativeTimeUnit.calendar:
      final local = date.toLocal();
      String two(int value) => value.toString().padLeft(2, '0');
      return '${two(local.day)}/${two(local.month)}/${local.year}';
  }
}

String _arabicUnits(int count, String singular, String dual, String plural) {
  if (count == 1) return 'منذ $singular';
  if (count == 2) return 'منذ $dual';
  if (count >= 3 && count <= 10) return 'منذ $count $plural';
  return 'منذ $count $singular';
}
