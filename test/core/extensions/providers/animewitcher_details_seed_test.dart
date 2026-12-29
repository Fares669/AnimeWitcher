import 'dart:async';

import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'firestore_wire_fixture.dart';

const _prefix =
    'projects/animewitcher-1c66d/databases/(default)/documents/anime_list/';
const _native = 'com.fares669.animewitcher.native';

class _Storage extends StorageService {
  @override
  bool isHighQualityPostersEnabled() => false;

  @override
  bool isEpisodeImagesFromAniZipEnabled() => false;
}

MultimediaItem _item(String id, {String provider = _native}) =>
    MultimediaItem(
      title: 'Original $id',
      url: 'https://animewitcher.com/watch/$id',
      posterUrl: 'https://art.invalid/card-$id.jpg',
      contentType: MultimediaContentType.anime,
      provider: provider,
      episodeBadge: '24',
      relationLabel: 'Sequel',
      syncData: const {'existing': 'kept'},
    );

Map<String, dynamic> _fields(String id) => {
  'name': 'Title $id',
  'story': 'A &amp; B',
  'poster_uri': 'https://art.invalid/poster-$id.jpg',
  'cover_uri': 'https://art.invalid/banner-$id.jpg',
  'type': 'مسلسل',
  'mal_id': '17',
  'tags': ['أكشن', 'ايتشي'],
  'rating': {'rate': 9.44, 'count': 999},
  'details': {
    'state': 'مكتمل',
    'year': 2020,
    'season': 'خريف',
    'eps_num': 24,
    'age': '+17',
    'duration': 23,
    'source': 'مانجا',
    'mal_mean': 8.48,
    // A deliberately overbroad mocked response: these must not leak into the
    // seed even if an adapter ignores Firestore's mask.
    'studio': ['Private secondary payload'],
    'mal_rank': 4,
  },
  'average_rate': 1.1,
  'episodes': [
    {'name': 'Episode 1'},
  ],
  'related_anime_ids': [999],
};

class _Fixture {
  _Fixture() {
    dio.interceptors.add(
      InterceptorsWrapper(onRequest: (request, handler) async {
        requests.add(request);
        final path = request.uri.path;
        if (path.endsWith(':batchGet')) {
          active++;
          if (active > peak) peak = active;
          try {
            final gate = holdBatch;
            if (gate != null) await gate.future;
            final documents = (request.data['documents'] as List).cast<String>();
            final rows = [
              for (final document in documents.reversed)
                if (missing.contains(document.split('/').last))
                  {'missing': document}
                else
                  {
                    'found': {
                      'name': document,
                      'fields': FirestoreValueCodec.encodeFields(
                        fields(document.split('/').last),
                      ),
                    },
                  },
            ];
            if (omitLastRow && rows.isNotEmpty) rows.removeLast();
            handler.resolve(Response<dynamic>(
              requestOptions: request,
              statusCode: failBatch ? 403 : 200,
              data: failBatch ? {'error': {'code': 403}} : rows,
            ));
          } finally {
            active--;
          }
        } else if (path.endsWith(':runQuery')) {
          handler.resolve(Response<dynamic>(
            requestOptions: request,
            statusCode: 200,
            data: [
              {
                'document': {
                  'name': '${_prefix}catalogue',
                  'fields': FirestoreValueCodec.encodeFields(
                    _fields('catalogue'),
                  ),
                },
              },
            ],
          ));
        } else {
          // The metadata path should never fetch an image, constants,
          // full title, or any secondary details endpoint.
          fail('Unexpected fixture request: ${request.method} ${request.uri.path}');
        }
      }),
    );
  }

  final dio = Dio();
  final requests = <RequestOptions>[];
  final missing = <String>{};
  bool hideEcchi = false;
  bool failBatch = false;
  bool omitLastRow = false;
  int active = 0;
  int peak = 0;
  Completer<void>? holdBatch;
  Map<String, dynamic> Function(String) fields = _fields;
  late final provider = AnimeWitcherNativeProvider(
    dio,
    SettingsRepository(_Storage()),
    isEcchiHidden: () => hideEcchi,
  );

  List<RequestOptions> get batches =>
      requests.where((request) => request.uri.path.endsWith(':batchGet')).toList();
}

