import 'dart:collection';

import 'package:animewitcher/features/skip/data/native_episode_opening.dart';
import 'package:animewitcher/features/skip/data/skip_service.dart';
import 'package:flutter_test/flutter_test.dart';

class _CountedBoundaries extends ListBase<double> {
  _CountedBoundaries(this.source);

  final List<double> source;
  int reads = 0;

  @override
  int get length => source.length;

  @override
  set length(int value) => throw UnsupportedError('Chapter boundary snapshot');

  @override
  double operator [](int index) {
    reads++;
    return source[index];
  }

  @override
  void operator []=(int index, double value) =>
      throw UnsupportedError('Chapter boundary snapshot');
}

void main() {
  final op = SkipSegment(type: SkipType.intro, startTime: 31, endTime: 121);
  final ed = SkipSegment(type: SkipType.outro, startTime: 1350, endTime: 1420);

  test('a near match must not replace a working AniSkip automatic seek', () {
    final submitted = SkipSegment(
      type: SkipType.intro,
      startTime: 31.2,
      endTime: 121.3,
    );
    final fallback = [submitted, ed];
    expect(
      withNativeEpisodeOpening(
        intro: (start: 31, end: 121),
        fileDurationSec: 1440,
        fallback: fallback,
        freshOpenings: [submitted],
      ),
      same(fallback),
    );
  });

  test('duplicate start chapters search for a native end only once', () {
    final fallback = [ed];
    final boundaries = _CountedBoundaries([
      0,
      30.5,
      30.7,
      31,
      31.1,
      31.5,
      31.7,
      for (var i = 0; i < 17; i++) 45.0 + i * 10,
    ]);
    const intro = (start: 31, end: 121);
    expect(
      withNativeEpisodeOpening(
        intro: intro,
        fileDurationSec: 1440,
        fallback: fallback,
        chapterBoundaries: boundaries,
      ),
      same(fallback),
    );
    final reads = boundaries.reads;
    print('PLAYBACK0923_NATIVE_CHAPTER_READS $reads');

    final unsorted = _CountedBoundaries([121.8, double.nan, 0, 900, 31.1]);
    final matched = withNativeEpisodeOpening(
      intro: intro,
      fileDurationSec: 1440,
      fallback: fallback,
      chapterBoundaries: unsorted,
    );
    expect(matched.first.type, SkipType.intro);
    expect(matched.first.startTime, 31);
    expect(matched.first.endTime, 121);
    expect(matched.first.allowAutoSkip, isTrue);
    expect(matched.last, same(ed));
    expect(reads, boundaries.length);
  });

  test('unlabelled values are not guessed, even for plausible millisecond magnitudes', () {
    final fallback = [ed];
    for (final intro in [(start: 31, end: 121), (start: 31000, end: 121000)]) {
      expect(
        withNativeEpisodeOpening(
          intro: intro,
          fileDurationSec: 1440,
          fallback: fallback,
        ),
        same(fallback),
      );
    }
  });
  test('bare file chapter markers identify the native opening without any AniSkip submission', () {
    for (final intro in [(start: 31, end: 121), (start: 31000, end: 121000)]) {
      final result = withNativeEpisodeOpening(
        intro: intro,
        fileDurationSec: 1440,
        fallback: [ed],
        chapterBoundaries: [0, 31.3, 121.8, 900],
      );
      expect(result.first.type, SkipType.intro);
      expect(result.first.startTime, 31);
      expect(result.first.endTime, 121);
      expect(result.first.allowAutoSkip, isTrue);
      expect(result.last, same(ed));
    }
  });
  test('the native opening can coexist with AniSkip credits and recap; only one opening', () {
    final recap = SkipSegment(type: SkipType.recap, startTime: 0, endTime: 12);
    final fallback = [recap, op, ed];
    final result = withNativeEpisodeOpening(
      intro: (start: 31000, end: 121000),
      fileDurationSec: 1440,
      fallback: fallback,
      freshOpenings: [op, ed],
    );
    expect(result.map((s) => s.type), [
      SkipType.recap,
      SkipType.intro,
      SkipType.outro,
    ]);
    expect(result[1].allowAutoSkip, isTrue);
    expect(fallback, [
      recap,
      op,
      ed,
    ], reason: 'shared offline/MAL cache input remains untouched');
  });
  test('missing, unknown timebase, wrong cut, overlapping credits, invalid bounds all keep AniSkip', () {
    final fallback = [op, ed];
    for (final intro in [
      null,
      (start: 0, end: 90),
      (start: 31, end: 1501),
      (start: 1350, end: 1370),
      (start: -5, end: 90),
      (start: 121, end: 31),
    ]) {
      expect(
        withNativeEpisodeOpening(
          intro: intro,
          fileDurationSec: 1440,
          fallback: fallback,
          verifiedUnit: 'seconds',
        ),
        same(fallback),
      );
    }
    expect(
      withNativeEpisodeOpening(
        intro: (start: 31, end: 121),
        fileDurationSec: null,
        fallback: fallback,
        freshOpenings: [op],
      ),
      same(fallback),
    );
    expect(
      withNativeEpisodeOpening(
        intro: (start: 31, end: 121),
        fileDurationSec: 1440,
        fallback: fallback,
        verifiedUnit: 'unrecognised',
      ),
      same(fallback),
    );
    expect(
      withNativeEpisodeOpening(
        intro: (start: 31, end: 121),
        fileDurationSec: 1440,
        fallback: fallback,
      ),
      same(fallback),
      reason: 'a previously cached fallback is not independent file evidence',
    );
  });
  test('an explicitly verified unit alone enables a button, never an automatic seek', () {
    final fallback = [ed];
    final result = withNativeEpisodeOpening(
      intro: (start: 31000, end: 121000),
      fileDurationSec: 1440,
      fallback: fallback,
      verifiedUnit: 'milliseconds',
    );
    expect(result.first.endTime, 121);
    expect(result.first.allowAutoSkip, isFalse);
    expect(
      SkipSegment.merge([result], durationSec: 1440).first.allowAutoSkip,
      isFalse,
    );
    expect(SkipSegment.sanitize(result).first.allowAutoSkip, isFalse);
    expect(result.last, same(ed));
  });
}
