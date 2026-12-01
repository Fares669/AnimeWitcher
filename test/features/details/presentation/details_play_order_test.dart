import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/details/presentation/details_play_order.dart';
import 'package:flutter_test/flutter_test.dart';

Episode episode(int number, {int season = 1, String? url}) => Episode(
  name: 'Episode $number',
  episode: number,
  season: season,
  url: url ?? '$season/$number',
);

void main() {
  test('uses the original list when playback order is already canonical', () {
    final episodes = [
      episode(1),
      episode(2),
      episode(1, season: 2),
      episode(3, season: 2),
    ];

    expect(
      detailsPlaybackOrder(
        episodes,
        (_) => throw StateError('Ordered episodes do not need tie-breaking'),
      ),
      same(episodes),
    );
  });

  test('sorts a copy for descending and tied catalogs', () {
    final season2 = episode(1, season: 2);
    final raw2 = episode(2);
    final raw1a = episode(1, url: 'z');
    final raw1b = episode(1, url: 'a');
    final episodes = [season2, raw2, raw1a, raw1b];

    final ordered = detailsPlaybackOrder(episodes, (episode) => episode.url);

    expect(ordered, orderedEquals([raw1b, raw1a, raw2, season2]));
    expect(episodes, orderedEquals([season2, raw2, raw1a, raw1b]));
  });

  test('only defaults to subtitles for a regular mixed-language catalog', () {
    final sub = Episode(
      name: 'Episode 1',
      url: 'sub',
      dubStatus: DubStatus.subbed,
    );
    final dub = Episode(
      name: 'Dubbed episode 1',
      url: 'dub',
      dubStatus: DubStatus.dubbed,
    );
    expect(detailsInitialDubStatus([sub]), DubStatus.none);
    expect(detailsInitialDubStatus([dub]), DubStatus.none);
    expect(detailsInitialDubStatus([dub, sub]), DubStatus.subbed);

    final standalone = [
      Episode(
        name: 'Alternative source',
        serverName: 'مدبلج',
        url: 'dub',
        dubStatus: DubStatus.dubbed,
      ),
      Episode(name: 'مترجم', url: 'sub', dubStatus: DubStatus.subbed),
    ];
    expect(detailsInitialDubStatus(standalone), DubStatus.none);
    expect(detailsInitialDubStatus([]), DubStatus.none);
  });

  test('deep links win and a fully watched catalog selects its last row', () {
    final episodes = [episode(1), episode(2), episode(3)];
    final visited = <Episode>[];
    bool watched(Episode episode) {
      visited.add(episode);
      return episode.episode == 1;
    }

    expect(
      detailsPlaybackTarget(
        episodes,
        linkedUrl: episodes.last.url,
        isWatched: watched,
      ),
      same(episodes.last),
    );
    expect(visited, isEmpty);
    expect(
      detailsPlaybackTarget(episodes, linkedUrl: 'missing', isWatched: watched),
      same(episodes[1]),
    );
    expect(visited, orderedEquals(episodes.take(2)));
    visited.clear();
    expect(
      detailsPlaybackTarget(
        episodes,
        linkedUrl: null,
        isWatched: (episode) {
          visited.add(episode);
          return true;
        },
      ),
      same(episodes.last),
    );
    expect(visited, orderedEquals(episodes));
  });
}
