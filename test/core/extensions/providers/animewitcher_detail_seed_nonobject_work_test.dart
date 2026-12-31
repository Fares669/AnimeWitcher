import 'dart:convert';

import 'package:animewitcher/core/account/firestore_rest_client.dart'
    show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_DETAIL_SEED_NONOBJECT_PARENT_STOCK');
const _prefix =
    'projects/animewitcher-1c66d/databases/(default)/documents/anime_list/';
const _count = 240;
const _mask = <String>[
  'name', 'english_title', 'story', 'description',
  'details.story', 'details.description', 'details.english_title',
  'poster.original', 'poster.full', 'poster.extraLarge', 'poster.extra_large',
  'poster.extralarge', 'poster.xlarge', 'poster.large', 'poster.medium',
  'poster_uri', 'cover_uri', 'poster_url_aniList', 'posterUrlAniList',
  'type', 'details.type', 'state', 'status', 'details.state',
  'details.status', 'year', 'details.year', 'details.season',
  'details.season_name', 'details.seasonName', 'details.eps_num',
  'details.episodes', 'details.source', 'source', 'details.duration',
  'duration', 'details.age', 'details.age_rating', 'details.content_rating',
  'tags', 'details.mal_mean', 'details.mal_score', 'mal_id', 'malId',
  'malID', 'details.mal_id', 'details.malId', 'details.malID', 'rating.rate',
  'imdb_id', 'imdbId', 'imdbID', 'details.imdb_id', 'details.imdbId',
  'details.imdbID', 'imdb_rate', 'imdbRate', 'imdb_score', 'imdbScore',
  'details.imdb_rate', 'details.imdbRate', 'details.imdb_score',
  'details.imdbScore',
];

// The real source counter is temporarily wired only in paired comparison
// jobs. The final uninstrumented regression has no new production seam.
int? _emptyParentReads(AnimeWitcherNativeProvider provider) => null;

class _Storage extends MemoryStorageService {
  @override
  bool isHighQualityPostersEnabled() => false;
}

String _doc(int i) => '${_prefix}seed-$i';

MultimediaItem _card(int i) => MultimediaItem(
  title: 'Original $i',
  url: 'https://animewitcher.com/watch/seed-$i',
  posterUrl: 'https://art.invalid/original-$i.webp',
  contentType: MultimediaContentType.anime,
  status: ShowStatus.upcoming,
  provider: 'com.fares669.animewitcher.native',
  episodeBadge: '12',
  relationLabel: 'Sequel',
  syncData: const {'existing': 'kept'},
);

bool _validDetails(int i) =>
    i % 6 == 4 || (i % 6 == 5 && (i ~/ 6).isEven);

Map<String, dynamic> _details(int i) => {
  'english_title': 'English $i',
  'status': 'مكتمل',
  'year': 2024,
  'season_name': 'شتاء',
  'episodes': 12,
  'source': 'مانجا',
  'duration': 24,
  'age_rating': '+13',
  'mal_score': 8.21,
  'malId': '34567',
  'imdbId': 'tt12345',
  'imdbScore': 7.9,
  'studio': ['Not part of seed'],
  'mal_rank': 42,
};

Map<String, dynamic> _poster(int i) => {
  'large': 'https://art.invalid/large-$i.webp',
  'medium': 'https://art.invalid/medium-$i.webp',
  'unknown': {'ignored': true},
};

