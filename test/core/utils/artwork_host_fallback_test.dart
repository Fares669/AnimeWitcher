import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() {
    malArtworkUnreachable.value = false;
    applyArtworkFallbackEnabled(false);
  });

  const mal = 'https://cdn.myanimelist.net/images/anime/1244/138851.jpg';
  const aniList =
      'https://s4.anilist.co/file/anilistcdn/media/anime/cover/large/bx21.jpg';

  test('a reachable CDN keeps the catalog order', () {
    expect(preferReachableArtwork(const [mal, aniList]), const [mal, aniList]);
  });

  test('a blocked CDN puts the AniList copy first without the setting', () {
    applyArtworkFallbackEnabled(false);
    malArtworkUnreachable.value = true;
    expect(preferReachableArtwork(const [mal, aniList]), const [aniList, mal]);
  });

  test('blocked candidates are stably partitioned without rewriting URLs', () {
    malArtworkUnreachable.value = true;
    const secondMal = 'https://cdn.myanimelist.net/images/anime/1/5.jpg';
    const backup = 'https://poster-fixture.invalid/anime/cover.png';
    // Preserve duplicates, same-group order and original URL text.
    final actual = preferReachableArtwork(const [
      mal,
      ' ',
      aniList,
      secondMal,
      backup,
      aniList,
      '',
    ]);
    expect(actual, const [aniList, backup, aniList, mal, secondMal]);
  });

  test('canonical artwork host fast path retains URI classifier semantics', () {
    expect(isMalArtworkUrl(mal), isTrue);
    expect(isMalArtworkUrl('https://CDN.MYANIMELIST.NET:443/art'), isTrue);
    expect(isMalArtworkUrl('//user@cdn.myanimelist.net/art'), isTrue);
    expect(
      isMalArtworkUrl('https://cdn.myanimelist.net/art/user@other.test'),
      isTrue,
    );
    expect(
      isMalArtworkUrl('https://cdn.myanimelist.net@other.test/art'),
      isFalse,
    );
    expect(
      isMalArtworkUrl('https://cdn.myanimelist.net.other.test/art'),
      isFalse,
    );
    expect(isMalArtworkUrl('https://other.test/?ref=$mal'), isFalse);
    expect(isMalArtworkUrl(aniList), isFalse);
  });

  test('turning the lookup setting off does not forget the block', () {
    malArtworkUnreachable.value = true;
    applyArtworkFallbackEnabled(false);
    expect(malArtworkUnreachable.value, isTrue);
  });
}
