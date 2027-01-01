import 'dart:collection';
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

const _stock = bool.fromEnvironment('AW_ANIZIP_DIRECT_ROW_STOCK');
const _url = 'https://animewitcher.com/watch/fixture-show';
const _root =
    'projects/animewitcher-1c66d/databases/(default)/documents/anime_list/fixture-show/';
const _count = 3000;
const _episodeMask = <String>[
  'doc_id', 'id', 'episode_id', 'name', 'episode_name', 'episodeName',
  'episode_number', 'episodeNumber', 'episode', 'ep', 'number',
  'sortOrder', 'sort_order', 'sort', 'title_translated', 'titleTranslated',
  'title_ar', 'titleAr', 'arabic_title', 'arabicTitle', 'title_en',
  'titleEn', 'title_english', 'titleEnglish', 'english_title',
  'englishTitle', 'episode_title', 'episodeTitle', 'title', 'thumb_uri',
  'image', 'image_url', 'poster', 'filler', 'is_filler', 'isFiller', 'intro',
];

class _Settings extends MemoryStorageService {
  bool enabled = true;
  void Function()? onNextArtworkSample;

  @override
  bool isEpisodeImagesFromAniZipEnabled() {
    final callback = onNextArtworkSample;
    onNextArtworkSample = null;
    callback?.call();
    return enabled;
  }
}

class _CountedMap extends MapView<String, dynamic> {
  _CountedMap(Map<String, dynamic> backing) : super(backing);
  int normalizations = 0;

  @override
  Map<K2, V2> map<K2, V2>(MapEntry<K2, V2> Function(String, dynamic) convert) {
    normalizations++;
    return super.map(convert);
  }
}

String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

ResponseBody _wire(Object body, {int status = 200}) => ResponseBody.fromString(
  jsonEncode(body),
  status,
  headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
);

String _id(int n) => 'ep-${n.toString().padLeft(4, '0')}';
String _label(int n, int count) =>
    'الحلقة $n${n == count ? ' والأخيرة' : ''}';
String _nativePoster(int n) => 'https://fixture.invalid/native-$n.webp';
String _art(int n, int revision) => 'https://fixture.invalid/art-$revision-$n.webp';
String _english(int n) => 'Across the Water $n';

Map<String, dynamic> _document(int n, int count) => {
  'name': '${_root}episodes/${_id(n)}',
  'fields': FirestoreValueCodec.encodeFields({
    'doc_id': _id(n),
    'episode_number': n,
    'sort_order': n,
    'name': _label(n, count),
    'title_translated': {'ar': 'قصة $n &amp; العودة'},
    'thumb_uri': _nativePoster(n),
    'filler': n % 17 == 0,
    if (n % 50 == 0) 'intro': {'1_start': 12, '2_end': 101},
  }),
};

Map<String, dynamic> _mappingRow(
  int n,
  int revision, {
  bool title = true,
}) => {
  'episode': '$n',
  'seasonNumber': 1,
  'episodeNumber': n,
  'absoluteEpisodeNumber': n,
  'image': _art(n, revision),
  if (title) 'title': {'en': _english(n), 'x-jat': 'Mizu no Monogatari $n'},
  'tvdbId': 100000 + n,
  'tvdbShowId': 423,
  'runtime': 24,
  'airdate': '2026-01-02',
  'overview': {'en': 'Long source metadata $n', 'ja': '説明 $n'},
  'anidbEpisodeId': 200000 + n,
  'rating': 8.1,
};

Episode _expectedEpisode(
  int n,
  int count, {
  int? revision,
  bool english = true,
}) => Episode(
  name: 'قصة $n & العودة',
  url: 'fixture-show|${_id(n)}',
  season: 1,
  episode: n,
  posterUrl: revision == null ? _nativePoster(n) : _art(n, revision),
  aniZipEnglishTitle: revision != null && english ? _english(n) : null,
  isFiller: n % 17 == 0,
  isFinal: n == count,
  serverName: _label(n, count),
  serverNumber: '$n',
);

// Display-only English title is intentionally not in Episode.toJson.
List<Map<String, Object?>> _episodeJson(Iterable<Episode> episodes) => [
  for (final episode in episodes)
    {
      'dto': episode.toJson(),
      'aniZipEnglishTitle': episode.aniZipEnglishTitle,
    },
];

