import 'dart:convert';

import 'package:animewitcher/core/account/firestore_rest_client.dart' show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_DETAIL_SEED_PROJECTION_STOCK');
const _prefix = 'projects/animewitcher-1c66d/databases/(default)/documents/anime_list/';

class _Storage extends StorageService {
  @override
  bool isHighQualityPostersEnabled() => false;
}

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

Map<String, dynamic> _fields(int i, {required bool legacy, int revision = 0}) {
  final details = <String, dynamic>{
    'english_title': 'English $i',
    'story': 'Nested &amp; story $i',
    'state': null,
    'status': 'مكتمل',
    'year': 2024,
    'season': null,
    'seasonName': 'شتاء',
    'eps_num': null,
    'episodes': 12,
    'source': 'مانجا',
    'duration': 24,
    'age': null,
    'age_rating': '+13',
    'mal_mean': null,
    'mal_score': 8.21,
    'malId': '34567',
    'imdbId': 'tt12345',
    'imdbScore': 7.9,
    'studio': ['Excluded detail studio'],
    'mal_rank': 42,
  };
  final poster = <String, dynamic>{
    'original': null,
    'extra_large': 'https://art.invalid/full-$i.webp',
    'large': 'https://art.invalid/large-$i.webp',
    'medium': 'https://art.invalid/medium-$i.webp',
    'unknown': {'ignored': true},
  };
  final rating = <String, dynamic>{'rate': 8.42, 'count': 125};
  final fields = <String, dynamic>{
    'name': 'Title $i revision $revision',
    'story': null,
    'description': i.isEven ? '<b>A &amp; B $i</b>' : null,
    'english_title': {'en': 'Non-scalar outside seed'},
    'poster_uri': 'https://art.invalid/poster-$i.webp',
    'cover_uri': 'https://art.invalid/banner-$i.webp',
    'type': 'مسلسل',
    'tags': ['أكشن', 42, null, {'ar': 'ignored'}, 'دراما'],
    'details': details,
    'poster': poster,
    'rating': rating,
    'episodes': [{'name': 'Excluded episode'}],
    'related_anime_ids': [999],
  };
  switch (i % 3) {
    case 1:
      if (legacy) {
        fields['details'] = jsonEncode(details);
        fields['poster'] = jsonEncode(poster);
        fields['rating'] = jsonEncode(rating);
      }
    case 2:
      fields['details'] = legacy ? '{malformed JSON' : null;
      fields['poster'] = legacy ? '[]' : null;
      fields['rating'] = legacy ? 'true' : null;
  }
  return fields;
}

class _Fixture {
  _Fixture({required this.legacy}) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(dio, SettingsRepository(_Storage()));
  }
  final bool legacy;
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;
  final payloads = <Map<String, dynamic>>[];
  int revision = 0;
  bool rejectNext = false;
  bool deniedRowNext = false;

  ResponseBody _respond(RequestOptions request) {
    expect(request.uri.host, 'firestore.googleapis.com');
    expect(request.method, 'POST');
    expect(request.uri.path, endsWith(':batchGet'));
    expect(request.headers['Accept'], 'application/json');
    expect(request.headers['Authorization'], isNull);
    final payload = request.data as Map<String, dynamic>;
    payloads.add(payload);
    final docs = (payload['documents'] as List<dynamic>).cast<String>();
    final mask = (payload['mask'] as Map<String, dynamic>)['fieldPaths'] as List<dynamic>;
    expect(mask, hasLength(63));
    expect(mask, containsAll(['details.story', 'details.malId', 'details.imdbScore', 'poster.extra_large', 'rating.rate', 'tags']));
    expect(mask, isNot(contains('details.studio')));
    if (rejectNext) {
      rejectNext = false;
      return firestoreNdjson([{'error': {'code': 403, 'status': 'PERMISSION_DENIED'}}], status: 403);
    }
    if (deniedRowNext) {
      deniedRowNext = false;
      return firestoreNdjson([{'status': 'PERMISSION_DENIED', 'code': 7}]);
    }
    return firestoreNdjson([
      for (final doc in docs.reversed)
        {
          'found': {
            'name': doc,
            'fields': FirestoreValueCodec.encodeFields(_fields(int.parse(doc.split('/').last.substring(5)), legacy: legacy, revision: revision)),
          },
        },
      {'readTime': '2026-01-01T00:00:00Z'},
    ]);
  }
}

