import 'dart:collection';
import 'dart:convert';

import 'package:animewitcher/core/account/animewitcher_character_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart'
    show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_CHARACTER_HIT_MAP_STOCK');
const _query = ' شخصية Character ';
const _configuredApp = '5UIU27G8CZ';
const _configuredKey = 'synthetic-configured-search-only';
const _serviceApp = 'SYNTHAPP1';
const _serviceKey = 'synthetic-service-key';
const _browseApp = 'SYNTHBROWSE1';
const _browseKey = 'synthetic-browse-key';
const _attributes = ['name', 'main_picture', 'likes', 'objectID'];

// Only the temporary pair wires the actual map snapshot attempted by the
// factory. Non-map fields return a const empty map and are not map copies.
int? _copies() => null;

String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

String _id(int n) => n == 5 ? 'char-4' : 'char-$n';
String _name(int n) => '<i>Character</i> $n';
String? _image(int n) =>
    n % 4 == 3 ? 'https://fixture.invalid/char-$n.webp' : null;
int _likes(int n) => switch (n % 4) {
  0 => 0,
  1 => n + 7,
  2 => 0,
  _ => n + 100,
};

Map<String, dynamic> _hit(int n) => {
  if (n == 17) ...{
    // A non-null blank primary ID suppresses the lower alias.
    'objectID': '   ',
    'objectId': 'must-not-recover-blank-id',
  } else if (n % 3 == 0)
    'objectID': '  ${_id(n)}  '
  else if (n % 3 == 1) ...{
    'objectID': null,
    'objectId': '  ${_id(n)}  ',
  } else ...{
    'objectId': null,
    'id': '  ${_id(n)}  ',
  },
  'name': n == 19 ? '   ' : '  ${_name(n)}  ',
  'main_picture': switch (n % 4) {
    0 => '  $animeWitcherMalPlaceholderImage  ',
    1 => '  ',
    2 => null,
    _ => '  ${_image(n)}  ',
  },
  'likes': switch (n % 4) {
    0 => -n,
    1 => 'rank -${n + 7}',
    2 => null,
    _ => n + 100,
  },
  // Unconsumed match metadata is still returned by this unchanged search.
  // The original copy was shallow, and no consumer converts these values.
  '_highlightResult': {
    'name': {
      'value': '<em>Wrong display name</em> $n',
      'matchLevel': 'full',
      'matchedWords': ['Character'],
    },
  },
};

Map<String, dynamic> _model(
  String id,
  String name,
  String? image,
  int likes,
) => {
  'id': id,
  'name': name,
  'image': image,
  'likes': likes,
  'documentPath': 'characters_list/$id',
};

Map<String, dynamic> _legacyHit(AnimeWitcherCharacterHit row) => {
  'id': row.id,
  'name': row.name,
  'image': row.imageUrl,
  'likes': row.likes,
  'documentPath': row.documentPath,
};

List<Map<String, dynamic>> _expected(int start, int count) => [
  for (var i = start; i < start + count; i++)
    if (i != 17 && i != 19)
      _model(_id(i), _name(i), _image(i), _likes(i)),
];

List<Map<String, dynamic>> _expectedActors(
  List<Map<String, dynamic>> rows,
) => [
  for (final row in rows)
    Actor(
      id: row['id'] as String,
      name: row['name'] as String,
      image: row['image'] as String?,
      likes: row['likes'] as int,
    ).toJson(),
];

Map<String, Object?> _typedPage(AnimeWitcherCharacterPage page) => {
  'page': page.page,
  'hasMore': page.hasMore,
  'items': [for (final row in page.items) _legacyHit(row)],
};

Map<String, Object?> _actorPage(ProviderCharacterPage page) => {
  'page': page.page,
  'hasMore': page.hasMore,
  'items': [for (final row in page.items) row.toJson()],
};