Map<String, dynamic> _fields(
  int i, {
  required bool equivalent,
  required int revision,
}) {
  final fields = <String, dynamic>{
    'name': 'Title $i revision $revision',
    'story': '<b>Story $i &amp; details</b>',
    'poster_uri': 'https://art.invalid/poster-$i.webp',
    'cover_uri': 'https://art.invalid/banner-$i.webp',
    'type': 'مسلسل',
    'tags': [
      'أكشن', 42, null, {'ar': 'ignored'}, 'دراما',
      if (i == 0) 'Ecchi',
    ],
    'related_anime_ids': [999],
    'episodes': [{'name': 'Excluded episode'}],
  };
  switch (i % 6) {
    case 0:
      // All parent keys omitted.
      break;
    case 1:
      if (!equivalent) fields.addAll({
        'details': null, 'poster': null, 'rating': null,
      });
    case 2:
      if (!equivalent) fields.addAll({
        'details': 42, 'poster': false, 'rating': 3.25,
      });
    case 3:
      if (!equivalent) fields.addAll({
        'details': ['ignored', 7],
        'poster': <Object?>[],
        'rating': [true, null],
      });
    case 4:
      fields['details'] = _details(i);
      if (!equivalent) fields['poster'] = false;
    case 5:
      if (equivalent) {
        if (_validDetails(i)) fields['details'] = _details(i);
      } else {
        // Keep both valid and malformed legacy string variants. Neither is
        // a candidate for the new guard, so one actual decode per row remains.
        fields['details'] = _validDetails(i)
            ? jsonEncode(_details(i))
            : '{malformed JSON';
        fields['rating'] = false;
      }
      fields['poster'] = _poster(i);
  }
  return fields;
}

String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

class _Fixture {
  _Fixture({this.equivalent = false}) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(
      dio,
      SettingsRepository(_Storage()),
      isEcchiHidden: () => hideEcchi,
    );
  }

  final bool equivalent;
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;
  bool hideEcchi = false;
  int revision = 0;
  String nextResponse = 'ok';
  final missing = <int>{};
  final payloads = <Map<String, dynamic>>[];
  final wireBodies = <String, Object>{};

  List<Map<String, dynamic>> get orderedPayloads =>
      List<Map<String, dynamic>>.of(payloads)
        ..sort((a, b) {
          int first(Map<String, dynamic> payload) => int.parse(
            (payload['documents'] as List<dynamic>).first
                .toString().split('/').last.substring(5),
          );
          final order = first(a).compareTo(first(b));
          return order != 0 ? order : jsonEncode(a).compareTo(jsonEncode(b));
        });

  // The lanes may complete independently. Normalize only cross-batch
  // dispatch order for the witness; assert the exact identity/order of every
  // requested document within each batch.
  String get requestDigest => _digest(orderedPayloads);

  String get wireDigest => _digest({
    for (final key in (wireBodies.keys.toList()..sort()))
      key: wireBodies[key],
  });

  ResponseBody _respond(RequestOptions request) {
    expect(request.uri.host, 'firestore.googleapis.com');
    expect(request.uri.path, endsWith('/documents:batchGet'));
    expect(request.method, 'POST');
    expect(request.headers['Accept'], 'application/json');
    expect(request.headers['Authorization'], isNull);
    expect(request.responseType, ResponseType.plain);
    final body = request.data as Map<String, dynamic>;
    final names = (body['documents'] as List<dynamic>).cast<String>();
    expect(names, isNotEmpty);
    expect(names.length, lessThanOrEqualTo(30));
    expect(names.toSet(), hasLength(names.length));
    expect(body, {
      'documents': names,
      'mask': {'fieldPaths': _mask},
    });
    payloads.add(body);
    final ids = [
      for (final name in names) int.parse(name.split('/').last.substring(5)),
    ];
    expect(names, [for (final i in ids) _doc(i)]);
    final response = nextResponse;
    nextResponse = 'ok';
    late final List<Object?> rows;
    var status = 200;
    switch (response) {
      case 'http_denied':
        status = 403;
        rows = [
          {'error': {'code': 403, 'status': 'PERMISSION_DENIED'}},
        ];
      case 'terminal_denied':
        rows = [
          {'status': 'PERMISSION_DENIED', 'code': 7},
        ];
      case 'incomplete':
        rows = [
          {'readTime': '2026-12-29T20:00:00Z'},
        ];
      default:
        rows = [
          for (final i in ids.reversed)
            if (missing.contains(i))
              {'missing': _doc(i)}
            else
              {
                'found': {
                  'name': _doc(i),
                  'fields': FirestoreValueCodec.encodeFields(
                    _fields(i, equivalent: equivalent, revision: revision),
                  ),
                },
              },
          {'readTime': '2026-12-29T20:00:00Z'},
        ];
    }
    // Retain exact synthetic response payload and status for paired digest.
    // This is test-only fixture state, not a production cache.
    wireBodies['${ids.join(',')}:$revision:$response:${missing.contains(ids.first)}'] = {
      'status': status,
      'rows': rows,
    };
    return firestoreNdjson(rows, status: status);
  }
}

