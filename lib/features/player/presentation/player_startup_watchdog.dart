import 'dart:async';

import 'playback_recovery_policy.dart';

/// The startup deadline exists only until the first frame or route exit.
final class PlayerStartupWatchdog {
  PlayerStartupWatchdog({
    required void Function() Function(void Function()) listen,
    required bool Function() hasConfirmed,
    required void Function() onTimeout,
    Duration timeout = PlaybackRecoveryPolicy.startupResponseWindow,
  }) {
    _timer = Timer(timeout, () {
      final needsTimeout = !hasConfirmed();
      close();
      if (needsTimeout) onTimeout();
    });

    final stopListening = listen(() {
      if (hasConfirmed()) close();
    });
    if (_closed) {
      // Also handle a listener that reports progress while attaching.
      stopListening();
    } else {
      _stopListening = stopListening;
    }
  }

  Timer? _timer;
  void Function()? _stopListening;
  bool _closed = false;

  void close() {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    _timer = null;
    final stop = _stopListening;
    _stopListening = null;
    stop?.call();
  }
}
