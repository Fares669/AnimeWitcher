import 'dart:convert';

import 'package:animewitcher/core/account/firestore_rest_client.dart' show FirestoreValueCodec;
import 'package:animewitcher/core/account/animewitcher_comment_models.dart' show animeWitcherNativeProviderId;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_DETAIL_NORMALIZATION_STOCK');
const _prefix = 'projects/animewitcher-1c66d/databases/(default)/documents/anime_list/';
const _modes = ['typed', 'legacy', 'malformed', 'blank'];

class _Settings extends SettingsRepository {
  _Settings() : super(MemoryStorageService());
  @override
  bool isHighQualityPostersEnabled() => false;
}

Map<String, dynamic> _fields(String mode, int revision) {
  final details = <String, dynamic>{
    'year': mode == 'blank' ? '' : '2025',
    'state': mode == 'blank' ? '' : 'مكتمل', 'status': 'مكتمل',
    'season': 'صيف', 'eps_num': 12, 'source': 'مانجا',
    'duration': mode == 'blank' ? '' : '٢٣ دقيقة',
    'age': mode == 'blank' ? '' : '+16', 'age_rating': '+13',
    'mal_mean': mode == 'blank' ? '' : null, 'mal_score': 8.4,
    'mal_id': 321, 'mal_rank': 42, 'english_title': 'English',
    'studio': ['Studio A', 'Studio B'],
  };
  final rating = <String, dynamic>{'rate': 7.6, 'count': 13};
  final legacyStatistics = <String, dynamic>{'fav_count': 42};
  return {
    'name': 'Title $mode revision $revision', 'story': '<b>Story &amp; tale</b>',
    'type': 'مسلسل', 'year': 2026, 'status': 'مستمر', 'duration': 25,
    'mal_id': mode == 'blank' ? '' : 123, 'score': 6.5,
    'tags': ['Drama', 'Action'], 'cover_uri': 'https://fixture.invalid/banner.webp',
    'poster_uri': 'https://fixture.invalid/thumb.webp',
    'poster': {'large': 'https://fixture.invalid/full.webp', 'medium': 'https://fixture.invalid/medium.webp'},
    'details': switch (mode) {'legacy' => jsonEncode(details), 'malformed' => '{broken', _ => details},
    'rating': switch (mode) {'legacy' => jsonEncode(rating), 'malformed' => false, _ => rating},
    'statictes': switch (mode) {'legacy' => jsonEncode(legacyStatistics), 'malformed' => '[]', 'blank' => <String, dynamic>{}, _ => legacyStatistics},
    'statistics': {'favorite_count': 99},
  };
}

String _url(String id) => 'https://animewitcher.com/watch/$id';
MultimediaItem _card(String id) => MultimediaItem(
  title: 'Original $id', url: _url(id), posterUrl: 'https://fixture.invalid/original.webp',
  provider: animeWitcherNativeProviderId, contentType: MultimediaContentType.anime,
  status: ShowStatus.upcoming, episodeBadge: '12', syncData: const {'existing': 'kept'},
);

class _Fixture {
  _Fixture() {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(dio, _Settings(), algoliaSearchApiKey: '');
  }
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;
  final details = <String>[];
  final batches = <List<String>>[];
  int revision = 0;
  bool rejectNext = false;
  int get work => provider.debugMapNormalizations;

  ResponseBody _wire(Object data, {int status = 200}) => ResponseBody.fromString(jsonEncode(data), status,
    headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});
  ResponseBody _respond(RequestOptions request) {
    expect(request.uri.host, 'firestore.googleapis.com');
    expect(request.headers['Accept'], 'application/json');
    expect(request.headers['Authorization'], isNull);
    if (request.uri.path.endsWith('/Settings/constants')) {
      expect(request.method, 'GET');
      return _wire({'fields': FirestoreValueCodec.encodeFields({'search_settings': {'is_search_active': false}})});
    }
    if (request.uri.path.endsWith(':batchGet')) {
      expect(request.method, 'POST');
      final payload = request.data as Map<String, dynamic>;
      final docs = (payload['documents'] as List<dynamic>).cast<String>();
      batches.add(docs);
      final mask = (payload['mask'] as Map<String, dynamic>)['fieldPaths'] as List<dynamic>;
      expect(mask, hasLength(63));
      expect(mask, containsAll(['details.mal_score', 'details.duration', 'rating.rate', 'poster.large']));
      expect(mask, isNot(contains('statictes')));
      return firestoreNdjson([
        for (final doc in docs.reversed)
          {'found': {'name': doc, 'fields': FirestoreValueCodec.encodeFields(_fields(doc.split('/').last.substring(5), revision))}},
        {'readTime': '2026-01-01T00:00:00Z'},
      ]);
    }
    expect(request.method, 'GET');
    expect(request.uri.path, contains('/anime_list/full-'));
    final id = request.uri.pathSegments.last;
    details.add(id);
    if (rejectNext) {
      rejectNext = false;
      return _wire({'error': {'code': 403, 'status': 'PERMISSION_DENIED'}}, status: 403);
    }
    return _wire({'name': '$_prefix$id', 'fields': FirestoreValueCodec.encodeFields(_fields(id.substring(5), revision))});
  }
}

