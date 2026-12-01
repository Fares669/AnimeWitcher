import 'package:animewitcher/features/player/data/playback_subtitle_format.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'subtitle format still follows the exact case-insensitive URL suffix',
    () {
      expect(
        externalSubtitleMimeType('https://video.test/Sub.VtT'),
        'text/vtt',
      );
      expect(externalSubtitleMimeType('.VTT'), 'text/vtt');
      expect(
        externalSubtitleMimeType('foo.vtt?key=fixture'),
        'application/x-subrip',
      );
      expect(externalSubtitleMimeType('foo.sRt'), 'application/x-subrip');
      expect(externalSubtitleMimeType(''), 'application/x-subrip');
    },
  );
}