void main() {
  test('30 shuffled native seeds retain exact projected fields and avoid repeated legacy JSON reads', () async {
    final legacy = _Fixture(legacy: true);
    final plain = _Fixture(legacy: false);
    addTearDown(legacy.dio.close);
    addTearDown(plain.dio.close);
    final cards = List.generate(30, _card);
    await legacy.provider.prefetchDetailsSeeds(cards);
    await plain.provider.prefetchDetailsSeeds(cards);
    expect(legacy.payloads, plain.payloads);
    expect(legacy.payloads.single['documents'], [for (var i = 0; i < 30; i++) '${_prefix}seed-$i']);
    final actual = [for (final card in cards) legacy.provider.cachedDetailsSeed(card)!];
    final expected = [for (final card in cards) plain.provider.cachedDetailsSeed(card)!];
    final actualJson = actual.map((item) => item.toJson()).toList();
    expect(actualJson, expected.map((item) => item.toJson()).toList());
    expect(actual[1].description, 'Nested & story 1');
    expect(actual[1].status, ShowStatus.completed);
    expect(actual[1].year, 2024);
    expect(actual[1].fullPosterUrl, 'https://art.invalid/full-1.webp');
    expect(actual[1].contentRating, '+13');
    expect(actual[1].syncData?['malId'], '34567');
    expect(actual[1].syncData?['awImdbId'], 'tt12345');
    expect(actual[1].syncData?['awScore'], '8.42');
    expect(actual[1].syncData?['awStudio'], isNull);
    expect(actual[1].syncData?['awMalRank'], isNull);
    expect(actual[1].syncData?['awScoreCount'], isNull);
    expect(actual[1].episodeBadge, '12');
    expect(actual[2].status, ShowStatus.upcoming);
    expect(actual[2].description, 'A & B 2');
    expect(actual[2].year, isNull);
    expect(actual[2].score, isNull);
    expect(actual.every((item) => item.episodes == null && item.syncData?['existing'] == 'kept'), isTrue);
    expect(plain.provider.debugDetailSeedLegacyParentDecodes, 0);
    final reads = legacy.provider.debugDetailSeedLegacyParentDecodes;
    // Ten typed rows, ten legacy JSON objects, ten malformed/non-map strings.
    // Actual decoder calls: old 20*(29+8+1), new 20*3.
    expect(reads, _stock ? 760 : 60);
    final digest = sha256.convert(utf8.encode(jsonEncode(actualJson)));
    debugPrintSynchronously('DETAIL_SEED_PROJECTION stock=$_stock rows=${actual.length} legacy_decodes=$reads json_sha=$digest');
    await legacy.provider.prefetchDetailsSeeds(cards);
    expect(legacy.payloads, hasLength(1));
    expect(legacy.provider.debugDetailSeedLegacyParentDecodes, reads);

    legacy.provider.invalidateDetailCaches(cards[1].url);
    legacy.rejectNext = true;
    expect(await legacy.provider.loadDetailsSeed(cards[1]), isNull);
    legacy.deniedRowNext = true;
    expect(await legacy.provider.loadDetailsSeed(cards[1]), isNull);
    expect(legacy.provider.debugDetailSeedLegacyParentDecodes, reads);
    legacy.revision = 1;
    final refreshed = await legacy.provider.loadDetailsSeed(cards[1]);
    expect(refreshed?.title, 'Title 1 revision 1');
    expect(refreshed?.description, 'Nested & story 1');
    expect(legacy.payloads, hasLength(4));
    expect(legacy.payloads[1], legacy.payloads[2]);
    expect(legacy.payloads[2], legacy.payloads[3]);
    expect(legacy.provider.debugDetailSeedLegacyParentDecodes - reads, _stock ? 38 : 3);
    expect(legacy.provider.cachedDetailsSeed(cards[0])?.title, 'Title 0 revision 0');
  });
}
