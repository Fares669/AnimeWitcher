import 'dart:collection';

import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

class _MeasuredRow extends MapBase<String, Object?> {
  _MeasuredRow(int malId)
    : _data = {
        'idMal': malId,
        'coverImage': {'extraLarge': '  https://cover.test/$malId.jpg  '},
        'bannerImage': '  https://banner.test/$malId.jpg  ',
      };

  final Map<String, Object?> _data;
  int coverReads = 0;
  int bannerReads = 0;

  @override
  Object? operator [](Object? key) {
    if (key == 'coverImage') coverReads++;
    if (key == 'bannerImage') bannerReads++;
    return _data[key];
  }

  @override
  void operator []=(String key, Object? value) => _data[key] = value;
  @override
  void clear() => _data.clear();
  @override
  Iterable<String> get keys => _data.keys;
  @override
  Object? remove(Object? key) => _data.remove(key);
}

void main() {
  for (final (label, needsCover, needsBanner) in [
    ('cover-only', true, false),
    ('banner-only', false, true),
    ('mixed', true, true),
  ]) {
    test('$label AniList batch only parses requested artwork kinds', () async {
      const baseline = bool.fromEnvironment('ARTWORK_MEASURE_BASELINE');
      final rows = <_MeasuredRow>[];
      var requests = 0;
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              requests++;
              expect(options.uri.host, 'graphql.anilist.co');
              final body = options.data as Map<String, dynamic>;
              final vars = body['variables'] as Map<String, dynamic>;
              final ids = vars['ids'] as List<int>;
              rows.addAll(ids.map(_MeasuredRow.new));
              handler.resolve(
                Response<Map<String, dynamic>>(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'data': {
                      'Page': {'media': rows},
                    },
                  },
                ),
              );
            },
          ),
        );
      final offset = switch (label) {
        'cover-only' => 736100,
        'banner-only' => 736300,
        _ => 736500,
      };
      final ids = List.generate(50, (i) => offset + i);
      final service = ArtworkFallbackService(dio, MemoryStorageService());
      final results = await Future.wait([
        if (needsCover)
          for (final id in ids) service.posterFor(id),
        if (needsBanner)
          for (final id in ids) service.bannerFor(id),
      ]);
      expect(requests, 1);
      expect(rows, hasLength(50));
      expect(results, [
        if (needsCover)
          for (final id in ids) 'https://cover.test/$id.jpg',
        if (needsBanner)
          for (final id in ids) 'https://banner.test/$id.jpg',
      ]);
      expect(
        rows.fold<int>(0, (n, v) => n + v.coverReads),
        baseline || needsCover ? 50 : 0,
      );
      expect(
        rows.fold<int>(0, (n, v) => n + v.bannerReads),
        baseline || needsBanner ? 50 : 0,
      );
    });
  }
}
