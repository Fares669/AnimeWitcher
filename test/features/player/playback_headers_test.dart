import 'package:animewitcher/core/network/http_defaults.dart';
import 'package:animewitcher/features/player/data/playback_headers.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'copies source maps and preserves the exact original user-agent case',
    () {
      for (final name in ['User-Agent', 'user-agent', 'uSER-aGENt']) {
        final supplied = {
          'Accept': 'video/*',
          name: '',
          'Referer': 'https://video.test/',
        };
        final copied = copyPlaybackHeaders(supplied);
        expect(copied.keys, supplied.keys);
        expect(copied, supplied);
        copied['Accept'] = 'text/plain';
        expect(supplied['Accept'], 'video/*');
      }
      expect(copyPlaybackHeaders(null), {
        'User-Agent': kDefaultBrowserUserAgent,
      });
      final other = {'Accept': 'video/*', 'X-User-Agent': 'Not an agent'};
      final copied = copyPlaybackHeaders(other);
      expect(copied.keys, ['Accept', 'X-User-Agent', 'User-Agent']);
      expect(copied['User-Agent'], kDefaultBrowserUserAgent);
    },
  );
}
