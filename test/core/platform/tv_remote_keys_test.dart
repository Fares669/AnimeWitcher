import 'package:animewitcher/core/platform/tv_remote_keys.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _indexed = bool.fromEnvironment('AW_TV_REMOTE_INDEXED', defaultValue: true);

// The original ordered classifier is retained here as an executable parity
// oracle for every known key and each raw-label precedence case. Public
// predicates still define the same standalone logical actions.
TvRemoteAction? _legacyClassify(LogicalKeyboardKey key, {String? keyLabel}) {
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

class _KeyReads {
  int labels = 0;
  int equalities = 0;
  int hashes = 0;
}

// Keep Flutter's key equality/hash/labels exactly. Count the real classifier's
// operations for unmapped keys without timing, replacing or tracing its body.
class _CountedKey extends LogicalKeyboardKey {
  const _CountedKey(super.keyId, this.reads);
  final _KeyReads reads;

  @override
  String get keyLabel {
    reads.labels++;
    return super.keyLabel;
  }

  @override
  bool operator ==(Object other) {
    reads.equalities++;
    return super == other;
  }

  @override
  int get hashCode {
    reads.hashes++;
    return super.hashCode;
  }
}

typedef _Classifier = TvRemoteAction? Function(
  LogicalKeyboardKey key, {
  String? keyLabel,
});

_KeyReads _repeatReads(_Classifier classify, {required bool explicitLabel}) {
  final reads = _KeyReads();
  final arrows = [
    (LogicalKeyboardKey.arrowLeft, PhysicalKeyboardKey.arrowLeft),
    (LogicalKeyboardKey.arrowRight, PhysicalKeyboardKey.arrowRight),
    (LogicalKeyboardKey.arrowUp, PhysicalKeyboardKey.arrowUp),
    (LogicalKeyboardKey.arrowDown, PhysicalKeyboardKey.arrowDown),
  ];
  for (var i = 0; i < 120; i++) {
    final (logical, physical) = arrows[i % arrows.length];
    final event = KeyRepeatEvent(
      physicalKey: physical,
      logicalKey: _CountedKey(logical.keyId, reads),
      timeStamp: Duration(milliseconds: i * 40),
    );
    // This is the same explicit raw-label path used by the player/root TV
    // handlers; a null override also exercises classifier-owned fallback.
    final label = explicitLabel
        ? event.character?.isNotEmpty == true
              ? event.character
              : event.logicalKey.keyLabel
        : null;
    expect(classify(event.logicalKey, keyLabel: label), isNull);
  }
  return reads;
}

void main() {
  test('indexed classifier matches ordered legacy keys and raw-label priority', () {
    const labels = <String?>[
      null,
      '',
      ' ',
      'Return',
      ' XF86Back ',
      '  xf86return ',
      'GoBack',
      'BROWSERBACK',
      'XF86Exit',
      ' exit ',
      'Arrow Left',
      'Media Play Pause',
      'أ',
    ];
    var compared = 0;
    for (final key in [
      ...LogicalKeyboardKey.knownLogicalKeys,
      const LogicalKeyboardKey(0x00100009998),
      const LogicalKeyboardKey(0x00100009999),
    ]) {
      for (final label in labels) {
        final expected = _legacyClassify(key, keyLabel: label);
        final actual = classifyTvRemoteKey(key, keyLabel: label);
        if (actual != expected) {
          fail('Key $key, raw label $label: expected $expected, got $actual');
        }
        compared++;
      }
    }
    expect(compared, greaterThan(3000));
    // These collisions are particularly important to the native TV Exit and
    // Back handlers: logical Back beats a raw Exit, raw Back beats typed Exit.
    expect(classifyTvRemoteKey(LogicalKeyboardKey.escape, keyLabel: 'XF86Exit'),
        TvRemoteAction.back);
    expect(classifyTvRemoteKey(LogicalKeyboardKey.exit, keyLabel: 'XF86Back'),
        TvRemoteAction.back);
    expect(classifyTvRemoteKey(LogicalKeyboardKey.enter, keyLabel: 'XF86Exit'),
        TvRemoteAction.exit);
    print('TV_REMOTE_PARITY cases=$compared');
  });

  test('directional repeat events avoid duplicate label reads and linear probes', () {
    final legacyFallback = _repeatReads(_legacyClassify, explicitLabel: false);
    final candidateFallback = _repeatReads(classifyTvRemoteKey, explicitLabel: false);
    final legacyExplicit = _repeatReads(_legacyClassify, explicitLabel: true);
    final candidateExplicit = _repeatReads(classifyTvRemoteKey, explicitLabel: true);
    expect(legacyFallback.labels, 240);
    expect(legacyExplicit.labels, 120);
    expect(legacyFallback.equalities, 24 * 120);
    expect(legacyExplicit.equalities, 24 * 120);
    expect(candidateFallback.labels, _indexed ? 120 : 240);
    expect(candidateExplicit.labels, 120);
    if (_indexed) {
      // The four logical Back/Exit comparisons remain. A static typed map
      // may have hash collisions; count the actual equality probes, not an
      // asserted complexity or a CPU time estimate.
      expect(candidateFallback.equalities, lessThanOrEqualTo(6 * 120));
      expect(candidateExplicit.equalities, lessThanOrEqualTo(6 * 120));
      expect(candidateFallback.hashes, greaterThanOrEqualTo(120));
      expect(candidateExplicit.hashes, greaterThanOrEqualTo(120));
    } else {
      expect(candidateFallback.equalities, legacyFallback.equalities);
      expect(candidateExplicit.equalities, legacyExplicit.equalities);
      expect(candidateFallback.hashes, 0);
      expect(candidateExplicit.hashes, 0);
    }
    print('TV_REMOTE_REPEAT events=120 fallback_labels=${candidateFallback.labels} '
        'fallback_eq=${candidateFallback.equalities} fallback_hash=${candidateFallback.hashes} '
        'explicit_labels=${candidateExplicit.labels} explicit_eq=${candidateExplicit.equalities} '
        'explicit_hash=${candidateExplicit.hashes}');
  });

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
