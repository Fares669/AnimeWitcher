import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/player/data/playback_subtitle_format.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('deduplication keeps the first subtitle per exact URL', () {
    final first = SubtitleFile(url: 'one.vtt', label: 'Arabic', lang: 'ar');
    final duplicate = SubtitleFile(url: first.url, label: 'Other');
    final second = SubtitleFile(url: 'One.vtt', label: 'Different URL');
    final subtitles = [first];
    final snapshot = deduplicateExternalSubtitles(subtitles);
    subtitles.clear();
    expect(snapshot, [first]);
    expect(
      deduplicateExternalSubtitles(null),
      same(deduplicateExternalSubtitles([])),
    );
    expect(deduplicateExternalSubtitles([first, duplicate, second]), [
      first,
      second,
    ]);
  });

  test(
    'subtitle format follows the case-insensitive path suffix',
    () {
      expect(
        externalSubtitleMimeType('https://video.test/Sub.VtT'),
        'text/vtt',
      );
      expect(externalSubtitleMimeType('.VTT'), 'text/vtt');
      expect(
        externalSubtitleMimeType('foo.vtt?key=fixture'),
        'text/vtt',
      );
      expect(externalSubtitleMimeType('foo.sRt'), 'application/x-subrip');
      expect(externalSubtitleMimeType(''), 'application/x-subrip');
    },
  );
}
