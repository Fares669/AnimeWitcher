import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/details/presentation/details_episode_artwork.dart';
import 'package:flutter_test/flutter_test.dart';

final class _ArtworkUrlProbe extends Episode {
  _ArtworkUrlProbe(int n, this.onRead, {String? poster})
    : super(name: 'Episode $n', url: 'ep://$n', posterUrl: poster);
  final void Function() onRead;

  @override
  String get url {
    onRead();
    return super.url;
  }
}

void main() {
  test(
    'same still can gain a display title without rewriting catalog data',
    () {
      final current = Episode(
        name: 'العنوان الأصلي',
        serverName: 'حلقة 4',
        url: 'ep://4',
        episode: 4,
        season: 1,
        posterUrl: 'same-picture',
        dubStatus: DubStatus.subbed,
      );
      final enriched = current.copyWith(aniZipEnglishTitle: 'The Lantern');
      final projected = mergeDetailsEpisodeArtwork(
        [current],
        [enriched],
      )!.single;
      expect(projected.aniZipEnglishTitle, 'The Lantern');
      expect(projected.toJson(), current.toJson());
      expect(projected, current);
      expect(mergeDetailsEpisodeArtwork([projected], [enriched]), isNull);
      final wrongEdition = enriched.copyWith(dubStatus: DubStatus.dubbed);
      expect(mergeDetailsEpisodeArtwork([current], [wrongEdition]), isNull);
      final legacy = mergeDetailsEpisodeArtwork([projected], [current])!.single;
      expect(legacy.aniZipEnglishTitle, isNull);
      expect(legacy.name, current.name);
    },
  );

  test('late generic still retains only the latest verified match', () {
    final original = Episode(
      name: 'العنوان الأصلي',
      url: 'ep://4',
      season: 1,
      episode: 4,
      dubStatus: DubStatus.subbed,
      posterUrl: 'native-picture',
    );
    final artwork = original.copyWith(posterUrl: 'generic-picture');
    final latest = original.copyWith(aniZipEnglishTitle: 'The Lantern');
    final variant = artwork.copyWith(dubStatus: DubStatus.dubbed);
    final mixed = retainLatestAniZipEpisodeTitles([artwork, variant], [latest]);
    expect(mixed.first.aniZipEnglishTitle, 'The Lantern');
    expect(mixed.first.toJson(), artwork.toJson());
    expect(mixed.last, same(variant));
    final unchanged = [artwork];
    expect(
      retainLatestAniZipEpisodeTitles(unchanged, [latest, latest]),
      same(unchanged),
    );
    final cleared = retainLatestAniZipEpisodeTitles(mixed, [original]);
    expect(cleared.first.aniZipEnglishTitle, isNull);
  });

  test('provider metadata without any still never walks the catalog', () {
    var catalogReads = 0;
    var metadataReads = 0;
    final current = [
      for (var i = 0; i < 1600; i++)
        _ArtworkUrlProbe(i, () => catalogReads++, poster: 'original-$i'),
    ];
    final metadata = [
      for (var i = 0; i < 1600; i++)
        _ArtworkUrlProbe(
          i,
          () => metadataReads++,
          poster: i.isEven ? '  ' : null,
        ),
    ];
    expect(mergeDetailsEpisodeArtwork(current, metadata), isNull);
    print(
      'DETAILS0232 metadata reads=$metadataReads, catalog reads=$catalogReads',
    );
    const stock = bool.fromEnvironment('AW_CYCLE0232_STOCK');
    expect(metadataReads, stock ? 3200 : 1600);
    expect(catalogReads, stock ? 1600 : 0);

    final variants = <Episode>[current.first, current[1], current[1]];
    final mixed = [
      for (var n = 0; n < 36; n++)
        Episode(name: 'No matching still', url: 'ep://other-$n'),
      Episode(name: 'Older still', url: 'ep://0', posterUrl: 'old'),
      Episode(name: 'Blank latest', url: 'ep://0'),
      Episode(name: 'Current still', url: 'ep://1', posterUrl: ' new '),
      Episode(name: 'Empty key', url: '', posterUrl: 'ignore'),
    ];
    final merged = mergeDetailsEpisodeArtwork(variants, mixed)!;
    expect(merged.first, same(variants.first));
    expect(merged[1].posterUrl, 'new');
    expect(merged[2].posterUrl, 'new');
    expect(merged[1].name, variants[1].name);
    expect(merged[2].name, variants[2].name);
  });

  test(
    'only copies the rows changed by canonical provider episode artwork',
    () {
      final first = Episode(
        name: 'Provider title',
        url: 'ep://1',
        episode: 1,
        season: 1,
        posterUrl: 'original-1',
        serverName: 'حلقة 1',
        dubStatus: DubStatus.subbed,
      );
      final second = Episode(
        name: 'Second',
        url: 'ep://2',
        episode: 2,
        season: 1,
        posterUrl: 'original-2',
      );
      final episodes = [first, second];
      final metadata = [
        Episode(name: 'Bad title', url: first.url, posterUrl: 'replacement-1'),
        Episode(
          name: 'Ignored metadata title',
          url: first.url,
          episode: 71,
          season: 8,
          posterUrl: '  replacement-2  ',
        ),
        second.copyWith(posterUrl: '   '),
        Episode(name: 'Not in series', url: 'ep://3', posterUrl: 'other'),
      ];

      final merged = mergeDetailsEpisodeArtwork(episodes, metadata)!;
      expect(merged, hasLength(2));
      expect(merged.first, isNot(same(first)));
      expect(merged.first.posterUrl, 'replacement-2');
      expect(merged.first.url, first.url);
      expect(merged.first.name, first.name);
      expect(merged.first.serverName, first.serverName);
      expect(merged.first.episode, first.episode);
      expect(merged.first.season, first.season);
      expect(merged.first.dubStatus, first.dubStatus);
      expect(merged.last, same(second));
      expect(episodes.first.posterUrl, 'original-1');
    },
  );

  test('identical artwork and last blank duplicate do not produce a list', () {
    final episode = Episode(
      name: 'Episode',
      url: 'ep://1',
      posterUrl: 'poster',
    );
    expect(mergeDetailsEpisodeArtwork([episode], [episode]), isNull);
    expect(
      mergeDetailsEpisodeArtwork(
        [episode],
        [
          episode.copyWith(posterUrl: 'discarded'),
          episode.copyWith(posterUrl: ''),
        ],
      ),
      isNull,
    );
  });
}
