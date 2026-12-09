import 'package:animewitcher/core/utils/episode_label.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('continue-watching title pair preserves number and source spelling', () {
    for (final (number, title, server, raw, expected) in const [
      (4, 'Something', '  الحلقة ٤  ', '04', ('  الحلقة ٤  ', 'Something')),
      (4, '   الجزء الأول  ', 'الجزء الأول', '04', ('الجزء الأول', '')),
      (13, 'حلقة ١٣ والأخيرة', null, '13', ('حلقة ١٣ والأخيرة', '')),
      (8, 'EP. 8 Final', null, null, ('EP. 8 Final', '')),
      (
        2,
        'The Affair (Last)',
        null,
        null,
        ('The Affair (Last)', 'The Affair (Last)'),
      ),
      (22, 'End of Winter', '', ' ۲۲٫۵ ', (' ۲۲٫۵ ', 'End of Winter')),
      (2, 'مترجم', null, null, ('مترجم', '')),
      (0, '  الحلقة الخاصة  ', '', null, ('  الحلقة الخاصة  ', '')),
      (null, 'الفيلم', ' مترجم ', null, (' مترجم ', 'الفيلم')),
      (9, '', null, null, ('حلقة 9', '')),
      (null, null, null, null, ('', '')),
    ]) {
      final label = continueWatchingLabels(
        episode: number,
        episodeTitle: title,
        episodeServerName: server,
        episodeServerNumber: raw,
      );
      expect((label.primary, label.secondary), expected);
    }
  });
}
