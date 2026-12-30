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

const _stock = bool.fromEnvironment('AW_EPISODE_ROUTE_PREFIX_STOCK');
const _animeId = 'انمي + % show';
const _aliasId = ' $_animeId ';
const _token = 'next + / %';
const _count = 600;
const _prefix = 'projects/animewitcher-1c66d/databases/(default)/documents/anime_list/$_animeId/episodes/';
String _url(String id) => 'https://animewitcher.com/watch/${Uri.encodeComponent(id)}';
String _recordId(int i) => 'حلقة $i + % |';
String _watch(String route, String id) => '${Uri.encodeComponent(route)}|${Uri.encodeComponent(id)}';
String _nativeImage(int i) => 'https://fixture.invalid/native-$i.webp';
String _artImage(int i) => 'https://fixture.invalid/art-$i.webp';
String _label(int i) => i == _count ? 'الحلقة $i والأخيرة' : 'الحلقة $i';

class _Storage extends MemoryStorageService {
  bool enabled = false;
  @override
  bool isEpisodeImagesFromAniZipEnabled() => enabled;
}

Map<String, dynamic> _episode(int i, {bool duplicate = false}) => {
  'name': '$_prefix${duplicate ? 'duplicate-document' : _recordId(i)}',
  'fields': FirestoreValueCodec.encodeFields({
    'doc_id': _recordId(i), 'episode_number': i, 'sort_order': i,
    'name': _label(i), 'title_en': duplicate ? 'Wrong duplicate' : 'Story $i',
    'thumb_uri': _nativeImage(i), 'filler': i % 17 == 0,
  }),
};
Map<String, dynamic> _movie(String id, String label, int order) => {
  'name': '$_prefix$id', 'fields': FirestoreValueCodec.encodeFields({
    'doc_id': id, 'episode_number': 0, 'sort_order': order,
    'name': label, 'thumb_uri': 'https://fixture.invalid/$id.webp',
  }),
};

List<Episode> _expected(String route, {bool art = false}) => [
  for (var i = 1; i <= _count; i++) Episode(
    name: 'Story $i', url: _watch(route, _recordId(i)), season: 1, episode: i,
    posterUrl: art ? _artImage(i) : _nativeImage(i),
    isFiller: i % 17 == 0, isFinal: i == _count, serverName: _label(i), serverNumber: '$i',
  ),
  Episode(name: '', url: _watch(route, 'movie-sub'), season: 1, episode: 0,
    posterUrl: 'https://fixture.invalid/movie-sub.webp', serverName: 'مترجم', serverNumber: '0', dubStatus: DubStatus.subbed),
  Episode(name: '', url: _watch(route, 'movie-dub'), season: 1, episode: 0,
    posterUrl: 'https://fixture.invalid/movie-dub.webp', serverName: 'مدبلج', serverNumber: '0', dubStatus: DubStatus.dubbed),
];
List<Map<String, dynamic>> _json(Iterable<Episode> rows) => rows.map((row) => row.toJson()).toList();

class _Fixture {
  _Fixture({this.empty = false}) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(dio, SettingsRepository(storage), algoliaSearchApiKey: '');
  }
  final bool empty;
  final storage = _Storage();
  final trace = <String>[];
  final masks = <List<String>>[];
  String mapping = 'missing';
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;
  int get encodes => provider.debugEpisodeAnimeIdEncodes;

  ResponseBody _wire(Object body, {int status = 200}) => ResponseBody.fromString(jsonEncode(body), status,
    headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});
  ResponseBody _respond(RequestOptions request) {
    expect(request.method, 'GET');
    expect(request.headers['Authorization'], isNull);
    expect(request.headers['Accept'], 'application/json');
    final uri = request.uri;
    if (uri.host == 'api.ani.zip') {
      expect(uri.path, '/mappings');
      expect(uri.queryParameters, {'mal_id': '425'});
      trace.add('anizip-$mapping');
      if (mapping == 'failed') return _wire({'message': 'Fixture error'}, status: 503);
      if (mapping == 'missing') return _wire({'episodes': <String, dynamic>{}});
      return _wire({'mappings': {'mal_id': 425}, 'episodes': {for (var i = 1; i <= _count; i++) '$i': {'image': _artImage(i)}}});
    }
    expect(uri.host, 'firestore.googleapis.com');
    final segments = uri.pathSegments;
    if (uri.path.endsWith('/Settings/constants')) {
      trace.add('constants');
      return _wire({'fields': FirestoreValueCodec.encodeFields({'search_settings': {'is_search_active': false}})});
    }
    if (segments.last == 'episodes') {
      expect(segments[segments.length - 2], _animeId);
      expect(uri.queryParameters['pageSize'], '1000');
      final mask = uri.queryParametersAll['mask.fieldPaths']!;
      masks.add(mask);
      expect(mask, containsAll(['doc_id', 'episode_number', 'title_en', 'intro']));
      final token = uri.queryParameters['pageToken'];
      trace.add(token == null ? 'episodes-first' : 'episodes-next');
      if (empty) return _wire({'documents': <Object?>[]});
      if (token == null) {
        return _wire({'documents': [for (var i = 1; i <= 300; i++) _episode(i)], 'nextPageToken': _token});
      }
      expect(token, _token);
      return _wire({'documents': [for (var i = 301; i <= _count; i++) _episode(i), _episode(17, duplicate: true), _movie('movie-sub', 'مترجم', _count + 1), _movie('movie-dub', 'مدبلج', _count + 2)]});
    }
    if (uri.path.endsWith('/episodes_summery/summery')) {
      expect(empty, isTrue);
      trace.add('summary');
      return _wire({'fields': <String, dynamic>{}});
    }
    expect(segments.last, _animeId);
    expect(segments[segments.length - 2], 'anime_list');
    trace.add('details');
    return _wire({'fields': FirestoreValueCodec.encodeFields({'name': 'Fixture show', 'mal_id': '425'})});
  }
}