void _expectSeed(MultimediaItem seed, int i, {int revision = 0}) {
  expect(seed.title, 'Title $i revision $revision');
  expect(seed.description, 'Story $i & details');
  expect(seed.bannerUrl, 'https://art.invalid/banner-$i.webp');
  expect(seed.episodeBadge, '12');
  expect(seed.relationLabel, 'Sequel');
  expect(seed.syncData?['existing'], 'kept');
  expect(seed.episodes, isNull);
  expect(seed.tags, ['أكشن', 'دراما', if (i == 0) 'Ecchi']);
  expect(seed.syncData?['awStudio'], isNull);
  expect(seed.syncData?['awMalRank'], isNull);
  if (_validDetails(i)) {
    expect(seed.status, ShowStatus.completed);
    expect(seed.year, 2024);
    expect(seed.contentRating, '+13');
    expect(seed.syncData?['malId'], '34567');
    expect(seed.syncData?['awMalScore'], '8.21');
    expect(seed.syncData?['awImdbId'], 'tt12345');
  } else {
    expect(seed.status, ShowStatus.upcoming);
    expect(seed.year, isNull);
    expect(seed.score, isNull);
    expect(seed.contentRating, isNull);
  }
  if (i % 6 == 5) {
    expect(seed.fullPosterUrl, 'https://art.invalid/large-$i.webp');
  }
}

List<Map<String, dynamic>> _seeds(
  _Fixture fixture,
  List<MultimediaItem> cards,
) => [
  for (var i = 0; i < cards.length; i++)
    fixture.provider.cachedDetailsSeed(cards[i])!.toJson(),
];

void _assertWork(
  _Fixture fixture,
  int? before, {
  required int oldCalls,
  required String phase,
}) {
  final after = _emptyParentReads(fixture.provider);
  if (before == null || after == null) return;
  final calls = after - before;
  expect(calls, _stock ? oldCalls : 0, reason: phase);
  debugPrintSynchronously(
    'DETAIL_SEED_NONOBJECT_COUNT stock=$_stock phase=$phase '
    'empty_parent_normalizations=$calls',
  );
}

