import 'dart:math';

import 'package:animewitcher/features/manga/reader/manga_reader_stream_page_view.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('frozen stream pages preserve chapter seams and repeated ends', () {
    final random = Random(52317);
    for (final lengths in [
      <int>[],
      [0],
      [0, 0],
      [1],
      [0, 1, 0],
      [0, 3, 0, 0, 4, 0, 2, 0],
      [for (var index = 0; index < 96; index++) index % 17],
    ]) {
      final segments = [
        for (final length in lengths)
          List<Object>.unmodifiable(
            List<Object>.generate(length, (_) => Object()),
          ),
      ];
      var total = 0;
      final ends = [for (final segment in segments) total += segment.length];
      final flat = [for (final segment in segments) ...segment];
      final view = mangaReaderStreamPageView(
        List<List<Object>>.unmodifiable(segments),
        List<int>.unmodifiable(ends),
      );

      expect(view.length, flat.length);
      expect(view, orderedEquals(flat));
      final seams = [
        for (final end in ends)
          for (final page in [end - 1, end])
            if (page >= 0 && page < view.length) page,
      ];
      for (final index in [
        for (var index = flat.length - 1; index >= 0; index--) index,
        for (var pass = 0; pass < 10; pass++) ...seams,
        if (flat.isNotEmpty)
          for (var sample = 0; sample < 2048; sample++)
            random.nextInt(flat.length),
      ]) {
        expect(view[index], same(flat[index]));
      }

      expect(() => view[-1], throwsRangeError);
      expect(() => view[flat.length], throwsRangeError);
      expect(() => view[flat.length + 100], throwsRangeError);
      expect(() => view[0] = Object(), throwsUnsupportedError);
      expect(() => view.length = 5, throwsUnsupportedError);
    }
  });

  test('appending a chapter does not change held projection membership', () {
    final first = Object();
    final last = Object();
    final held = mangaReaderStreamPageView(
      List<List<Object>>.unmodifiable([
        List<Object>.unmodifiable([first]),
      ]),
      const [1],
    );
    final grown = mangaReaderStreamPageView(
      List<List<Object>>.unmodifiable([
        List<Object>.unmodifiable([first]),
        List<Object>.unmodifiable([last]),
      ]),
      const [1, 2],
    );
    expect(grown[1], same(last));
    expect(grown[0], same(first));
    expect(held[0], same(first));
    expect(() => held[1], throwsRangeError);
  });
}
