import 'package:animewitcher/features/player/data/mpv_playback_headers.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('keeps header order, names, values and the final CRLF', () {
    expect(encodeMpvPlaybackHeaders({}), '');
    expect(encodeMpvPlaybackHeaders({'empty': ''}), 'empty: \r\n');
    expect(
      encodeMpvPlaybackHeaders({
        'cookie': 'name=value=; name=2',
        'user-agent': 'وكيل تجريبي',
        'referer': 'https://video.test/path?example=1,2',
      }),
      'cookie: name=value=; name=2\r\n'
      'user-agent: وكيل تجريبي\r\n'
      'referer: https://video.test/path?example=1,2\r\n',
    );
  });
}