class _Fixture {
  _Fixture({required this.configured}) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    dio.interceptors.add(InterceptorsWrapper(
      onResponse: (response, handler) {
        final data = response.data;
        if (response.requestOptions.uri.path.contains('/indexes/characters/') &&
            data is Map && data['hits'] is List) {
          inject?.call(data['hits'] as List<dynamic>);
        }
        handler.next(response);
      },
    ));
    provider = AnimeWitcherNativeProvider(
      dio,
      SettingsRepository(MemoryStorageService()),
      algoliaSearchApiKey: _configuredKey,
    );
  }

  final bool configured;
  bool deny = false;
  List<Object?>? overrideHits;
  void Function(List<dynamic> raw)? inject;
  int settingsReads = 0;
  int browseSettingsReads = 0;
  final catalogSizes = <int>[];
  final responseShas = <String>[];
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;

  String get route => configured ? 'configured_post' : 'service_get';

  ResponseBody _wire(Object? payload, {int status = 200}) {
    final body = jsonEncode(payload);
    responseShas.add(sha256.convert(utf8.encode(body)).toString());
    return ResponseBody.fromString(
      body, status,
      headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
    );
  }

  ResponseBody _respond(RequestOptions request) {
    expect(request.headers['Authorization'], isNull);
    final path = request.uri.path;
    if (path.endsWith('/Settings/constants')) {
      settingsReads++;
      expect(request.method, 'GET');
      expect(request.uri.host, 'firestore.googleapis.com');
      return _wire({
        'fields': FirestoreValueCodec.encodeFields({
          'search_settings': {
            'is_search_active': true,
            if (!configured) 'app_id': _serviceApp,
            if (!configured) 'api_key': _serviceKey,
          },
        }),
      });
    }
    if (path.endsWith('/Settings/search_service')) {
      browseSettingsReads++;
      expect(request.method, 'GET');
      expect(request.uri.host, 'firestore.googleapis.com');
      return _wire({
        'fields': FirestoreValueCodec.encodeFields({
          'is_search_active': true,
          'app_id': _browseApp,
          'browseApiKey': _browseKey,
        }),
      });
    }
    expect(path, anyOf(
      '/1/indexes/characters/browse',
      '/1/indexes/characters/query',
    ));
    final params = request.method == 'GET'
        ? request.uri.queryParameters
        : Uri.splitQueryString((request.data as Map)['params'] as String);
    final searching = params['query']?.isNotEmpty == true;
    final app = searching
        ? (configured ? _configuredApp : _serviceApp)
        : _browseApp;
    final key = searching
        ? (configured ? _configuredKey : _serviceKey)
        : _browseKey;
    expect(request.uri.host, '${app.toLowerCase()}-dsn.algolia.net');
    expect(request.headers['X-Algolia-Application-Id'], app);
    expect(request.headers['X-Algolia-API-Key'], key);
    expect(request.headers['X-Algolia-Agent'],
        'Algolia for Android (3.27.0); Android (13)');
    expect(request.headers['User-Agent'],
        'Algolia for Android (3.27.0); Android (13)');
    expect(request.headers['Accept'], 'application/json');
    expect(request.method, searching && configured ? 'POST' : 'GET');
    expect(path, searching && configured
        ? '/1/indexes/characters/query'
        : '/1/indexes/characters/browse');
    if (request.method == 'POST') {
      expect(request.uri.query, isEmpty);
      expect((request.data as Map).keys, ['params']);
      expect(request.headers['Content-Type'], 'application/json; charset=UTF-8');
    }
    expect(params.keys.toSet(), {
      if (searching) 'query', 'hitsPerPage', 'page', 'attributesToRetrieve',
    });
    expect(params['query'], searching ? _query.trim() : isNull);
    expect(jsonDecode(params['attributesToRetrieve']!), _attributes);
    final page = int.parse(params['page']!);
    final count = int.parse(params['hitsPerPage']!);
    expect(count, searching ? 500 : 20);
    if (searching) expect(page, 0);
    catalogSizes.add(count);
    if (deny) return _wire({'message': 'Synthetic denial'}, status: 403);
    return _wire({
      // Keep legacy string cursor envelopes as supported in stock.
      'page': '$page',
      'nbPages': searching ? '9' : '3',
      'hits': searching && overrideHits != null
          ? overrideHits
          : [
              for (var n = page * count; n < (page + 1) * count; n++)
                _hit(n),
            ],
    });
  }

  String requestSha(int start) => _digest([
    for (final request in adapter.requests.skip(start))
      {
        'method': request.method,
        'url': request.uri.toString(),
        'body': request.data,
        'authorization': request.headers['Authorization'],
        'accept': request.headers['Accept'],
        'contentType': request.headers['Content-Type'],
        'appId': request.headers['X-Algolia-Application-Id'],
        'key': request.headers['X-Algolia-API-Key'],
        'agent': request.headers['X-Algolia-Agent'],
        'ua': request.headers['User-Agent'],
        'connect': request.connectTimeout?.inMilliseconds,
        'send': request.sendTimeout?.inMilliseconds,
        'receive': request.receiveTimeout?.inMilliseconds,
      },
  ]);
}

