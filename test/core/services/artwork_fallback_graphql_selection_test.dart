import 'dart:convert';

import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

void main() {
  for (final (label, coverNeeded, bannerNeeded, first) in [
    ('cover-only', true, false, 903800),
    ('banner-only', false, true, 903850),
    ('mixed', true, true, 903900),
  ]) {
    test('$label requests only the necessary fields from AniList', () async {
      const baseline = bool.fromEnvironment('ARTWORK_MEASURE_BASELINE');
      final ids = List.generate(50, (i) => first + i);
      var requests = 0;
      var fixtureBytes = 0;
      Map<String, Object> row(
        int id, {
        required bool cover,
        required bool banner,
      }) => {
        'idMal': id,
        if (cover)
          'coverImage': {
            for (final size in ['extraLarge', 'large', 'medium'])
              size:
                  'https://s4.anilist.co/file/anilistcdn/media/anime/cover/$size/bx$id.jpg',
          },
        if (banner)
          'bannerImage':
              'https://s4.anilist.co/file/anilistcdn/media/anime/banner/$id.jpg',
      };
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              requests++;
              final data = options.data as Map<String, dynamic>;
              expect((data['variables'] as Map)['ids'], ids);
              final query = data['query'] as String;
              final cover = query.contains('coverImage');
              final banner = query.contains('bannerImage');
              expect(cover, baseline || coverNeeded);
              expect(banner, baseline || bannerNeeded);
              final body = <String, Object>{
                'data': {
                  'Page': {
                    'media': [
                      for (final id in ids)
                        row(id, cover: cover, banner: banner),
                    ],
                  },
                },
              };
              fixtureBytes = utf8.encode(jsonEncode(body)).length;
              handler.resolve(
                Response<Map<String, dynamic>>(
                  statusCode: 200,
                  requestOptions: options,
                  data: body,
                ),
              );
            },
          ),
        );
      final service = ArtworkFallbackService(dio, MemoryStorageService());
      final result = await Future.wait([
        if (coverNeeded)
          for (final id in ids) service.posterFor(id),
        if (bannerNeeded)
          for (final id in ids) service.bannerFor(id),
      ]);
      expect(requests, 1);
      expect(result, [
        if (coverNeeded)
          for (final id in ids)
            'https://s4.anilist.co/file/anilistcdn/media/anime/cover/extraLarge/bx$id.jpg',
        if (bannerNeeded)
          for (final id in ids)
            'https://s4.anilist.co/file/anilistcdn/media/anime/banner/$id.jpg',
      ]);
      debugPrint('ARTWORK_0007 $label jsonBytes=$fixtureBytes');
    });
  }
}