void main() {
  test('NDJSON seeds warm visible metadata and cache only confirmed misses', () async {
    final adapter = FirestoreWireAdapter((request) {
      expect(request.path, endsWith(':batchGet'));
      expect(request.data['documents'], ['${_prefix}ready', '${_prefix}gone']);
      return firestoreNdjson([
        {'missing': '${_prefix}gone'},
        {
          'found': {
            'name': '${_prefix}ready',
            'fields': FirestoreValueCodec.encodeFields(_fields('ready')),
          },
        },
        {'readTime': '2026-12-29T20:00:00Z'},
      ]);
    });
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final provider = AnimeWitcherNativeProvider(
      dio,
      SettingsRepository(_Storage()),
    );
    final cards = [_item('ready'), _item('gone')];
    await provider.prefetchDetailsSeeds(cards);
    final ready = provider.cachedDetailsSeed(cards.first);
    expect(ready?.description, 'A & B');
    expect(ready?.bannerUrl, 'https://art.invalid/banner-ready.jpg');
    expect(provider.cachedDetailsSeed(cards.last), isNull);
    await provider.prefetchDetailsSeeds(cards);
    expect(adapter.requests, hasLength(1));
  });

  test('cold metadata warms up to 30 ids in one masked request and reuses it', () async {
    final f = _Fixture();
    final cards = List.generate(30, (i) => _item('show-$i'));
    expect(f.provider.cachedDetailsSeed(cards.first), isNull);
    await f.provider.prefetchDetailsSeeds([...cards, cards.first]);
    expect(f.requests, hasLength(1));
    final payload = f.batches.single.data as Map;
    expect(payload['documents'], hasLength(30));
    expect(payload['documents'], contains('${_prefix}show-0'));
    final mask = payload['mask']['fieldPaths'] as List;
    expect(mask, containsAll([
      'name',
      'story',
      'poster_uri',
      'cover_uri',
      'details.state',
      'details.age',
      'details.eps_num',
      'details.mal_mean',
      'rating.rate',
      'tags',
    ]));
    expect(mask, isNot(contains('details')));
    expect(mask, isNot(contains('rating')));
    expect(mask, isNot(contains('episodes')));
    expect(mask, isNot(contains('related_anime_ids')));
    expect(mask, isNot(contains('average_rate')));
    expect(mask, isNot(contains('details.studio')));

    final seed = f.provider.cachedDetailsSeed(cards.first)!;
    expect(seed.title, 'Title show-0');
    expect(seed.description, 'A & B');
    expect(seed.posterUrl, 'https://art.invalid/poster-show-0.jpg');
    expect(seed.bannerUrl, 'https://art.invalid/banner-show-0.jpg');
    expect(seed.year, 2020);
    expect(seed.status, ShowStatus.completed);
    expect(seed.contentRating, '+17');
    expect(seed.tags, ['أكشن', 'ايتشي']);
    expect(seed.syncData?['awSeason'], 'خريف');
    expect(seed.syncData?['awEpisodes'], '24');
    expect(seed.syncData?['awType'], 'مسلسل');
    expect(seed.syncData?['awState'], 'مكتمل');
    expect(seed.syncData?['awAge'], '+17');
    expect(seed.syncData?['awSource'], 'مانجا');
    expect(seed.duration, 23);
    expect(seed.syncData?['awScore'], '9.44');
    expect(seed.syncData?['awMalScore'], '8.48');
    expect(seed.syncData?['malId'], '17');
    expect(seed.syncData?['awStudio'], isNull);
    expect(seed.syncData?['awScoreCount'], isNull);
    expect(seed.syncData?['awMalRank'], isNull);
    expect(seed.url, cards.first.url);
    expect(seed.provider, _native);
    expect(seed.episodeBadge, '24');
    expect(seed.relationLabel, 'Sequel');
    expect(seed.syncData?['existing'], 'kept');
    expect(seed.episodes, isNull);

    await f.provider.prefetchDetailsSeeds(cards);
    expect((await f.provider.loadDetailsSeed(cards.first))?.title, seed.title);
    expect(f.requests, hasLength(1));
  });

  test('large requests split 30/30/5, with limited in-flight batches', () async {
    final f = _Fixture();
    await f.provider.prefetchDetailsSeeds(
      List.generate(65, (i) => _item('show-$i')),
    );
    expect(f.batches, hasLength(3));
    expect(
      f.batches.map((request) => (request.data['documents'] as List).length),
      unorderedEquals([30, 30, 5]),
    );
    expect(f.peak, lessThanOrEqualTo(2));
  });

  test('overlapping prefetch and long-press share the same read', () async {
    final f = _Fixture()..holdBatch = Completer<void>();
    final card = _item('one');
    expect(f.provider.pendingDetailsSeed(card), isNull);
    final background = f.provider.prefetchDetailsSeeds([card]);
    final pending = f.provider.pendingDetailsSeed(card);
    expect(pending, isNotNull);
    final preview = f.provider.loadDetailsSeed(card);
    await Future<void>.delayed(Duration.zero);
    f.holdBatch!.complete();
    await background;
    expect((await preview)?.title, 'Title one');
    expect((await pending)?.title, 'Title one');
    expect(f.provider.pendingDetailsSeed(card), isNull);
    expect(f.batches, hasLength(1));
  });

  test('failure and incomplete stream do not suppress the next attempt', () async {
    final f = _Fixture()..failBatch = true;
    final card = _item('one');
    expect(await f.provider.loadDetailsSeed(card), isNull);
    f.failBatch = false;
    f.omitLastRow = true;
    expect(await f.provider.loadDetailsSeed(card), isNull);
    f.omitLastRow = false;
    expect((await f.provider.loadDetailsSeed(card))?.title, 'Title one');
    expect(f.batches, hasLength(3));
  });

  test('explicit missing id is not confused with another shuffled row', () async {
    final f = _Fixture()..missing.add('gone');
    await f.provider.prefetchDetailsSeeds([_item('other'), _item('gone')]);
    expect(f.provider.cachedDetailsSeed(_item('gone')), isNull);
    expect(f.provider.cachedDetailsSeed(_item('other'))?.title, 'Title other');
    await f.provider.prefetchDetailsSeeds([_item('gone')]);
    expect(f.batches, hasLength(1)); // short negative TTL for explicit missing
  });

  test('non-native, unsafe ids and hidden content cannot be prefetched', () async {
    final f = _Fixture()..hideEcchi = true;
    final other = _item('different', provider: 'Anime3rb');
    final local = _item('local', provider: 'Local');
    final manga = _item('manga').copyWith(contentType: MultimediaContentType.manga);
    final unsafe = _item('safe').copyWith(
      url: 'https://animewitcher.com/watch/safe%2Fprivate',
    );
    final hidden = _item('hidden').copyWith(tags: const ['ايتشي']);
    await f.provider.prefetchDetailsSeeds([other, local, manga, unsafe, hidden]);
    expect(f.requests, isEmpty);
    for (final item in [other, local, manga, unsafe, hidden]) {
      expect(f.provider.cachedDetailsSeed(item), isNull);
    }

    // A preference change must be applied when using a warm seed too.
    f.hideEcchi = false;
    final item = _item('one');
    expect(await f.provider.loadDetailsSeed(item), isNotNull);
    f.hideEcchi = true;
    expect(f.provider.cachedDetailsSeed(item), isNull);
    f.hideEcchi = false;
    expect(f.provider.cachedDetailsSeed(item), isNotNull);
    expect(f.requests, hasLength(1));
  });

  test('sparse response preserves existing art and does not invent age or status', () async {
    final f = _Fixture()
      ..fields = (_) => {'name': 'Actual', 'cover_uri': 'https://art.invalid/wide.jpg'};
    final original = _item('sparse').copyWith(status: ShowStatus.upcoming);
    final result = (await f.provider.loadDetailsSeed(original))!;
    expect(result.title, 'Actual');
    expect(result.bannerUrl, 'https://art.invalid/wide.jpg');
    expect(result.posterUrl, original.posterUrl);
    expect(result.status, ShowStatus.upcoming);
    expect(result.syncData?['awState'], isNull);
    expect(result.syncData?['awAge'], isNull);
    expect(result.syncData?['awType'], isNull);
    expect(result.contentRating, isNull);
    expect(result.score, isNull);
  });

  test('already complete item and complete catalogue hit need no masked IO', () async {
    final f = _Fixture();
    final item = _item('complete').copyWith(
      description: 'Story',
      bannerUrl: 'https://art.invalid/banner.jpg',
      catalogType: 'مسلسل',
      year: 2020,
      contentRating: '+17',
      tags: ['أكشن'],
      syncData: const {
        'awState': 'مكتمل',
        'awSeason': 'خريف',
        'awEpisodes': '24',
        'awScore': '9.44',
        'awMalScore': '8.48',
        'malId': '17',
        'awDuration': '23',
        'awSource': 'مانجا',
      },
    );
    expect(f.provider.cachedDetailsSeed(item), same(item));
    await f.provider.prefetchDetailsSeeds([item]);
    expect(f.batches, isEmpty);

    final results = await f.provider.getAnimesByMalIds([17]);
    final catalogue = results.single;
    expect(catalogue.title, 'Title catalogue');
    expect(catalogue.syncData?['awState'], 'مكتمل');
    expect(catalogue.contentRating, '+17');
    expect(f.provider.cachedDetailsSeed(catalogue)?.description, 'A & B');
    await f.provider.prefetchDetailsSeeds([catalogue]);
    expect(f.batches, isEmpty);
  });

  test('masked header cannot satisfy authoritative Details and refresh', () async {
    final f = _Fixture();
    final card = _item('one');
    final seed = await f.provider.loadDetailsSeed(card);
    expect(seed?.syncData?['awStudio'], isNull);

    // This existing shared full catalogue request is the signed-in route
    // entry point. It must still be consumed despite a warmed partial seed.
    final full = FirestoreValueCodec.encodeFields({
      ..._fields('one'),
      'story': 'Full story',
    });
    f.provider.prepareDetailsBatch(card.url, Future.value(full));
    final details = await f.provider.getDetails(card.url);
    expect(details.description, 'Full story');
    expect(details.syncData?['awStudio'], 'Private secondary payload');
    expect(f.provider.cachedDetailsSeed(card)?.description, 'Full story');

    f.provider.invalidateDetailCaches(card.url);
    expect(f.provider.cachedDetailsSeed(card), isNull);
    expect(await f.provider.loadDetailsSeed(card), isNotNull);
    expect(f.batches, hasLength(2));
  });
}
