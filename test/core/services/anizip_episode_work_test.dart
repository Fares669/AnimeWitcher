import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/anizip_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'an unchanged season-one list keeps the original episode objects',
    () async {
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      final service = AniZipService(dio: dio);
      final item = MultimediaItem(title: 'fixture', url: '', posterUrl: '');
      final original = List.generate(
        8,
        (i) => Episode(name: 'Episode $i', url: 'fixture:$i', season: 1),
      );
      expect(await service.enrichEpisodes(item, original), same(original));

      final unchanged = original.first;
      original[1] = original[1].copyWith(season: 2);
      final changed = await service.enrichEpisodes(item, original);
      expect(changed, isNot(same(original)));
      expect(changed!.first, same(unchanged));
      expect(changed[1].season, 1);
      expect(original[1].season, 2);
    },
  );
  test(
    'episode indexes keep the first duplicate and prefer an exact key',
    () async {
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'episodes': {
                    'first': {
                      'episodeNumber': 9,
                      'absoluteEpisodeNumber': 99,
                      'image': 'first',
                    },
                    'second': {
                      'episodeNumber': 9,
                      'absoluteEpisodeNumber': 99,
                      'image': 'second',
                    },
                    '10': {
                      'episodeNumber': 9,
                      'absoluteEpisodeNumber': 99,
                      'image': 'exact',
                    },
                  },
                },
              ),
            );
          },
        ),
      );
      final episodes = [
        for (final n in [9, 99, 10, 11])
          Episode(name: 'Episode $n', url: 'fixture:$n', season: 1, episode: n),
      ];
      final item = MultimediaItem(
        title: 'fixture',
        url: '',
        posterUrl: '',
        syncData: {'mal_id': '9'},
      );
      final result = await AniZipService(dio: dio)
          .enrichEpisodes(item, episodes);
      expect(result!.map((episode) => episode.posterUrl), [
        'first',
        'first',
        'exact',
        null,
      ]);
      expect(result.last, same(episodes.last));
    },
  );
  test(
    'already typed and loosely typed JSON episode objects read identically',
    () {
      final typed = <String, dynamic>{'seasonNumber': 3, 'episodeNumber': 17};
      final untyped = <Object?, Object?>{
        'seasonNumber': 3,
        'episodeNumber': 17,
      };
      for (final episode in [typed, untyped]) {
        final mapping = aniZipMappingFromJson({
          'episodes': {'1': episode},
          'mappings': {'thetvdb_id': 33},
        });
        expect(mapping?.seasonNumber, 3);
        expect(mapping?.episodeNumber, 17);
        expect(mapping?.tvdbMappingId, 33);
      }
    },
  );
}