void main() {
  test('240 actual native masked cards skip only impossible nested parents', () async {
    final mixed = _Fixture();
    final equivalent = _Fixture(equivalent: true);
    addTearDown(mixed.dio.close);
    addTearDown(equivalent.dio.close);
    final cards = List.generate(_count, _card);
    final beforeMixed = _emptyParentReads(mixed.provider);
    final beforeEquivalent = _emptyParentReads(equivalent.provider);

    await mixed.provider.prefetchDetailsSeeds(cards);
    await equivalent.provider.prefetchDetailsSeeds(cards);
    expect(mixed.payloads, hasLength(8));
    expect(equivalent.payloads, hasLength(8));
    expect(mixed.orderedPayloads, equivalent.orderedPayloads);
    expect(
      mixed.orderedPayloads.map((body) => body['documents']).toList(),
      [
        for (var offset = 0; offset < _count; offset += 30)
          [for (var i = offset; i < offset + 30; i++) _doc(i)],
      ],
    );
    _assertWork(mixed, beforeMixed, oldCalls: 6480, phase: 'mixed');
    _assertWork(equivalent, beforeEquivalent, oldCalls: 7060, phase: 'equivalent');
    expect(mixed.provider.debugDetailSeedLegacyParentDecodes, 40);
    expect(equivalent.provider.debugDetailSeedLegacyParentDecodes, 0);

    final actual = _seeds(mixed, cards);
    final expected = _seeds(equivalent, cards);
    expect(actual, expected);
    for (var i = 0; i < _count; i++) {
      final seed = mixed.provider.cachedDetailsSeed(cards[i])!;
      _expectSeed(seed, i);
    }
    expect(mixed.wireDigest, isNot(equivalent.wireDigest));
    final after = _emptyParentReads(mixed.provider);
    await mixed.provider.prefetchDetailsSeeds(cards);
    expect(_seeds(mixed, cards), actual);
    expect(mixed.payloads, hasLength(8));
    expect(mixed.provider.debugDetailSeedLegacyParentDecodes, 40);
    expect(_emptyParentReads(mixed.provider), after);

    // Live preference remains an independent projection decision; never
    // persist the visibility-filtered outcome into the public seed cache.
    mixed.hideEcchi = true;
    expect(mixed.provider.cachedDetailsSeed(cards[0]), isNull);
    expect(mixed.provider.cachedDetailsSeed(cards[1])?.toJson(), actual[1]);
    mixed.hideEcchi = false;
    expect(mixed.provider.cachedDetailsSeed(cards[0])?.toJson(), actual[0]);
    expect(mixed.payloads, hasLength(8));
    expect(_emptyParentReads(mixed.provider), after);
    debugPrintSynchronously(
      'DETAIL_SEED_NONOBJECT_FIXTURE stock=$_stock rows=$_count '
      'requests=${mixed.payloads.length} json_sha=${_digest(actual)} '
      'request_sha=${mixed.requestDigest} wire_sha=${mixed.wireDigest} '
      'equivalent_wire_sha=${equivalent.wireDigest}',
    );
  });

  test('denial, incomplete stream and explicit absence preserve cache lifecycle', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final p = f.provider;
    final cards = [_card(0), _card(1)];
    final initial = _emptyParentReads(p);
    await p.prefetchDetailsSeeds(cards);
    final old = _seeds(f, cards);
    expect(f.payloads, hasLength(1));
    _assertWork(f, initial, oldCalls: 76, phase: 'initial_pair');
    var before = _emptyParentReads(p);
    p.invalidateDetailCaches(cards[0].url);
    expect(p.cachedDetailsSeed(cards[0]), isNull);
    for (final response in ['http_denied', 'terminal_denied', 'incomplete']) {
      f.nextResponse = response;
      expect(await p.loadDetailsSeed(cards[0]), isNull);
      expect(_emptyParentReads(p), before);
      expect(p.cachedDetailsSeed(cards[1])?.toJson(), old[1]);
    }
    expect(f.payloads, hasLength(4));
    f.revision = 1;
    final refreshed = (await p.loadDetailsSeed(cards[0]))!;
    _expectSeed(refreshed, 0, revision: 1);
    _assertWork(f, before, oldCalls: 38, phase: 'denial_retry');
    expect(f.payloads, hasLength(5));
    for (var i = 2; i < 5; i++) {
      expect(f.payloads[i], f.payloads[1]);
    }
    expect(p.cachedDetailsSeed(cards[1])?.toJson(), old[1]);

    p.invalidateDetailCaches(cards[1].url);
    f.missing.add(1);
    before = _emptyParentReads(p);
    expect(await p.loadDetailsSeed(cards[1]), isNull);
    expect(_emptyParentReads(p), before);
    expect(f.payloads, hasLength(6));
    f.missing.clear();
    // A confirmed missing row retains the existing bounded negative TTL.
    expect(await p.loadDetailsSeed(cards[1]), isNull);
    expect(f.payloads, hasLength(6));
    expect(_emptyParentReads(p), before);
    p.invalidateDetailCaches(cards[1].url);
    final newSeed = (await p.loadDetailsSeed(cards[1]))!;
    _expectSeed(newSeed, 1, revision: 1);
    _assertWork(f, before, oldCalls: 38, phase: 'missing_invalidated');
    expect(f.payloads, hasLength(7));
    expect(f.payloads[5], f.payloads[6]);
    expect(p.debugDetailSeedLegacyParentDecodes, 0);
    debugPrintSynchronously(
      'DETAIL_SEED_NONOBJECT_RETRY stock=$_stock requests=${f.payloads.length} '
      'json_sha=${_digest([old, refreshed.toJson(), newSeed.toJson()])} '
      'request_sha=${f.requestDigest} wire_sha=${f.wireDigest}',
    );
  });
}
