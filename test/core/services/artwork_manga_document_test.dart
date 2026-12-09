import 'dart:convert';

import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('uniform manga alias documents preserve exact requests and results', () async {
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
          handler.resolve(
            Response(
              requestOptions: options,
              data: <String, dynamic>{
                'data': <String, dynamic>{
                  for (final entry in variables.entries)
                    entry.key as String: {
                      'media': [
                        {
                          'coverImage': {
                            'extraLarge':
                                'https://fixture.invalid/${entry.value}.png',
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
    expect(requests, hasLength(6));
    expect(
      requests.map((b) => (b['variables'] as Map).length),
      List.filled(6, 10),
    );
    expect(requests.expand((b) => (b['variables'] as Map).values), expected);
    final docs = requests.map((b) => b['query'] as String).toList();
    expect(docs.take(3).toSet(), hasLength(1));
    expect(docs.skip(3).toSet(), hasLength(1));
    expect(docs[0], isNot(docs[3]));
    expect(docs[0], contains('idMal: \$m0, type: MANGA'));
    expect(docs[3], contains('search: \$m0, type: MANGA'));
    expect(
      results.map((r) => r.cover),
      expected.map((v) => 'https://fixture.invalid/$v.png'),
    );
    debugPrint(
      'ARTWORK_0073_WIRE_SHA ${sha256.convert(utf8.encode(jsonEncode(requests)))}',
    );
  });
}