void _checkCount(int? before, int oldCopies, int newCopies) {
  final after = _copies();
  if (before != null && after != null) {
    expect(after - before, _stock ? oldCopies : newCopies);
  }
}

void _report(
  _Fixture f,
  String phase,
  Object dto, {
  required int start,
  required int? beforeCopies,
  required int oldCopies,
  required int newCopies,
}) {
  _checkCount(beforeCopies, oldCopies, newCopies);
  final after = _copies();
  debugPrintSynchronously(
    'CHARACTER_HIT_WORK stock=$_stock route=${f.route} phase=$phase '
    'map_copies=${beforeCopies == null || after == null ? null : after - beforeCopies} '
    'requests=${f.adapter.requests.length - start} '
    'dto_sha=${_digest(dto)} request_sha=${f.requestSha(start)} '
    'response_sha=${_digest(f.responseShas.skip(start).toList())}',
  );
}

class _MutatingText {
  _MutatingText(this.value, this.mutate);
  final String value;
  final void Function() mutate;
  int conversions = 0;

  @override
  String toString() {
    conversions++;
    mutate();
    return value;
  }
}

class _SpoofMap extends MapView<String, dynamic> {
  _SpoofMap(this.backing) : super(backing);
  final Map<String, dynamic> backing;
  int maps = 0;
  int reads = 0;

  @override
  dynamic operator [](Object? key) {
    if (key == 'name') {
      reads++;
      return 'Wrong nonstandard getter';
    }
    return backing[key];
  }

  @override
  Map<K2, V2> map<K2, V2>(
    MapEntry<K2, V2> Function(String, dynamic) convert,
  ) {
    maps++;
    return backing.map(convert);
  }
}

class _ObjectIDKey {
  int conversions = 0;

  @override
  String toString() {
    conversions++;
    return 'objectID';
  }
}

