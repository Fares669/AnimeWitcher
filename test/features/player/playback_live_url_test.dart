import 'package:animewitcher/features/player/data/playback_live_url.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'classifies existing protocol and path rules without stale source results',
    () {
      final classify = PlaybackLiveUrl();
      const cases = <String, bool>{
        '': false,
        'https://video.test/streams/master.M3U8': false,
        'https://video.test/movies/episode.mp4': false,
        'https://video.test/LIVE/fixture.m3u8': true,
        'https://video.test/IPTV/fixture.m3u8': true,
        'RTMP://video.test': true,
        'RTSP://video.test': true,
        'MMS://video.test': true,
        'UDP://video.test': true,
        'RTP://video.test': true,
        '/mnt/live/ep.mp4': false,
      };
      for (final (url, expected) in [
        ...cases.entries,
        ...cases.entries.toList().reversed,
      ].map((e) => (e.key, e.value))) {
        expect(classify.isLive(url), expected);
        expect(classify.isLive(url), expected);
      }
      classify.clear();
      expect(classify.isLive('https://video.test/movies/episode.mp4'), isFalse);
    },
  );
}