class _Fixture {
  _Fixture({this.count = _count, this.mode = 'normal'}) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    dio.interceptors.add(InterceptorsWrapper(onResponse: (response, handler) {
      if (response.statusCode == 200 &&
          response.requestOptions.uri.host == 'api.ani.zip') {
        final payload = response.data as Map<String, dynamic>;
        final episodes = payload['episodes'] as Map<String, dynamic>;
        if (mode != 'legacy') {
          expect(episodes['1'].runtimeType, <String, dynamic>{}.runtimeType);
        }
        if (mode == 'alias' && revision == 0) {
          // Simulate the settings getter reading the live config after
          // lookup but before English-title admission. The old shallow row
          // copy has already captured the absence of title at this point.
          final raw = episodes['1'] as Map<String, dynamic>;
          expect(raw.containsKey('title'), isFalse);
          settings.onNextArtworkSample = () {
            raw['title'] = {'en': _english(1)};
            aliasMutations++;
          };
        } else if (mode == 'custom') {
          lastCustom = _CountedMap(episodes['1'] as Map<String, dynamic>);
          episodes['1'] = lastCustom;
        }
      }
      handler.next(response);
    }));
    provider = AnimeWitcherNativeProvider(
      dio,
      SettingsRepository(settings),
      algoliaSearchApiKey: '',
    );
  }

  final int count;
  final String mode;
  final settings = _Settings();
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;
  int revision = 0;
  int aliasMutations = 0;
  bool rejectMapping = false;
  _CountedMap? lastCustom;

  List<RequestOptions> get mappingRequests =>
      adapter.requests.where((r) => r.uri.host == 'api.ani.zip').toList();

  String get requestDigest => _digest([
    for (final request in adapter.requests)
      {
        'method': request.method,
        'url': request.uri.toString(),
        'accept': request.headers['Accept'],
        'authorization': request.headers['Authorization'],
      },
  ]);

  ResponseBody _respond(RequestOptions request) {
    expect(request.method, 'GET');
    expect(request.headers['Accept'], 'application/json');
    expect(request.headers['Authorization'], isNull);
    final uri = request.uri;
    if (uri.host == 'api.ani.zip') {
      expect(uri.path, '/mappings');
      expect(uri.queryParameters, {'mal_id': '425'});
      if (rejectMapping) return _wire({'error': 'unavailable'}, status: 503);
      return _wire({
        'mappings': {'mal_id': 425},
        'episodes': {
          for (var n = 1; n <= count; n++)
            '$n': mode == 'legacy'
                ? jsonEncode(_mappingRow(n, revision))
                : _mappingRow(n, revision, title: mode != 'alias' || revision != 0),
        },
      });
    }

    expect(uri.host, 'firestore.googleapis.com');
    if (uri.path.endsWith('/Settings/constants')) {
      return _wire({
        'fields': FirestoreValueCodec.encodeFields({
          'search_settings': {'is_search_active': false},
        }),
      });
    }
    if (uri.path.endsWith('/anime_list/fixture-show')) {
      return _wire({
        'fields': FirestoreValueCodec.encodeFields({
          'name': 'Fixture Anime',
          'mal_id': 425,
          'details': {'state': 'مستمر', 'year': 2024},
        }),
      });
    }
    expect(uri.path, endsWith('/anime_list/fixture-show/episodes'));
    expect(uri.queryParameters['pageSize'], '1000');
    expect(uri.queryParametersAll['mask.fieldPaths'], _episodeMask);
    final page = switch (uri.queryParameters['pageToken']) {
      null => 0,
      'next + / % 1' => 1,
      'next + / % 2' => 2,
      _ => throw StateError('Unexpected token'),
    };
    final end = ((page + 1) * 1000).clamp(0, count).toInt();
    return _wire({
      'documents': [
        for (var n = page * 1000 + 1; n <= end; n++) _document(n, count),
      ],
      if (end < count) 'nextPageToken': 'next + / % ${page + 1}',
    });
  }

  Future<void> warm() async {
    final details = await provider.getDetails(_url);
    expect(details.nativeCatalogueIds?.malId, 425);
    final episodes = await provider.getEpisodes(_url);
    expect(_episodeJson(episodes), _episodeJson([
      for (var n = 1; n <= count; n++) _expectedEpisode(n, count),
    ]));
    expect(mappingRequests, isEmpty);
    expect(adapter.requests, hasLength(2 + (count + 999) ~/ 1000));
  }
}

Future<List<Map<String, Object?>>> _normalRead(_Fixture fixture) async {
  final p = fixture.provider;
  final before = p.debugMapNormalizations;
  final rows = await p.getEpisodeMetadata(_url);
  final copies = p.debugMapNormalizations - before;
  expect(copies, _stock ? fixture.count + 3 : 3);
  final actual = _episodeJson(rows);
  expect(actual, _episodeJson([
    for (var n = 1; n <= fixture.count; n++)
      _expectedEpisode(n, fixture.count, revision: fixture.revision),
  ]));
  // The metadata path returns a growable list while getEpisodes stays fixed.
  rows.add(rows.first);
  expect(rows, hasLength(fixture.count + 1));
  rows.removeLast();
  debugPrintSynchronously(
    'ANIZIP_DIRECT_ROW_COUNT stock=$_stock phase=normal-${fixture.revision} '
    'rows=${fixture.count} map_normalizations=$copies',
  );
  return actual;
}

