import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/details/presentation/details_episode_artwork.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
