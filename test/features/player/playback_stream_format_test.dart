import 'package:animewitcher/features/player/data/playback_stream_format.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('DASH recognition preserves provider path and query conventions', () {
    for (final prefix in [
      'https://video.test/',
      'https://video.test/${'A' * 261}',
    ]) {
      for (final marker in [
        '.MPD',
        '/DaSh/',
        '?FORMAT=mPd&foo=other',
        '?other=1&tyPe=MPD',
      ]) {
        expect(isPlaybackDashStreamUrl('$prefix$marker'), isTrue);
      }
      for (final nonDash in [
        '.mp4?k=4',
        '?format=mpv',
        '/daſh/',
        '/da\u0130h/',
      ]) {
        expect(isPlaybackDashStreamUrl('$prefix$nonDash'), isFalse);
      }
    }
  });
}
