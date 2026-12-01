import 'package:animewitcher/features/player/presentation/playback_timeline_labels.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('displayed second matches Duration boundaries, sign, and overrun', () {
    final durations = [
      for (final micros in [
        -1200001,
        -999999,
        -1,
        0,
        1,
        999999,
        1000000,
        1000001,
        3600000001,
      ])
        Duration(microseconds: micros),
    ];
    for (final duration in durations) {
      for (final position in durations) {
        for (final remaining in [true, false]) {
          final left = duration - position;
          final expected = remaining
              ? (left.isNegative ? 0 : left.inSeconds)
              : position.inSeconds.abs();
          expect(
            playbackDisplayedSecond(
              duration,
              position,
              showRemaining: remaining,
            ),
            expected,
          );
        }
      }
    }
  });
}