void _checkFull(MultimediaItem item, String mode, {int revision = 0}) {
  expect(item.title, 'Title $mode revision $revision');
  expect(item.description, 'Story & tale');
  expect(item.url, _url('full-$mode'));
  expect(item.posterUrl, 'https://fixture.invalid/thumb.webp');
  expect(item.fullPosterUrl, 'https://fixture.invalid/full.webp');
  expect(item.bannerUrl, 'https://fixture.invalid/banner.webp');
  expect(item.tags, ['Drama', 'Action']);
  final normal = mode == 'typed' || mode == 'legacy';
  expect(item.score, mode == 'malformed' ? 6.5 : 8.4);
  expect(item.duration, normal ? 23 : 25);
  expect(item.year, normal ? 2025 : mode == 'blank' ? null : 2026);
  expect(item.status, normal ? ShowStatus.completed : ShowStatus.ongoing);
  expect(item.contentRating, normal ? '+16' : null);
  expect(item.syncData?['awFavorites'], normal ? '42' : '99');
  expect(item.syncData?['awMalScore'], normal ? '8.4' : null);
  expect(item.syncData?['awScore'], mode == 'malformed' ? null : '7.6');
  expect(item.syncData?['awScoreCount'], mode == 'malformed' ? null : '13');
  expect(item.syncData?['awDuration'], '25');
  expect(item.syncData?['malId'], mode == 'blank' ? '321' : '123');
}

int _fullCalls(String mode) => switch (mode) {
  'typed' => _stock ? 8 : 4,
  'legacy' => _stock ? 13 : 9,
  'malformed' => _stock ? 14 : 11,
  'blank' => _stock ? 8 : 5,
  _ => throw StateError('Unknown mode'),
};

String _encode(MultimediaItem item) => jsonEncode(item.toJson());

void main() {
  for (final mode in _modes) {
    test('warm native Detail uses one normalized details/rating/statistics snapshot ($mode)', () async {
      final f = _Fixture();
      addTearDown(f.dio.close);
      final url = _url('full-$mode');
      final original = await f.provider.getDetails(url);
      _checkFull(original, mode);
      final expected = _encode(original);
      expect(f.details, ['full-$mode']);
      expect(f.adapter.requests, hasLength(2));
      final before = f.work;
      for (var i = 0; i < 10; i++) {
        final item = await f.provider.getDetails(url);
        expect(_encode(item), expected);
        expect(identical(item, original), isFalse);
        item.syncData!['callerOnly'] = 'edit';
        item.tags![0] = 'Caller edit';
      }
      final calls = f.work - before;
      expect(calls, 10 * _fullCalls(mode));
      expect(f.adapter.requests, hasLength(2));
      debugPrintSynchronously('DETAIL_NORMALIZATION stock=$_stock mode=$mode warm_reads=10 map_calls=$calls requests=${f.adapter.requests.length} json_sha=${sha256.convert(utf8.encode(expected))}');
      f.provider.invalidateDetailCaches(url);
      f.rejectNext = true;
      await expectLater(f.provider.getDetails(url), throwsStateError);
      f.revision = 1;
      final fresh = await f.provider.getDetails(url);
      _checkFull(fresh, mode, revision: 1);
      expect(fresh.syncData?['callerOnly'], isNull);
      expect(f.details, List.filled(3, 'full-$mode'));
      expect(f.adapter.requests, hasLength(4));
    });
  }

  test('actual masked batch projections preserve metadata and reduce map normalizations on cache hits', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final cards = [for (final mode in _modes) _card('seed-$mode')];
    await f.provider.prefetchDetailsSeeds(cards);
    expect(f.batches.single, [for (final mode in _modes) '${_prefix}seed-$mode']);
    final expected = [for (final card in cards) _encode(f.provider.cachedDetailsSeed(card)!)];
    final before = f.work;
    for (var round = 0; round < 10; round++) {
      for (var i = 0; i < cards.length; i++) {
        final seed = f.provider.cachedDetailsSeed(cards[i])!;
        expect(_encode(seed), expected[i]);
        expect(seed.syncData?['existing'], 'kept');
        expect(seed.syncData?['awFavorites'], isNull);
        expect(seed.syncData?['awMalRank'], isNull);
        expect(seed.syncData?['awScoreCount'], isNull);
        expect(seed.episodeBadge, '12');
      }
    }
    final calls = f.work - before;
    expect(calls, 10 * (_stock ? 9 * 3 + 15 : 6 * 3 + 12));
    expect(f.adapter.requests, hasLength(1));
    debugPrintSynchronously('DETAIL_NORMALIZATION stock=$_stock mode=masked warm_reads=40 map_calls=$calls requests=${f.adapter.requests.length} json_sha=${sha256.convert(utf8.encode(jsonEncode(expected)))}');
  });
}
