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

  test('healthy lazy artwork candidates preserve spelling and duplicates', () {
    final supplied = ['  ', '  $mal', aniList, '', aniList];
    final seen = <String>[];
    Iterable<String> track() sync* {
      for (final item in supplied) {
        seen.add(item);
        yield item;
      }
    }

    final result = preferReachableArtwork(track());
    expect(seen, supplied, reason: 'consume one pass in order');
    expect(result, ['  $mal', aniList, aniList]);
    result.add(mal);
    expect(result.last, mal, reason: 'the result was a growable list');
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

  test('AniList artwork keeps its authority despite the rest of the URL', () {
    const prefix = 'https://s4.anilist.co/file/';
    const suffixes = [
      'anilistcdn/media/anime/cover/large/bx21.jpg',
      'anilistcdn/media/manga/banner/abc.jpg?x=%E2%9C%93',
      'art.jpg?source=https://cdn.myanimelist.net/cover.jpg',
      'art.jpg#cdn.myanimelist.net',
      'art%zz?source=cdn.myanimelist.net',
      '../@cdn.myanimelist.net/art.jpg',
      '\\@cdn.myanimelist.net/art.jpg',
      '漫画/العربية/🖼.jpg',
    ];
    for (final suffix in suffixes) {
      final url = '$prefix$suffix';
      final host = Uri.tryParse(url)?.host.toLowerCase();
      expect(
        isMalArtworkUrl(url),
        host == null || host.isEmpty
            ? url.contains('myanimelist.net')
            : host.endsWith('myanimelist.net'),
        reason: url,
      );
    }
    expect(
      isMalArtworkUrl('https://s4.anilist.co@myanimelist.net/file/'),
      isTrue,
    );
    expect(
      isMalArtworkUrl('https://s4.anilist.co.myanimelist.net/file/'),
      isTrue,
    );
    expect(isMalArtworkUrl('https://s4.anilist.co:443/file/bx21.jpg'), isFalse);
  });

  test('turning the lookup setting off does not forget the block', () {
    malArtworkUnreachable.value = true;
    applyArtworkFallbackEnabled(false);
    expect(malArtworkUnreachable.value, isTrue);
  });
}
