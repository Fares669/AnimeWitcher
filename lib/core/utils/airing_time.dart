const _lastAiringSecond = 253402300799;

/// The service and some cached providers use seconds and milliseconds,
/// respectively. Reject impossible times before multiplying.
DateTime? airingInstantFromUnixTime(int raw) {
  if (raw <= 0) return null;
  final seconds = raw >= 1000000000000 && raw < 10000000000000
      ? raw ~/ 1000
      : raw;
  if (seconds > _lastAiringSecond) return null;
  return DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true);
}

/// The wait in the largest whole unit, with Arabic singular, dual and plural.
String formatNextAiringWait(Duration remaining) {
  if (remaining <= Duration.zero) return 'الآن';
  if (remaining.inDays >= 1) {
    final days = remaining.inDays;
    return switch (days) {
      1 => 'يوم',
      2 => 'يومين',
      >= 3 && <= 10 => '$days أيام',
      _ => '$days يومًا',
    };
  }
  if (remaining.inHours >= 1) {
    final hours = remaining.inHours;
    return switch (hours) {
      1 => 'ساعة',
      2 => 'ساعتين',
      >= 3 && <= 10 => '$hours ساعات',
      _ => '$hours ساعة',
    };
  }
  final minutes = remaining.inMinutes;
  return switch (minutes) {
    0 => 'أقل من دقيقة',
    1 => 'دقيقة',
    2 => 'دقيقتين',
    >= 3 && <= 10 => '$minutes دقائق',
    _ => '$minutes دقيقة',
  };
}

String? formatAiringCountdown(Duration remaining) =>
    remaining > Duration.zero ? 'بعد ${formatNextAiringWait(remaining)}' : null;

/// Wake only when the displayed unit can change, or at expiry. This avoids
/// ticking once a second (or needing an animation on every poster).
Duration nextAiringLabelChange(Duration remaining) {
  if (remaining.inMinutes == 0) return remaining;
  final unit = remaining.inDays >= 1
      ? const Duration(days: 1)
      : remaining.inHours >= 1
      ? const Duration(hours: 1)
      : const Duration(minutes: 1);
  return Duration(
    microseconds: remaining.inMicroseconds % unit.inMicroseconds,
    milliseconds: 1,
  );
}
