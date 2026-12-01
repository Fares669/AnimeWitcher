import 'package:animewitcher/features/player/data/playback_stream_format.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'native HLS probe classifier preserves case-fold and signed query markers',
    () {
      for (final prefix in [
        'https://video.test/',
        'https://video.test/${'A' * 261}',
        'https://video.test/${'Ω' * 261}',
      ]) {
        for (final marker in [
          '.M3u8',
          '/HlS/track',
          '?redirect=abc.M3U8.extra',
          '?path=a/HLS/b',
          '.m3u7',
          '/hlſ/',
          '/hlS',
          '?encoded=%2FHLS%2F',
        ]) {
          final url = '$prefix$marker';
          final lower = url.toLowerCase();
          expect(
            isPlaybackNativeHlsStreamUrl(url),
            lower.contains('.m3u8') || lower.contains('/hls/'),
            reason: marker,
          );
        }
      }
    },
  );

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
