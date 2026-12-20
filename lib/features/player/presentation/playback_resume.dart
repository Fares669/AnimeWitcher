import 'dart:async';

/// Hold playback until a saved resume position has been seeked.
///
/// Opening the stream and then seeking a second later flashes the start of
/// the episode. Callers look up the saved position first, open paused, seek,
/// and only then reveal video / start playback.
class PlaybackResume {
  PlaybackResume._();

  /// Ignore tiny saved offsets so a 1-second tap does not hold startup.
  static const int minPositionMs = 2000;

  /// Consider the engine "at" the resume point once it is this close.
  /// HLS often lands on the nearest keyframe, so this is wider than a
  /// frame-accurate seek.
  static const int settleToleranceMs = 5000;

  /// How long to wait for the engine to report the seeked position.
  static const Duration seekSettleTimeout = Duration(seconds: 8);

  static bool shouldHoldUntilSeeked(int savedPositionMs) =>
      savedPositionMs >= minPositionMs;

  /// Open only while the route/source that requested the bookmark is active.
  /// Check after each async gap so Back or an episode switch cannot restart
  /// a source that is no longer active.
  static Future<bool> openWhenReady({
    required bool Function() isActive,
    required Future<int> Function() resolvePosition,
    required Future<void> Function(int positionMs) open,
  }) async {
    if (!isActive()) return false;
    final position = await resolvePosition();
    if (!isActive()) return false;
    await open(position);
    return isActive();
  }

  static bool isNear({
    required int currentMs,
    required int targetMs,
    int toleranceMs = settleToleranceMs,
  }) {
    return (currentMs - targetMs).abs() <= toleranceMs;
  }

  /// Checks whether the engine has reached the resume seek target.
  ///
  /// A renderer can report zero when opening media, before any playback.
  /// That reset does not count for a positive seek, even inside the tolerance.
  static bool confirmsResumePosition({
    required int currentMs,
    required int targetMs,
  }) =>
      (targetMs <= 0 || currentMs > 0) &&
      isNear(currentMs: currentMs, targetMs: targetMs);

  /// Keep the startup overlay up while a resume seek is still outstanding
  /// and the playhead is still at the beginning of the file.
  static bool canRevealVideo({
    required int? pendingResumeMs,
    required bool applyingResume,
    required int currentMs,
  }) {
    if (applyingResume) return false;
    if (pendingResumeMs != null && pendingResumeMs >= minPositionMs) {
      return confirmsResumePosition(
        currentMs: currentMs,
        targetMs: pendingResumeMs,
      );
    }
    return currentMs > 0;
  }
}

/// Wait for a useful duration without leaving a subscription behind when the
/// backend is silent. Zero/unknown events cannot extend the timeout.
Future<Duration> waitForKnownPlaybackDuration(
  Stream<Duration> durations,
  Duration timeout,
) => durations.where((value) => value != Duration.zero).timeout(timeout).first;

/// MediaKit reports positions as events. A seek landing between polls can
/// release the startup curtain immediately; snapshot polling still covers
/// backends that update their state without emitting a corresponding event.
Future<bool> waitForPlaybackSeekToSettle({
  required Stream<Duration> positions,
  required Duration Function() readPosition,
  required bool Function() isCurrent,
  required int targetMs,
  Duration timeout = PlaybackResume.seekSettleTimeout,
  Duration pollInterval = const Duration(milliseconds: 50),
}) async {
  bool near(Duration position) => PlaybackResume.confirmsResumePosition(
    currentMs: position.inMilliseconds,
    targetMs: targetMs,
  );
  if (!isCurrent()) return false;
  if (near(readPosition())) return true;

  final result = Completer<bool>();
  void finish(bool value) {
    if (!result.isCompleted) result.complete(value);
  }

  final subscription = positions.listen((sample) {
    if (!isCurrent()) {
      finish(false);
    } else if (near(sample) && near(readPosition())) {
      finish(true);
    }
  }, onError: (Object _, StackTrace _) {});
  final poll = Timer.periodic(pollInterval, (_) {
    if (!isCurrent()) {
      finish(false);
    } else if (near(readPosition())) {
      finish(true);
    }
  });
  final expiry = Timer(
    timeout,
    () => finish(isCurrent() && near(readPosition())),
  );
  try {
    return await result.future;
  } finally {
    poll.cancel();
    expiry.cancel();
    unawaited(subscription.cancel());
  }
}
