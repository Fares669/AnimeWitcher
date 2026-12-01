import 'dart:async';

import 'package:clock/clock.dart';

/// A trailing inactivity deadline that does not allocate a timer on every
/// pointer event. Only the single pending wakeup may move the actual timer.
class PlaybackChromeDeadline {
  PlaybackChromeDeadline(this._onExpired, this._delay);

  final void Function() _onExpired;
  final Duration _delay;
  final Stopwatch _clock = identical(clock, const Clock())
      ? Stopwatch()
      : clock.stopwatch();
  Timer? _timer;
  int _dueMicros = 0;

  void restart() {
    if (!_clock.isRunning) _clock.start();
    _dueMicros = _clock.elapsedMicroseconds + _delay.inMicroseconds;
    _timer ??= Timer(_delay, _wake);
  }

  void _wake() {
    final left = _dueMicros - _clock.elapsedMicroseconds;
    if (left > 0) {
      _timer = Timer(Duration(microseconds: left), _wake);
      return;
    }
    cancel();
    _onExpired();
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
    _clock
      ..stop()
      ..reset();
  }
}
