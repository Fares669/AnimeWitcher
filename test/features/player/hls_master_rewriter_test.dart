import 'package:animewitcher/features/player/data/hls_master_rewriter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('ranks and rewrites all audio and variant slots in original order', () {
    const source =
        '#EXTM3U\r\n'
        ' #EXT-X-MEDIA:TYPE=AUDIO,LANGUAGE="ja",DEFAULT=YES,URI="ja.m3u8" \r\n'
        ' #EXT-X-STREAM-INF:BANDWIDTH=200000 \r\n'
        ' video/main.m3u8  \r\n'
        '#EXT-X-MEDIA:TYPE=SUBTITLES,URI="caption.m3u8"\r\n'
        '#EXT-X-MEDIA:TYPE=AUDIO,LANGUAGE="en",DEFAULT=NO,URI="../en.m3u8"\r\n';
    final calls = <String>[];
    final result = rewriteHlsMasterPlaylist(
      source,
      Uri.parse('https://video.test/path/main.m3u8?lang=eng'),
      (url) {
        calls.add(url);
        return 'proxy:${calls.length}';
      },
    );
    expect(result.audioTracks, 2);
    expect(calls, [
      'https://video.test/en.m3u8',
      'https://video.test/path/video/main.m3u8',
      'https://video.test/path/ja.m3u8',
    ]);
    expect(
      result.playlist,
      '#EXTM3U\r\n'
      '#EXT-X-MEDIA:TYPE=AUDIO,LANGUAGE="en",DEFAULT=YES,URI="proxy:1"\n'
      ' #EXT-X-STREAM-INF:BANDWIDTH=200000 \r\n'
      'proxy:2\n'
      '#EXT-X-MEDIA:TYPE=SUBTITLES,URI="caption.m3u8"\r\n'
      '#EXT-X-MEDIA:TYPE=AUDIO,LANGUAGE="ja",DEFAULT=NO,URI="proxy:3"\n',
    );
  });

  test('preserves empty and tag-only playlists without invoking the proxy', () {
    const input = '#EXTM3U\n#EXT-X-VERSION:4\n \n';
    expect(
      rewriteHlsMasterPlaylist(
        input,
        Uri.parse('https://video.test/master.m3u8'),
        (_) => throw StateError('unexpected proxy call'),
      ),
      (playlist: input, audioTracks: 0),
    );
  });
  test('cookie names preserve order, duplicate names and empty filtering', () {
    expect(
      hlsProxyCookieNames(
        ' first=one==; second=Two ; = ;first=dup;a; ; العربية=x',
      ),
      ['first', 'second', 'first', 'a', 'العربية'],
    );
    expect(hlsProxyCookieNames(''), isEmpty);
  });
}
