import 'dart:async';
import 'dart:convert';

import 'package:animewitcher/core/account/firestore_rest_client.dart' show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_RECENT_POSTER_PROJECTION_STOCK');
const _title = 'الحلقات الجديدة';
const _prefix = 'projects/animewitcher-1c66d/databases/(default)/documents/anime_list/';
const _small = 'https://fixture.invalid/small.webp';
String _large(String id) => 'https://fixture.invalid/large-$id.webp';
String _banner(String id) => 'https://fixture.invalid/banner-$id.webp';

class _Settings extends SettingsRepository {
  _Settings() : super(MemoryStorageService());
  @override
  bool isHighQualityPostersEnabled() => true;
}

Map<String, dynamic> _row(int i, int round) => {
  'objectID': 'episode-$i-$round',
  if (i == 0 && round == 1) ...{'anime_id': '', 'animeId': 'show-0', 'parent_anime_id': 'alias-fill'}
  else 'anime_id': 'show-$i',
  'name': round == 0 ? 'First title $i' : 'Discarded duplicate $i/$round',
  'episode_name': 'حلقة ${round + 1}', 'episode_number': round + 1,
  'poster_uri': _small,
  'tags': [i == 0 && round == 0 ? 'Ecchi' : 'Drama'],
};
Map<String, dynamic> _tail() => {'objectID': 'episode-alias-tail', 'anime_id': 'alias-fill', 'name': 'Alias tail', 'episode_name': 'حلقة 4', 'episode_number': 4, 'poster_uri': _small, 'tags': ['Drama']};
Map<String, dynamic> _poster(String document) {
  final id = document.split('/').last;
  return {'found': {'name': document, 'fields': FirestoreValueCodec.encodeFields({'poster': {'large': _large(id), 'medium': _small}, 'cover_uri': _banner(id)})}};
}

class _Fixture {
  _Fixture({this.denyFirst = false, this.hold = false}) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(dio, _Settings(), isEcchiHidden: () => hideEcchi);
  }
  final bool denyFirst;
  final bool hold;
  bool hideEcchi = false;
  final started = Completer<void>();
  final release = Completer<void>();
  final batches = <List<String>>[];
  final pages = <int>[];
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;
  int get applications => provider.debugRecentPosterApplications;

  ResponseBody _wire(Object body, {int status = 200}) => ResponseBody.fromString(jsonEncode(body), status,
    headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});

  Future<ResponseBody> _respond(RequestOptions request) async {
    expect(request.headers['Authorization'], isNull);
    if (request.uri.host == 'firestore.googleapis.com') {
      if (request.uri.path.endsWith('/Settings/constants')) {
        expect(request.method, 'GET');
        return _wire({'fields': FirestoreValueCodec.encodeFields({'search_settings': {'app_id': 'SYNTHAPP1', 'api_key': 'SYNTHKEY1', 'is_search_active': true}})});
      }
      if (request.uri.path.endsWith('/Settings/home_sections2')) {
        expect(request.method, 'GET');
        return _wire({'fields': FirestoreValueCodec.encodeFields({'sections': [{'title': _title, 'type': 'recent', 'index_name': 'recent', 'hits_per_page': 10, 'enabled': true, 'order': 1}]})});
      }
      expect(request.uri.path, endsWith(':batchGet'));
      expect(request.method, 'POST');
      expect(request.responseType, ResponseType.plain);
      final data = request.data as Map<String, dynamic>;
      expect(data['mask'], {'fieldPaths': ['poster', 'poster_uri', 'cover_uri']});
      final docs = (data['documents'] as List<dynamic>).cast<String>();
      batches.add(docs);
      if (!started.isCompleted) {
        started.complete();
        if (hold) await release.future;
        if (denyFirst) return _wire({'error': {'code': 403, 'status': 'PERMISSION_DENIED'}}, status: 403);
      }
      return firestoreNdjson([for (final doc in docs.reversed) _poster(doc), {'readTime': '2026-01-01T00:00:00Z'}]);
    }
    expect(request.uri.host, 'synthapp1-dsn.algolia.net');
    expect(request.uri.path, endsWith('/indexes/recent/query'));
    expect(request.method, 'POST');
    expect(request.headers['X-Algolia-Application-Id'], 'SYNTHAPP1');
    expect(request.headers['X-Algolia-API-Key'], 'SYNTHKEY1');
    final params = Uri.splitQueryString((request.data as Map<String, dynamic>)['params'] as String);
    expect(params['hitsPerPage'], '200');
    expect(params['query'], '');
    expect(params['attributesToHighlight'], '[]');
    expect(jsonDecode(params['attributesToRetrieve']!), containsAll(['anime_id', 'poster_uri', 'tags']));
    final page = int.parse(params['page']!);
    pages.add(page);
    return _wire({'hits': page == 0 ? [for (var round = 0; round < 10; round++) for (var i = 0; i < 20; i++) _row(i, round)] : [_tail()], 'nbPages': 2});
  }
}

