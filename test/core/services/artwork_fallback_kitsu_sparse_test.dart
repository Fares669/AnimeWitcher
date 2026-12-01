import 'dart:convert';

import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

void main() {
  test(
    'Kitsu art keeps both image fields without unused catalogue metadata',
    () async {
      const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0045_BASELINE');
      const id = 217938014;
      const cover = 'https://picture.fixture.invalid/poster-large';
      const wide = 'https://picture.fixture.invalid/cover-original';
      final broader = <String, Object>{
        'posterImage': {'large': cover, 'original': 'unused-original'},
        'coverImage': {'original': wide, 'large': 'unused-wide'},
        'titles': {'en': 'A fixture anime', 'en_jp': 'Fixture no Anime'},
        'synopsis': List.filled(
          30,
          'This synopsis is not read for artwork.',
        ).join(' '),
        'description': List.filled(
          25,
          'Full database metadata is unrelated.',
        ).join(' '),
        'ratingFrequencies': {for (var i = 2; i < 20; i++) '$i': i * 713},
        'startDate': '2002-05-04',
        'endDate': '2003-05-28',
        'userCount': 238490,
      };
      Map<String, dynamic> document(Map<String, Object> attrs) => {
        'data': {'id': '2185', 'type': 'anime', 'attributes': attrs},
      };
      final sizes = <int>[];
      final calls = <String>[];
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final host = options.uri.host;
            calls.add(host);
            Map<String, dynamic> response;
            switch (host) {
              case 'graphql.anilist.co':
                response = {
                  'data': {
                    'Page': {'media': []},
                  },
                };
              case 'api.ani.zip':
                response = {
                  'mappings': {'kitsu_id': 2185},
                  'images': [],
                };
              case 'kitsu.app':
                final fields = options.uri.queryParameters['fields[anime]'];
                expect(fields, baseline ? isNull : 'posterImage,coverImage');
                final needed = fields == null
                    ? broader
                    : {for (final key in fields.split(',')) key: broader[key]!};
                final encoded = jsonEncode(document(needed));
                sizes.add(utf8.encode(encoded).length);
                response = jsonDecode(encoded) as Map<String, dynamic>;
              default:
                throw StateError('Unexpected fixture request: ${options.uri}');
            }
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: response,
              ),
            );
          },
        ),
      );
      final service = ArtworkFallbackService(dio, MemoryStorageService());
      expect(
        await Future.wait([service.posterFor(id), service.bannerFor(id)]),
        [cover, wide],
      );
      final wanted = baseline
          ? broader
          : {
              'posterImage': broader['posterImage']!,
              'coverImage': broader['coverImage']!,
            };
      expect(sizes, [utf8.encode(jsonEncode(document(wanted))).length]);
      expect(calls, ['graphql.anilist.co', 'api.ani.zip', 'kitsu.app']);
      debugPrint('ARTWORK_0045_WIRE_FIXTURE_BYTES=${sizes.single}');
    },
  );
}
