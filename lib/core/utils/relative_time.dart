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

  if (elapsed.inMinutes < 1) return 'Just now';
  if (elapsed.inHours < 1) return ago(elapsed.inMinutes, 'minute');
  if (elapsed.inDays < 1) return ago(elapsed.inHours, 'hour');
  if (elapsed.inDays < 30) return ago(elapsed.inDays, 'day');
  final local = date.toLocal();
  const months = <String>[
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${months[local.month - 1]} ${local.day}, ${local.year}';
}

/// Arabic relative time matching AnimeWitcher's catalog cards
/// (`منذ ساعتين`, `منذ 12 ساعة`).
String formatArabicRelativeTime(DateTime? date, {DateTime? now}) {
  if (date == null) return '';
  final elapsed = (now ?? DateTime.now()).difference(date);
  final safe = elapsed.isNegative ? Duration.zero : elapsed;

  if (safe.inMinutes < 1) return 'الآن';
  if (safe.inHours < 1) {
    return _arabicUnits(safe.inMinutes, 'دقيقة', 'دقيقتين', 'دقائق');
  }
  if (safe.inDays < 1) {
    return _arabicUnits(safe.inHours, 'ساعة', 'ساعتين', 'ساعات');
  }
  if (safe.inDays >= 30) {
    final local = date.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(local.day)}/${two(local.month)}/${local.year}';
  }
  return _arabicUnits(safe.inDays, 'يوم', 'يومين', 'أيام');
}

String _arabicUnits(int count, String singular, String dual, String plural) {
  if (count == 1) return 'منذ $singular';
  if (count == 2) return 'منذ $dual';
  if (count >= 3 && count <= 10) return 'منذ $count $plural';
  return 'منذ $count $singular';
}
