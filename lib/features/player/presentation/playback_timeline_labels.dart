/// Formats the raw duration. Callers choose whether to normalize its sign.
String formatPlayerDuration(Duration duration) {
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60);
  final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
  if (hours > 0) return '$hours:${minutes.toString().padLeft(2, '0')}:$seconds';
  return '$minutes:$seconds';
}

/// Formats the current label without recreating the unchanged full length
/// on every displayed second of playback.
class PlaybackTimelineLabels {
  PlaybackTimelineLabels(this.duration)
    : _fullLength = formatPlayerDuration(duration.abs());

  final Duration duration;
  final String _fullLength;

  String at(Duration position, {required bool showRemaining}) {
    final String shown;
    if (showRemaining) {
      final remaining = duration - position;
      final clamped = remaining.isNegative ? Duration.zero : remaining;
      shown = '-${formatPlayerDuration(clamped)}';
    } else {
      shown = formatPlayerDuration(position.abs());
    }
    return '$shown / $_fullLength';
  }
}


/// The displayed second for fine-grained clock samples. Remaining time needs
/// only scalar microseconds until a visible second changes.
int playbackDisplayedSecond(
  Duration duration,
  Duration position, {
  required bool showRemaining,
}) {
  if (!showRemaining) return position.inSeconds.abs();
  final remaining = duration.inMicroseconds - position.inMicroseconds;
  return remaining <= 0 ? 0 : remaining ~/ Duration.microsecondsPerSecond;
}