void main() {
  test('3000 exact ordinary AniZip rows reuse read-only maps with independent fresh reads', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    await f.warm();
    expect(f.adapter.requests, hasLength(5));

    final first = await _normalRead(f);
    expect(f.mappingRequests, hasLength(1));
    expect(f.adapter.requests, hasLength(6));
    f.revision = 1;
    final second = await _normalRead(f);
    expect(f.mappingRequests, hasLength(2));
    expect(f.adapter.requests, hasLength(7));
    expect(first.first, isNot(second.first));

    f.settings.enabled = false;
    final beforeDisabled = f.provider.debugMapNormalizations;
    final disabled = await f.provider.getEpisodeMetadata(_url);
    final native = _episodeJson(disabled);
    expect(native, _episodeJson([
      for (var n = 1; n <= _count; n++) _expectedEpisode(n, _count),
    ]));
    expect(f.provider.debugMapNormalizations, beforeDisabled);
    expect(f.adapter.requests, hasLength(7));

    f.settings.enabled = true;
    f.rejectMapping = true;
    final beforeRejected = f.provider.debugMapNormalizations;
    expect(_episodeJson(await f.provider.getEpisodeMetadata(_url)), native);
    expect(f.provider.debugMapNormalizations, beforeRejected);
    expect(f.adapter.requests, hasLength(8));
    expect(f.mappingRequests, hasLength(3));

    f.rejectMapping = false;
    f.revision = 2;
    final retry = await _normalRead(f);
    expect(f.adapter.requests, hasLength(9));
    expect(f.mappingRequests, hasLength(4));
    final intro = await f.provider.getEpisodeIntro('fixture-show|${_id(50)}');
    expect(intro, (start: 12, end: 101));
    expect(f.adapter.requests, hasLength(9));
    final exactIntro = intro!;
    debugPrintSynchronously(
      'ANIZIP_DIRECT_ROW_FIXTURE stock=$_stock rows=$_count mapping_requests=4 '
      'requests=9 json_sha=${_digest([first, second, native, retry, [exactIntro.start, exactIntro.end]])} '
      'request_sha=${f.requestDigest}',
    );
  });

  test('live settings mutation cannot replace an already captured direct title', () async {
    final f = _Fixture(count: 1, mode: 'alias');
    addTearDown(f.dio.close);
    await f.warm();
    final before = f.provider.debugMapNormalizations;
    final first = await f.provider.getEpisodeMetadata(_url);
    final calls = f.provider.debugMapNormalizations - before;
    expect(calls, _stock ? 4 : 3);
    expect(f.aliasMutations, 1);
    // Valid art and verified MAL ID, but no title was in the direct row at
    // the moment of lookup. An alias of the mutable row would wrongly show
    // the live title inserted by the settings getter.
    expect(first.single.posterUrl, _art(1, 0));
    expect(first.single.aniZipEnglishTitle, isNull);
    expect(_episodeJson(first), _episodeJson([
      _expectedEpisode(1, 1, revision: 0, english: false),
    ]));
    expect(f.mappingRequests, hasLength(1));

    f.revision = 1;
    final next = await _normalRead(f);
    expect(f.aliasMutations, 1);
    expect(f.mappingRequests, hasLength(2));
    expect(f.adapter.requests, hasLength(5));
    expect(first.single.aniZipEnglishTitle, isNull);
    debugPrintSynchronously(
      'ANIZIP_DIRECT_ROW_ALIAS stock=$_stock requests=5 map_normalizations=$calls '
      'json_sha=${_digest([_episodeJson(first), next])} request_sha=${f.requestDigest}',
    );
  });

  test('custom typed direct maps keep normalizing with the exact original snapshot', () async {
    final f = _Fixture(count: 1, mode: 'custom');
    addTearDown(f.dio.close);
    await f.warm();
    final before = f.provider.debugMapNormalizations;
    final rows = await f.provider.getEpisodeMetadata(_url);
    final calls = f.provider.debugMapNormalizations - before;
    expect(calls, 4);
    expect(f.lastCustom!.normalizations, 1);
    expect(f.mappingRequests, hasLength(1));
    expect(f.adapter.requests, hasLength(4));
    final actual = _episodeJson(rows);
    expect(actual, _episodeJson([_expectedEpisode(1, 1, revision: 0)]));
    debugPrintSynchronously(
      'ANIZIP_DIRECT_ROW_CUSTOM stock=$_stock requests=4 map_normalizations=$calls '
      'json_sha=${_digest(actual)} request_sha=${f.requestDigest}',
    );
  });

  test('legacy serialized direct row still gives artwork but not a borrowed English title', () async {
    final f = _Fixture(count: 1, mode: 'legacy');
    addTearDown(f.dio.close);
    await f.warm();
    final before = f.provider.debugMapNormalizations;
    final rows = await f.provider.getEpisodeMetadata(_url);
    final calls = f.provider.debugMapNormalizations - before;
    expect(calls, 4);
    expect(f.mappingRequests, hasLength(1));
    expect(f.adapter.requests, hasLength(4));
    final actual = _episodeJson(rows);
    expect(actual, _episodeJson([
      _expectedEpisode(1, 1, revision: 0, english: false),
    ]));
    debugPrintSynchronously(
      'ANIZIP_DIRECT_ROW_LEGACY stock=$_stock requests=4 map_normalizations=$calls '
      'json_sha=${_digest(actual)} request_sha=${f.requestDigest}',
    );
  });
}
