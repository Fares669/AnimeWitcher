import 'dart:convert';

import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('numeric manga run uses one bounded Page; uniform title aliases remain unchanged', () async {
    final requests = <Map<String, dynamic>>[];
    final manager = Dio();
    addTearDown(manager.close);
    manager.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          expect(options.uri.host, 'graphql.anilist.co');
          final body = Map<String, dynamic>.from(options.data as Map);
          requests.add(body);
          final variables = body['variables'] as Map;
          final ids = variables['ids'];
          handler.resolve(
            Response(
              requestOptions: options,
              data: <String, dynamic>{
                'data': ids is List<int>
                    ? <String, dynamic>{
                        'Page': {
                          'pageInfo': {'hasNextPage': false},
                          'media': [
                            for (final id in ids.reversed)
                              {
                                'idMal': id,
                                'coverImage': {'extraLarge': 'https://fixture.invalid/$id.png'},
                              },
                          ],
                        },
                      }
                    : <String, dynamic>{
                        for (final entry in variables.entries)
                          entry.key as String: {
                            'media': [
                              {'coverImage': {'extraLarge': 'https://fixture.invalid/${entry.value}.png'}},
                            ],
                          },
                      },
              },
            ),
          );
        },
      ),
    );
    final service = ArtworkFallbackService(manager, StorageService());
    final expected = <Object>[
      for (var i = 0; i < 30; i++) 99230000 + i,
      for (var i = 0; i < 30; i++) 'عنوان فريد $i',
    ];
    debugPrint('ARTWORK_0073_DOCUMENT_BEGIN');
    final results = await Future.wait([
      for (final value in expected)
        if (value is int)
          service.mangaArtwork(malId: value)
        else
          service.mangaArtwork(title: ' $value '),
    ]);
    debugPrint('ARTWORK_0073_DOCUMENT_END');
    expect(requests, hasLength(4));
    expect((requests.first['variables'] as Map)['ids'], expected.take(30).toList());
    expect(requests.skip(1).map((b) => (b['variables'] as Map).length), List.filled(3, 10));
    expect(requests.skip(1).expand((b) => (b['variables'] as Map).values), expected.skip(30));
    final docs = requests.map((b) => b['query'] as String).toList();
    expect(docs.skip(1).toSet(), hasLength(1));
    expect(docs[0], contains(r'idMal_in: $ids, type: MANGA'));
    expect(docs[0], contains('perPage: 50'));
    expect(docs[0], contains('pageInfo { hasNextPage }'));
    expect(docs[1], contains(r'search: $m0, type: MANGA'));
    expect(
      results.map((r) => r.cover),
      expected.map((v) => 'https://fixture.invalid/$v.png'),
    );
    debugPrint(
      'ARTWORK_0073_WIRE_SHA ${sha256.convert(utf8.encode(jsonEncode(requests)))}',
    );
  });
}
