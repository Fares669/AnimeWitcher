import 'package:animewitcher/core/platform/tv_remote_keys.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('back and exit keys', () {
    test('maps standard back keys', () {
      for (final key in <LogicalKeyboardKey>[
        LogicalKeyboardKey.escape,
        LogicalKeyboardKey.goBack,
        LogicalKeyboardKey.browserBack,
      ]) {
        expect(isBackKey(key), isTrue);
        expect(classifyTvRemoteKey(key), TvRemoteAction.back);
      }
    });

    test('maps explicit Tizen back key labels without hijacking Enter', () {
      const unknownKey = LogicalKeyboardKey(0x00100009999);
      for (final label in <String>['XF86Back', '  xf86return ', 'GoBack', 'browserback']) {
        expect(isBackKey(unknownKey, keyLabel: label), isTrue);
        expect(
          classifyTvRemoteKey(unknownKey, keyLabel: label),
          TvRemoteAction.back,
        );
      }

      expect(isBackKey(unknownKey, keyLabel: 'Return'), isFalse);
      expect(isBackKey(LogicalKeyboardKey.enter), isFalse);
      expect(classifyTvRemoteKey(LogicalKeyboardKey.enter), TvRemoteAction.select);
    });

    test('maps exit key and XF86Exit label', () {
      const unknownKey = LogicalKeyboardKey(0x00100009998);
      expect(isExitKey(LogicalKeyboardKey.exit), isTrue);
      expect(classifyTvRemoteKey(LogicalKeyboardKey.exit), TvRemoteAction.exit);

      expect(isExitKey(unknownKey, keyLabel: 'XF86Exit'), isTrue);
      expect(isExitKey(unknownKey, keyLabel: ' exit '), isTrue);
      expect(
        classifyTvRemoteKey(unknownKey, keyLabel: 'XF86Exit'),
        TvRemoteAction.exit,
      );
      expect(isExitKey(LogicalKeyboardKey.escape), isFalse);
    });
  });

  group('select and media keys', () {
    test('maps select keys', () {
      for (final key in <LogicalKeyboardKey>[
        LogicalKeyboardKey.select,
        LogicalKeyboardKey.enter,
        LogicalKeyboardKey.numpadEnter,
        LogicalKeyboardKey.gameButtonA,
      ]) {
        expect(isSelectKey(key), isTrue);
        expect(classifyTvRemoteKey(key), TvRemoteAction.select);
      }
    });

    test('maps playback transport keys', () {
      expect(isPlayPauseKey(LogicalKeyboardKey.mediaPlayPause), isTrue);
      expect(
        classifyTvRemoteKey(LogicalKeyboardKey.mediaPlayPause),
        TvRemoteAction.playPause,
      );

      for (final key in <LogicalKeyboardKey>[
        LogicalKeyboardKey.mediaPlay,
        LogicalKeyboardKey.play,
      ]) {
        expect(isPlayKey(key), isTrue);
        expect(classifyTvRemoteKey(key), TvRemoteAction.play);
      }

      for (final key in <LogicalKeyboardKey>[
        LogicalKeyboardKey.mediaPause,
        LogicalKeyboardKey.pause,
      ]) {
        expect(isPauseKey(key), isTrue);
        expect(classifyTvRemoteKey(key), TvRemoteAction.pause);
      }

      expect(isStopKey(LogicalKeyboardKey.mediaStop), isTrue);
      expect(classifyTvRemoteKey(LogicalKeyboardKey.mediaStop), TvRemoteAction.stop);

      for (final key in <LogicalKeyboardKey>[
        LogicalKeyboardKey.mediaRewind,
        LogicalKeyboardKey.mediaSkipBackward,
      ]) {
        expect(isRewindKey(key), isTrue);
        expect(classifyTvRemoteKey(key), TvRemoteAction.rewind);
      }

      for (final key in <LogicalKeyboardKey>[
        LogicalKeyboardKey.mediaFastForward,
        LogicalKeyboardKey.mediaSkipForward,
      ]) {
        expect(isFastForwardKey(key), isTrue);
        expect(classifyTvRemoteKey(key), TvRemoteAction.fastForward);
      }

      expect(isNextTrackKey(LogicalKeyboardKey.mediaTrackNext), isTrue);
      expect(
        classifyTvRemoteKey(LogicalKeyboardKey.mediaTrackNext),
        TvRemoteAction.nextTrack,
      );

      expect(isPreviousTrackKey(LogicalKeyboardKey.mediaTrackPrevious), isTrue);
      expect(
        classifyTvRemoteKey(LogicalKeyboardKey.mediaTrackPrevious),
        TvRemoteAction.previousTrack,
      );
    });
  });

  group('color keys and unmapped keys', () {
    test('maps color function keys', () {
      expect(isColorRedKey(LogicalKeyboardKey.colorF0Red), isTrue);
      expect(
        classifyTvRemoteKey(LogicalKeyboardKey.colorF0Red),
        TvRemoteAction.colorRed,
      );

      expect(isColorGreenKey(LogicalKeyboardKey.colorF1Green), isTrue);
      expect(
        classifyTvRemoteKey(LogicalKeyboardKey.colorF1Green),
        TvRemoteAction.colorGreen,
      );

      expect(isColorYellowKey(LogicalKeyboardKey.colorF2Yellow), isTrue);
      expect(
        classifyTvRemoteKey(LogicalKeyboardKey.colorF2Yellow),
        TvRemoteAction.colorYellow,
      );

      expect(isColorBlueKey(LogicalKeyboardKey.colorF3Blue), isTrue);
      expect(
        classifyTvRemoteKey(LogicalKeyboardKey.colorF3Blue),
        TvRemoteAction.colorBlue,
      );
    });

    test('returns null and false for unrelated keys', () {
      for (final key in <LogicalKeyboardKey>[
        LogicalKeyboardKey.keyA,
        LogicalKeyboardKey.space,
        LogicalKeyboardKey.arrowUp,
        LogicalKeyboardKey.arrowDown,
        LogicalKeyboardKey.arrowLeft,
        LogicalKeyboardKey.arrowRight,
      ]) {
        expect(classifyTvRemoteKey(key), isNull);
        expect(isBackKey(key), isFalse);
        expect(isExitKey(key), isFalse);
        expect(isSelectKey(key), isFalse);
        expect(isPlayPauseKey(key), isFalse);
        expect(isPlayKey(key), isFalse);
        expect(isPauseKey(key), isFalse);
        expect(isStopKey(key), isFalse);
        expect(isRewindKey(key), isFalse);
        expect(isFastForwardKey(key), isFalse);
        expect(isNextTrackKey(key), isFalse);
        expect(isPreviousTrackKey(key), isFalse);
        expect(isColorRedKey(key), isFalse);
        expect(isColorGreenKey(key), isFalse);
        expect(isColorYellowKey(key), isFalse);
        expect(isColorBlueKey(key), isFalse);
      }
    });
  });
}
