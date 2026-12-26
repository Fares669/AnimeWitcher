import 'package:flutter/services.dart';

/// Semantic remote-control actions shared across Samsung Tizen TV and Android
/// TV input handlers.
enum TvRemoteAction {
  back,
  exit,
  select,
  playPause,
  play,
  pause,
  stop,
  rewind,
  fastForward,
  nextTrack,
  previousTrack,
  colorRed,
  colorGreen,
  colorYellow,
  colorBlue,
}

const Set<String> _backKeyLabels = <String>{
  'xf86back',
  'xf86return',
  'goback',
  'browserback',
};

const Set<String> _exitKeyLabels = <String>{
  'xf86exit',
  'exit',
};

String _normalizedLabel(LogicalKeyboardKey key, String? keyLabel) {
  return (keyLabel ?? key.keyLabel).trim().toLowerCase();
}

/// Returns `true` for TV back/return keys (`escape`, `goBack`, `browserBack`,
/// or an explicit `XF86Back` / `XF86Return` key label).
///
/// Bare `'Return'` is intentionally excluded because desktop keyboards may use
/// that label for the Enter/confirm key rather than Samsung TV's Return button.
bool isBackKey(LogicalKeyboardKey key, {String? keyLabel}) {
  if (key == LogicalKeyboardKey.escape ||
      key == LogicalKeyboardKey.goBack ||
      key == LogicalKeyboardKey.browserBack) {
    return true;
  }
  return _backKeyLabels.contains(_normalizedLabel(key, keyLabel));
}

/// Returns `true` for TV exit keys (`exit` or an explicit `XF86Exit` key
/// label).
bool isExitKey(LogicalKeyboardKey key, {String? keyLabel}) {
  if (key == LogicalKeyboardKey.exit) {
    return true;
  }
  return _exitKeyLabels.contains(_normalizedLabel(key, keyLabel));
}

/// Returns `true` for TV confirm/select keys (`select`, `enter`,
/// `numpadEnter`, `gameButtonA`).
bool isSelectKey(LogicalKeyboardKey key) {
  return key == LogicalKeyboardKey.select ||
      key == LogicalKeyboardKey.enter ||
      key == LogicalKeyboardKey.numpadEnter ||
      key == LogicalKeyboardKey.gameButtonA;
}

bool isPlayPauseKey(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.mediaPlayPause;

bool isPlayKey(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.mediaPlay || key == LogicalKeyboardKey.play;

bool isPauseKey(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.mediaPause || key == LogicalKeyboardKey.pause;

bool isStopKey(LogicalKeyboardKey key) => key == LogicalKeyboardKey.mediaStop;

bool isRewindKey(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.mediaRewind ||
    key == LogicalKeyboardKey.mediaSkipBackward;

bool isFastForwardKey(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.mediaFastForward ||
    key == LogicalKeyboardKey.mediaSkipForward;

bool isNextTrackKey(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.mediaTrackNext;

bool isPreviousTrackKey(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.mediaTrackPrevious;

bool isColorRedKey(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.colorF0Red;

bool isColorGreenKey(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.colorF1Green;

bool isColorYellowKey(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.colorF2Yellow;

bool isColorBlueKey(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.colorF3Blue;

/// Classifies a [LogicalKeyboardKey] into a [TvRemoteAction], or `null` if the
/// key is not a mapped TV remote action.
///
/// Pass [keyLabel] when an embedder or platform channel provides a raw key
/// name (such as `'XF86Back'`, `'XF86Return'`, or `'XF86Exit'`) that is not
/// present in Flutter's built-in `LogicalKeyboardKey` label table.
TvRemoteAction? classifyTvRemoteKey(
  LogicalKeyboardKey key, {
  String? keyLabel,
}) {
  if (isBackKey(key, keyLabel: keyLabel)) return TvRemoteAction.back;
  if (isExitKey(key, keyLabel: keyLabel)) return TvRemoteAction.exit;
  if (isSelectKey(key)) return TvRemoteAction.select;
  if (isPlayPauseKey(key)) return TvRemoteAction.playPause;
  if (isPlayKey(key)) return TvRemoteAction.play;
  if (isPauseKey(key)) return TvRemoteAction.pause;
  if (isStopKey(key)) return TvRemoteAction.stop;
  if (isRewindKey(key)) return TvRemoteAction.rewind;
  if (isFastForwardKey(key)) return TvRemoteAction.fastForward;
  if (isNextTrackKey(key)) return TvRemoteAction.nextTrack;
  if (isPreviousTrackKey(key)) return TvRemoteAction.previousTrack;
  if (isColorRedKey(key)) return TvRemoteAction.colorRed;
  if (isColorGreenKey(key)) return TvRemoteAction.colorGreen;
  if (isColorYellowKey(key)) return TvRemoteAction.colorYellow;
  if (isColorBlueKey(key)) return TvRemoteAction.colorBlue;
  return null;
}
