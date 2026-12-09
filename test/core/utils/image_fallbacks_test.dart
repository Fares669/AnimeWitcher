import 'package:animewitcher/core/utils/image_fallbacks.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'preserves case-sensitive URL paths and trims only surrounding space',
    () {
      const url = 'https://s4.anilist.co/file/ÉCover.JPG?Signature=ABC';
      expect(AppImageFallbacks.poster(' $url '), url);
      expect(AppImageFallbacks.banner(bannerUrl: url, posterUrl: 'other'), url);
      expect(
        AppImageFallbacks.poster('HTTP://example.test/None'),
        'HTTP://example.test/None',
      );
      expect(
        AppImageFallbacks.poster('file:///Picture.PNG'),
        'file:///Picture.PNG',
      );
    },
  );

  test('keeps serialized placeholders out of the episode fallback chain', () {
    const poster = 'https://s4.anilist.co/AlbumCover.PNG';
    for (final missing in [
      null,
      ' ',
      'NULL',
      'Undefined',
      ' NoNe ',
      'N/A',
      'about:Blank',
    ]) {
      expect(AppImageFallbacks.optional(missing), isNull);
      expect(
        AppImageFallbacks.episode(
          episodeUrl: missing,
          bannerUrl: missing,
          posterUrl: poster,
        ),
        poster,
      );
    }
  });
}
