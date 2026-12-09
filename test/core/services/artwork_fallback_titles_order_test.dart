import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

void main() {
  test('each queued title keeps its alias and original spelling across batches', () async {
    final titles = List.generate(26, (i) => 'MIXED-case عنوان ${790711 + i}');
    final requested = <List<String>>[];
    final documents = <String>[];
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            expect(options.uri.host, 'graphql.anilist.co');
            final body = options.data as Map<String, dynamic>;
            documents.add(body['query'] as String);
            final vars = (body['variables'] as Map<String, dynamic>)
                .cast<String, String>();
            requested.add(vars.values.toList());
            expect(vars.keys, List.generate(vars.length, (i) => 't$i'));
            handler.resolve(
              Response<Map<String, dynamic>>(
                statusCode: 200,
                requestOptions: options,
                data: {
                  'data': {
                    for (final (i, alias) in vars.keys.indexed)
                      alias: {
                        'media': [
                          {
                            'coverImage': {
                              'large':
                                  'https://titles.test/${vars[alias]!.split(' ').last}/$i.jpg',
                            },
                          },
                        ],
                      },
                  },
                },
              ),
            );
          },
        ),
      );
    final service = ArtworkFallbackService(dio, MemoryStorageService());
    final calls = [
      for (final title in titles) service.posterForTitle(' $title '),
    ];
    final dup = service.posterForTitle(titles[7].toLowerCase());
    expect(dup, same(calls[7]));
    expect(await Future.wait(calls), [
      for (final (i, title) in titles.indexed)
        'https://titles.test/${title.split(' ').last}/${i % 10}.jpg',
    ]);
    expect(requested.map((b) => b.length), [10, 10, 6]);
    expect(requested.expand((rows) => rows).toList(), titles);
    const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0027_BASELINE');
    expect(documents[0], documents[1]);
    expect(identical(documents[0], documents[1]), !baseline);
    expect(documents[0], isNot(documents[2]));
  });
}
