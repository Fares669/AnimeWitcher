import 'dart:async';

import 'package:animewitcher/core/extensions/providers/animewitcher_episode_intro.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _wire(Object? start, Object? end) => {
  'mapValue': {
    'fields': {'1_start': start, '2_end': end},
  },
};

Map<String, dynamic> _integer(int value) => {'integerValue': '$value'};

Map<String, dynamic> _episode(String id, {Object? intro}) => {
  'name':
      'projects/test/databases/(default)/documents/anime_list/show/episodes/$id',
  'fields': {'episode_number': _integer(0), if (intro != null) 'intro': intro},
};

AnimeWitcherNativeProvider _provider(
  FutureOr<(int, Map<String, dynamic>)> Function(Uri uri) handle,
) {
  final dio = Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          final (status, data) = await handle(options.uri);
          handler.resolve(
            Response(requestOptions: options, statusCode: status, data: data),
          );
        },
      ),
    );
  return AnimeWitcherNativeProvider(dio, SettingsRepository(StorageService()));
}

void main() {
  test('matches the original typed Firestore contract, never coerces strings to zero', () {
    expect(readAnimeWitcherIntro(_wire(_integer(0), {'doubleValue': 91.9})), (
      start: 0,
      end: 91,
    ));
    for (final invalid in [
      null,
      _wire({'integerValue': 'invalid'}, _integer(90)),
      _wire({'stringValue': '0'}, _integer(90)),
      _wire(_integer(-1), _integer(90)),
      _wire(_integer(90), _integer(90)),
      _wire(_integer(91), _integer(90)),
      _wire({'doubleValue': double.nan}, _integer(90)),
      _wire(_integer(1), {'doubleValue': double.infinity}),
    ]) {
      expect(readAnimeWitcherIntro(invalid), isNull);
    }
  });

  test('full catalog already contains canonical intro and misses for same-number cuts', () async {
    final requests = <Uri>[];
    final fetched = Completer<void>();
    final source = _provider((uri) async {
      requests.add(uri);
      if (!uri.path.endsWith('/anime_list/show/episodes'))
        return (404, <String, dynamic>{});
      await fetched.future;
      return (
        200,
        {
          'documents': [
            _episode('sub', intro: _wire(_integer(12), _integer(101))),
            _episode('dub'),
          ],
        },
      );
    });
    final episodes = source.getEpisodes('show');
    final intro = source.getEpisodeIntro('show|sub');
    fetched.complete();
    expect((await episodes).map((e) => e.episode), [0, 0]);
    expect(await intro, (start: 12, end: 101));
    expect(await source.getEpisodeIntro('show|dub'), isNull);
    expect(
      requests,
      hasLength(1),
      reason: 'no N+1 on the detail page or during playback',
    );
  });

  test('cold playback reads the one exact document; permission failures leave the fallback', () async {
    final requests = <Uri>[];
    final source = _provider((uri) {
      requests.add(uri);
      if (uri.path.endsWith('/episodes/sub')) {
        return (
          200,
          _episode('sub', intro: _wire(_integer(12000), _integer(101000))),
        );
      }
      return (403, <String, dynamic>{});
    });
    expect(await source.getEpisodeIntro('show|sub'), (
      start: 12000,
      end: 101000,
    ));
    expect(await source.getEpisodeIntro('show|dub'), isNull);
    for (final input in [
      '',
      'show|',
      'https://example.test/file',
      'show|..',
      'show|a%2Fb',
    ]) {
      expect(await source.getEpisodeIntro(input), isNull);
    }
    expect(requests.map((r) => r.pathSegments.last), ['sub', 'dub']);
    expect(
      requests.every(
        (r) => r.host == 'firestore.googleapis.com' && r.query.isEmpty,
      ),
      isTrue,
    );
  });

  test('a summary entry never certifies that its canonical document lacks an intro', () async {
    final requests = <String>[];
    final source = _provider((uri) {
      final path = uri.path;
      requests.add(path);
      if (path.endsWith('/episodes')) return (200, {'documents': <Object?>[]});
      if (path.endsWith('/episodes_summery/summery')) {
        return (
          200,
          {
            'fields': {
              'episodes': {
                'arrayValue': {
                  'values': [
                    {
                      'mapValue': {
                        'fields': {
                          'doc_id': {'stringValue': 'sub'},
                        },
                      },
                    },
                  ],
                },
              },
            },
          },
        );
      }
      return (200, _episode('sub', intro: _wire(_integer(12), _integer(101))));
    });
    expect((await source.getEpisodes('show')).single.url, 'show|sub');
    expect(await source.getEpisodeIntro('show|sub'), (start: 12, end: 101));
    expect(requests.map((p) => p.split('/').last), [
      'episodes',
      'summery',
      'sub',
    ]);
  });
}
