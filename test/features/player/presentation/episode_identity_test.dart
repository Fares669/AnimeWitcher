import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/player/presentation/episode_navigation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final old = Episode(
    name: 'Old season',
    url: 'shared',
    season: 1,
    episode: 4,
    dubStatus: DubStatus.subbed,
  );
  final near = old.copyWith(
    name: 'Recent',
    url: 'between',
    season: 2,
    episode: 3,
  );
  final active = old.copyWith(name: 'Current', season: 2);
  final filler = active.copyWith(
    name: 'Filler',
    url: 'extra',
    episode: 5,
    isFiller: true,
  );
  final story = active.copyWith(name: 'Story', url: 'next', episode: 6);
  final source = [old, near, active, filler, story];

  Episode? neighbor(List<Episode> rows, Episode episode, int offset) =>
      adjacentEpisode(
        episodes: rows,
        currentEpisode: episode,
        currentEpisodeUrl: episode.url,
        offset: offset,
      );
  test('P148 moving backward on a repeated season URL chooses the actual prior episode', () {
    expect(neighbor(source, active, -1), same(near));
  });
  test(
    'P149 two numbers sharing a URL in one season can advance independently',
    () {
      expect(
        neighbor(
          [old.copyWith(season: 2, episode: 2), near, active, filler, story],
          active,
          1,
        ),
        same(filler),
      );
    },
  );
  test(
    'P150 skip-filler cannot jump back to the row before the current season',
    () {
      expect(
        nextStoryEpisode(
          episodes: source,
          currentEpisode: active,
          currentEpisodeUrl: active.url,
        ),
        same(story),
      );
    },
  );
  test(
    'P151 a removed anchor with a stale matching link cannot start another row',
    () {
      expect(neighbor([old, near, story], active, 1), isNull);
    },
  );
  test('P152 reverse offsets skip another dub on a repeated link', () {
    expect(
      neighbor(
        [
          old,
          near.copyWith(dubStatus: DubStatus.dubbed),
          near,
          active.copyWith(dubStatus: DubStatus.dubbed),
          active,
        ],
        active,
        -2,
      ),
      same(old),
    );
  });
  test(
    'P153 a season finale on an earlier URL has no following chrome action',
    () {
      final buttons = episodeChromeNavigation(
        episodes: [old, near, active],
        currentEpisode: active,
        currentEpisodeUrl: active.url,
        includeFillerStory: true,
      );
      expect(buttons.next, isNull);
      expect(buttons.previous, same(near));
    },
  );
  test('P154 a freshly decoded active identity keeps the correct filler and story projection', () {
    final buttons = episodeChromeNavigation(
      episodes: source,
      currentEpisode: active.copyWith(name: 'Retitled'),
      currentEpisodeUrl: active.url,
      includeFillerStory: true,
    );
    expect(buttons.story, same(story));
    expect(buttons.next, same(filler));
  });
  test('P155 a blank provider placeholder is not a real neighboring-episode anchor', () {
    expect(
      episodeAtOffsetInVariant(
        [active.copyWith(url: ''), story],
        currentUrl: '',
        variant: DubStatus.subbed,
      ),
      isNull,
    );
  });
  test(
    'P156 an untagged current row cannot be confused with a tagged alias',
    () {
      final plain = active.copyWith(dubStatus: DubStatus.none);
      expect(neighbor([active, plain, story], plain, 1), same(story));
    },
  );
}