List<Map<String, dynamic>> _json(Iterable<MultimediaItem> items) => items.map((item) => item.toJson()).toList();
List<String> _expectedDocs() => [for (var i = 0; i < 20; i++) '${_prefix}show-$i', '${_prefix}alias-fill'];
void _checkFirstPage(List<MultimediaItem> items, {required bool hideEcchi, bool hydrated = true}) {
  final ids = [for (var i = hideEcchi ? 1 : 0; i < 20; i++) i];
  expect(items.map((item) => item.title), [for (final i in ids) 'First title $i']);
  expect(items.map((item) => item.url), [for (final i in ids) 'https://animewitcher.com/watch/show-$i']);
  expect(items.map((item) => item.posterUrl), [for (final i in ids) hydrated ? _large('show-$i') : _small]);
  expect(items.map((item) => item.fullPosterUrl), [for (final i in ids) hydrated ? _large('show-$i') : _small]);
  expect(items.map((item) => item.bannerUrl), [for (final i in ids) hydrated ? _banner('show-$i') : '']);
  expect(items.map((item) => item.episodeBadge), everyElement('حلقة 1'));
  expect(items.map((item) => item.catalogEpisodeNumber), everyElement(1));
}

void main() {
  test('HQ Recent mutates only retained poster rows, preserving raw request scope and live first-wins filtering', () async {
    final f = _Fixture(hold: true);
    addTearDown(f.dio.close);
    final pending = f.provider.getHomeSectionPage(_title, limit: 200);
    await f.started.future.timeout(const Duration(seconds: 5));
    try {
      expect(f.batches.single, _expectedDocs());
      f.hideEcchi = true;
    } finally {
      f.release.complete();
    }
    final hidden = await pending;
    _checkFirstPage(hidden.items, hideEcchi: true);
    expect(hidden.nextOffset, 200);
    expect(hidden.hasMore, isTrue);
    final coldWork = f.applications;
    expect(coldWork, _stock ? 200 : 20);
    expect(f.adapter.requests, hasLength(4));
    f.hideEcchi = false;
    final warm = await f.provider.getHomeSectionPage(_title, limit: 200);
    _checkFirstPage(warm.items, hideEcchi: false);
    expect(_json(hidden.items), _json(warm.items.skip(1)));
    expect(warm.nextOffset, 200);
    expect(warm.hasMore, isTrue);
    final warmWork = f.applications - coldWork;
    expect(warmWork, _stock ? 200 : 20);
    expect(f.batches, hasLength(1));
    expect(f.adapter.requests, hasLength(5));
    final tail = await f.provider.getHomeSectionPage(_title, offset: 200, limit: 200);
    expect(tail.items.single.title, 'Alias tail');
    expect(tail.items.single.url, 'https://animewitcher.com/watch/alias-fill');
    expect(tail.items.single.posterUrl, _large('alias-fill'));
    expect(tail.nextOffset, 400);
    expect(tail.hasMore, isFalse);
    expect(f.batches, hasLength(1));
    expect(f.adapter.requests, hasLength(6));
    expect(f.pages, [0, 0, 1]);
    expect(f.applications, coldWork + warmWork + 1);
    final digest = sha256.convert(utf8.encode(jsonEncode([_json(hidden.items), _json(warm.items), _json(tail.items)])));
    debugPrintSynchronously('RECENT_POSTER_PROJECTION stock=$_stock cold_applied=$coldWork warm_applied=$warmWork requests=${f.adapter.requests.length} json_sha=$digest');
  });

  test('failed poster batch remains retryable, including discarded-only IDs', () async {
    final f = _Fixture(denyFirst: true);
    addTearDown(f.dio.close);
    final failed = await f.provider.getHomeSectionPage(_title, limit: 200);
    _checkFirstPage(failed.items, hideEcchi: false, hydrated: false);
    expect(f.applications, 0);
    expect(f.batches.single, _expectedDocs());
    final retry = await f.provider.getHomeSectionPage(_title, limit: 200);
    _checkFirstPage(retry.items, hideEcchi: false);
    expect(f.applications, _stock ? 200 : 20);
    expect(f.batches, [_expectedDocs(), _expectedDocs()]);
    expect(f.adapter.requests, hasLength(6));
  });
}