void main() {
  for (final configured in [false, true]) {
    test('500 real wire hits on ${configured ? 'configured POST' : 'service GET'} retain both model projections', () async {
      final f = _Fixture(configured: configured);
      addTearDown(f.dio.close);
      final p = f.provider;
      final expected = _expected(0, 500);
      expect(expected, hasLength(498));
      final before = _copies();
      final typed = await p.searchCharacters(_query);
      final typedJson = _typedPage(typed);
      expect(typedJson, {'page': 0, 'hasMore': false, 'items': expected});
      expect(typed.items.where((row) => row.id == 'char-4'), hasLength(2));
      expect(typed.items.first.name, '<i>Character</i> 0');
      expect(typed.items.first.imageUrl, isNull);
      expect(typed.items[1].likes, 8);
      expect(f.adapter.requests, hasLength(2));
      _report(f, 'typed_500', typedJson, start: 0, beforeCopies: before,
        oldCopies: 500, newCopies: 0);

      final actorStart = f.adapter.requests.length;
      final actorBefore = _copies();
      final actor = await p.searchCharacterPage(_query);
      final actorJson = _actorPage(actor);
      expect(actorJson, {
        'page': 0, 'hasMore': false, 'items': _expectedActors(expected),
      });
      expect(f.settingsReads, 1);
      expect(f.catalogSizes, [500, 500]);
      expect(f.adapter.requests, hasLength(3));
      _report(f, 'actor_500', actorJson, start: actorStart,
        beforeCopies: actorBefore, oldCopies: 500, newCopies: 0);

      final later = await p.searchCharacterPage(_query, page: 1);
      expect(_actorPage(later), {'page': 1, 'hasMore': false, 'items': []});
      final canceled = CancelToken()..cancel('fixture-canceled');
      await expectLater(
        p.searchCharacterPage(_query, cancelToken: canceled),
        throwsA(predicate((Object error) =>
            error is DioException && CancelToken.isCancel(error))),
      );
      expect(f.adapter.requests, hasLength(3));
      _checkCount(actorBefore, 500, 0);
    });
  }

  test('empty browse keeps distinct browse credentials, page size and cursor semantics', () async {
    final f = _Fixture(configured: true);
    addTearDown(f.dio.close);
    final p = f.provider;
    final before = _copies();
    final first = await p.getCharactersPage(page: -3);
    final firstJson = _typedPage(first);
    expect(firstJson, {
      'page': 0, 'hasMore': true, 'items': _expected(0, 20),
    });
    _report(f, 'browse_first', firstJson, start: 0, beforeCopies: before,
      oldCopies: 20, newCopies: 0);
    final secondBefore = _copies();
    final last = await p.searchCharacterPage('  ', page: 2);
    final lastJson = _actorPage(last);
    expect(lastJson, {
      'page': 2, 'hasMore': false, 'items': _expectedActors(_expected(40, 20)),
    });
    expect(f.browseSettingsReads, 2);
    expect(f.settingsReads, 0);
    expect(f.catalogSizes, [20, 20]);
    expect(f.adapter.requests, hasLength(4));
    _report(f, 'browse_last', lastJson, start: 2, beforeCopies: secondBefore,
      oldCopies: 20, newCopies: 0);
  });

  test('legacy aliases, custom traversal and mutation-coercion preserve the old snapshot', () async {
    final f = _Fixture(configured: false);
    addTearDown(f.dio.close);
    const image = 'https://fixture.invalid/original.webp';
    final rawId = <String, dynamic>{
      'name': 'Before id', 'main_picture': image, 'likes': 21,
    };
    final mutatingId = _MutatingText(' mut-id ', () {
      rawId['name'] = 'Wrong after ID';
      rawId['main_picture'] = 'https://fixture.invalid/wrong.webp';
      rawId['likes'] = 999;
    });
    rawId['objectID'] = mutatingId;
    final rawName = <String, dynamic>{
      'objectID': 'mut-name', 'main_picture': image, 'likes': 22,
    };
    final mutatingName = _MutatingText(' Before name ', () {
      rawName['main_picture'] = 'https://fixture.invalid/wrong.webp';
      rawName['likes'] = 998;
    });
    rawName['name'] = mutatingName;
    final rawPhoto = <String, dynamic>{
      'objectID': 'mut-photo', 'name': 'Photo name', 'likes': 23,
    };
    final mutatingPhoto = _MutatingText(' $image ', () {
      rawPhoto['likes'] = 997;
    });
    rawPhoto['main_picture'] = mutatingPhoto;
    final rawLikes = <String, dynamic>{
      'objectID': 'mut-likes', 'name': 'Likes name', 'main_picture': image,
    };
    final mutatingLikes = _MutatingText('rank -55', () {
      rawLikes['name'] = 'Wrong after likes';
    });
    rawLikes['likes'] = mutatingLikes;
    final custom = _SpoofMap({
      'objectID': 'custom', 'name': 'Normalized name',
      'main_picture': image, 'likes': 'votes 12',
    });
    final collidingKey = _ObjectIDKey();
    final collision = <Object?, Object?>{
      'objectID': 'discarded',
      collidingKey: 'collision-final',
      'name': 'Collision name',
      'likes': 9,
    };
    final narrower = <String, String>{
      'objectID': 'narrower', 'name': 'Narrower map', 'likes': '1',
    };
    expect(narrower.runtimeType, isNot(<String, dynamic>{}.runtimeType));

    // Normal ordinary decoded raw entries alongside local injected controls.
    f.overrideHits = [
      _hit(3), // 0 canonical
      {'objectID': 123, 'name': 'Numeric ID', 'likes': 4.75}, // 1 fallback
      {'objectID': 'bool-name', 'name': true, 'likes': 'rank -12'}, // 2
      {'objectID': 'placeholder-id', 'name': 'Placeholder'}, // 3
      {'objectID': 'placeholder-name', 'name': 'Placeholder'}, // 4
      {'objectID': 'placeholder-photo', 'name': 'Placeholder'}, // 5
      {'objectID': 'placeholder-likes', 'name': 'Placeholder'}, // 6
      {'objectID': 'placeholder-custom', 'name': 'Placeholder'}, // 7
      {'objectID': 'placeholder-collision', 'name': 'Placeholder'}, // 8
      jsonEncode({'objectID': 'skip-string', 'name': 'Skip'}), // 9 non-map
      null, // 10 non-map
      {'objectID': 'nested-name', 'name': ['a', 'b']}, // 11 fallback
      {'objectID': '  ', 'objectId': 'skip-blank', 'name': 'Blank'}, // 12
      {
        'objectID': 'placeholder',
        'name': 'Placeholder',
        'main_picture': animeWitcherMalPlaceholderImage,
        'likes': null,
      }, // 13 canonical
      {'objectID': 'placeholder-narrower', 'name': 'Placeholder'}, // 14
    ];
    f.inject = (rows) {
      rows[3] = rawId;
      rows[4] = rawName;
      rows[5] = rawPhoto;
      rows[6] = rawLikes;
      rows[7] = custom;
      rows[8] = collision;
      rows[14] = narrower;
    };
    final p = f.provider;
    final before = _copies();
    final page = await p.searchCharacters(_query);
    final actual = _typedPage(page);
    expect(actual, {
      'page': 0,
      'hasMore': false,
      'items': [
        _model('char-3', _name(3), _image(3), _likes(3)),
        _model('123', 'Numeric ID', null, 4),
        _model('bool-name', 'true', null, 12),
        _model('mut-id', 'Before id', image, 21),
        _model('mut-name', 'Before name', image, 22),
        _model('mut-photo', 'Photo name', image, 23),
        _model('mut-likes', 'Likes name', image, 55),
        _model('custom', 'Normalized name', image, 12),
        _model('collision-final', 'Collision name', null, 9),
        _model('nested-name', '[a, b]', null, 0),
        _model('placeholder', 'Placeholder', null, 0),
        _model('narrower', 'Narrower map', null, 1),
      ],
    });
    expect(custom.maps, 1);
    expect(custom.reads, 0);
    expect(collidingKey.conversions, 1);
    expect(mutatingId.conversions, 1);
    expect(mutatingName.conversions, 1);
    expect(mutatingPhoto.conversions, 1);
    expect(mutatingLikes.conversions, 1);
    expect(rawId['name'], 'Wrong after ID');
    expect(rawName['likes'], 998);
    expect(rawPhoto['likes'], 997);
    expect(rawLikes['name'], 'Wrong after likes');
    // Returned model is scalar and independent of the original raw maps.
    rawId['name'] = 'Changed again';
    custom.backing['name'] = 'Changed custom after parse';
    expect(_typedPage(page), actual);
    expect(f.adapter.requests, hasLength(2));
    _report(f, 'mixed', actual, start: 0, beforeCopies: before,
      oldCopies: 13, newCopies: 10);
  });

  test('nonfinite likes still throws at original projection, denial/retry stays uncached', () async {
    final f = _Fixture(configured: true);
    addTearDown(f.dio.close);
    f.overrideHits = [_hit(0), _hit(1)];
    var malformed = true;
    f.inject = (rows) {
      if (malformed) {
        (rows[1] as Map<String, dynamic>)['likes'] = double.infinity;
      }
    };
    final p = f.provider;
    final before = _copies();
    await expectLater(p.searchCharacters(_query), throwsUnsupportedError);
    expect(f.adapter.requests, hasLength(2));
    _report(f, 'nonfinite_error', {'error': 'UnsupportedError'},
      start: 0, beforeCopies: before, oldCopies: 2, newCopies: 1);

    malformed = false;
    f.deny = true;
    final deniedBefore = _copies();
    await expectLater(
      p.searchCharacters(_query),
      throwsA(isA<StateError>().having(
        (error) => error.message, 'message',
        'AnimeWitcher catalog request failed.',
      )),
    );
    expect(f.adapter.requests, hasLength(3));
    _report(f, 'denied', {'error': 'AnimeWitcher catalog request failed.'},
      start: 2, beforeCopies: deniedBefore, oldCopies: 0, newCopies: 0);

    f.deny = false;
    final retryBefore = _copies();
    final page = await p.searchCharacterPage(_query);
    final actual = _actorPage(page);
    expect(actual, {
      'page': 0, 'hasMore': false, 'items': _expectedActors(_expected(0, 2)),
    });
    expect(f.adapter.requests, hasLength(4));
    expect(f.settingsReads, 1);
    expect(f.catalogSizes, [500, 500, 500]);
    _report(f, 'retry', actual, start: 3, beforeCopies: retryBefore,
      oldCopies: 2, newCopies: 0);
  });
}