Future<List<Episode>> _pass(_Fixture f, Future<List<Episode>> Function() read, String route, {bool art = false}) async {
  final before = f.encodes;
  final rows = await read();
  expect(_json(rows), _json(_expected(route, art: art)));
  expect(f.encodes - before, _stock ? _count + 2 : 1);
  return rows;
}

void main() {
  test('native list and metadata reuse one exact route prefix without changing record IDs, fallback, or network/cache', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final p = f.provider;
    final base = await _pass(f, () => p.getEpisodes(_url(_animeId)), _animeId);
    expect(f.trace, ['episodes-first', 'episodes-next']);
    expect(f.masks.first, f.masks.last);
    expect(base, hasLength(_count + 2));
    expect(() => base.add(base.first), throwsUnsupportedError);
    // Cache keys trim the anime ID, but playback URLs must keep the exact
    // decoded route spelling supplied by each caller (including whitespace).
    final alias = await _pass(f, () => p.getEpisodes(_url(_aliasId)), _aliasId);
    expect(alias.first.url, startsWith('${Uri.encodeComponent(_aliasId)}|'));
    expect(f.trace, hasLength(2));
    final disabledAlias = await _pass(f, () => p.getEpisodeMetadata(_url(_aliasId)), _aliasId);
    expect(_json(disabledAlias), _json(alias));
    expect(() => disabledAlias.add(disabledAlias.first), throwsUnsupportedError);
    expect(f.trace, ['episodes-first', 'episodes-next', 'constants', 'details']);
    f.storage.enabled = true;
    final missing = await _pass(f, () => p.getEpisodeMetadata(_url(_animeId)), _animeId);
    expect(_json(missing), _json(base));
    f.mapping = 'art';
    final enriched = await _pass(f, () => p.getEpisodeMetadata(_url(_aliasId)), _aliasId, art: true);
    // Enriched response was growable in stock; retain this ownership shape.
    enriched.add(enriched.first);
    expect(enriched, hasLength(_count + 3));
    enriched.removeLast();
    expect(_json(alias), _json(disabledAlias));
    f.mapping = 'failed';
    final failed = await _pass(f, () => p.getEpisodeMetadata(_url(_animeId)), _animeId);
    expect(_json(failed), _json(base));
    f.storage.enabled = false;
    final disabled = await _pass(f, () => p.getEpisodeMetadata(_url(_animeId)), _animeId);
    expect(_json(disabled), _json(base));
    expect(identical(disabled.first, base.first), isFalse);
    expect(f.trace, ['episodes-first', 'episodes-next', 'constants', 'details', 'anizip-missing', 'anizip-art', 'anizip-failed']);
    expect(f.encodes, _stock ? 7 * (_count + 2) : 7);
    final digest = sha256.convert(utf8.encode(jsonEncode([_json(base), _json(alias), _json(disabledAlias), _json(missing), _json(enriched), _json(failed), _json(disabled)])));
    debugPrintSynchronously('EPISODE_ROUTE_PREFIX stock=$_stock rows_per_list=${_count + 2} lists=7 anime_id_encodes=${f.encodes} requests=${f.trace.length} json_sha=$digest');
  });

  test('empty and invalid native routes never encode an anime prefix', () async {
    final f = _Fixture(empty: true);
    addTearDown(f.dio.close);
    final p = f.provider;
    final empty = await p.getEpisodes(_url(_animeId));
    expect(empty, isEmpty);
    expect(() => empty.add(Episode(name: 'unused', url: 'unused')), throwsUnsupportedError);
    f.storage.enabled = true;
    expect(await p.getEpisodeMetadata(_url(_animeId)), isEmpty);
    await expectLater(p.getEpisodes('https://animewitcher.com'), throwsStateError);
    expect(await p.getEpisodeMetadata('https://animewitcher.com'), isEmpty);
    expect(f.encodes, 0);
    expect(f.trace, ['episodes-first', 'summary', 'constants', 'details']);
  });
}
