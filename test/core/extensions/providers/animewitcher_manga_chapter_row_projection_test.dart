import 'dart:collection';
import 'dart:convert';

import 'package:animewitcher/core/account/firestore_rest_client.dart'
    show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_MANGA_CHAPTER_ROW_COPY_STOCK');
const _root = 'projects/animewitcher-1c66d/databases/(default)/documents/';
const _date = '2026-01-02T03:04:05Z';
const _manga = 'مانجا + %20 إسقاط';

String _url(String mangaId) =>
    'https://animewitcher.com/manga/${Uri.encodeComponent(mangaId)}';
String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

ResponseBody _wire(Object? body) => ResponseBody.fromString(
  jsonEncode(body),
  200,
  headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
);

Map<String, dynamic> _summary(List<Object?> rows) => {
  'fields': FirestoreValueCodec.encodeFields({'chapters': rows}),
};

Map<String, dynamic> _fields(Map<String, dynamic> values) =>
    FirestoreValueCodec.encodeFields(values);

Map<String, dynamic> _document(
  String mangaId,
  String id,
  Map<String, dynamic> fields,
) => {
  'name': '${_root}manga_list/$mangaId/chapters/$id',
  'fields': _fields(fields),
};

MangaChapter _expected(
  String mangaId,
  String id,
  String name,
  double? number, {
  bool dated = true,
}) => MangaChapter(
  id: id,
  mangaId: mangaId,
  url: '${_url(mangaId)}/chapters/${Uri.encodeComponent(id)}',
  name: name,
  number: number,
  publishedAt: dated ? DateTime.parse(_date) : null,
);

List<Map<String, Object?>> _json(Iterable<MangaChapter> rows) =>
    [for (final row in rows) row.toJson()];

// Only temporary paired jobs expose the original/fallback Map.from counter.
int? _summaryCopies(AnimeWitcherNativeProvider provider) => null;

void _expectCopies(
  AnimeWitcherNativeProvider provider,
  int? before, {
  required int oldCopies,
  required int newCopies,
}) {
  final after = _summaryCopies(provider);
  if (before != null && after != null) {
    expect(after - before, _stock ? oldCopies : newCopies);
  }
}

class _MutatingText {
  _MutatingText(this.text, this.mutate);
  final String text;
  final void Function() mutate;
  int conversions = 0;

  @override
  String toString() {
    conversions++;
    mutate();
    return text;
  }
}

// A custom decoder can supply an unusual typed map whose [] differs from
// its normalizing map()/forEach operations. Use the original normalization
// for both custom query wrappers and the strict summary snapshot.
class _SpoofMap extends MapView<String, dynamic> {
  _SpoofMap(this.backing, this.changedKey, this.spoof)
    : super(backing);
  final Map<String, dynamic> backing;
  final String changedKey;
  final Object? spoof;
  int normalizations = 0;
  int copies = 0;
  int changedReads = 0;

  @override
  dynamic operator [](Object? key) {
    if (key == changedKey) {
      changedReads++;
      return spoof;
    }
    return backing[key];
  }

  @override
  Map<K2, V2> map<K2, V2>(
    MapEntry<K2, V2> Function(String, dynamic) convert,
  ) {
    normalizations++;
    return backing.map(convert);
  }

  @override
  void forEach(void Function(String, dynamic) action) {
    copies++;
    backing.forEach(action);
  }
}

// Exercise the existing geoPointValue legacy/custom normalization branch.
// Its map() is allowed to return a caller-owned plain or custom map.
class _GeoOutput extends MapView<String, dynamic> {
  _GeoOutput(this.result) : super(<String, dynamic>{});
  final Map<String, dynamic> result;
  int maps = 0;

  @override
  Map<K2, V2> map<K2, V2>(
    MapEntry<K2, V2> Function(String, dynamic) convert,
  ) {
    maps++;
    return result as Map<K2, V2>;
  }
}

class _WrongKeyMap extends MapView<String, dynamic> {
  _WrongKeyMap() : super(<String, dynamic>{'doc_id': 'unusable'});
  int copies = 0;

  @override
  void forEach(void Function(String, dynamic) action) {
    copies++;
    final dynamic invoke = action;
    // The strict original Map.from must reject this malformed custom key.
    invoke(7, 'wrong-key');
  }
}

List<dynamic> _summaryWireRows(dynamic data) {
  final root = data as Map<String, dynamic>;
  final fields = root['fields'] as Map<String, dynamic>;
  final chapters = fields['chapters'] as Map<String, dynamic>;
  final array = chapters['arrayValue'] as Map<String, dynamic>;
  return array['values'] as List<dynamic>;
}

class _Fixture {
  _Fixture(this.mangaId, this.respond, {this.inject}) {
    adapter = FirestoreWireAdapter((request) {
      expect(request.uri.host, 'firestore.googleapis.com');
      expect(request.headers['Accept'], 'application/json');
      expect(request.headers['Authorization'], isNull);
      expect(request.uri.query, isEmpty);
      final segments = request.uri.pathSegments;
      if (segments.last == 'summery') {
        expect(request.method, 'GET');
        expect(segments.sublist(segments.length - 4), [
          'manga_list', mangaId, 'chapters_summery', 'summery',
        ]);
        trace.add('summary');
      } else {
        expect(request.method, 'POST');
        expect(segments.sublist(segments.length - 2), [
          'manga_list', '$mangaId:runQuery',
        ]);
        expect(request.data, {
          'structuredQuery': {
            'from': [{'collectionId': 'chapters'}],
          },
        });
        trace.add('collection');
      }
      return _wire(respond(trace.last));
    });
    dio = Dio()..httpClientAdapter = adapter;
    dio.interceptors.add(InterceptorsWrapper(
      onResponse: (response, handler) {
        inject?.call(trace.last, response.data);
        handler.next(response);
      },
    ));
    provider = AnimeWitcherNativeProvider(
      dio,
      SettingsRepository(MemoryStorageService()),
    );
  }

  final String mangaId;
  final Object? Function(String path) respond;
  final void Function(String path, dynamic body)? inject;
  final trace = <String>[];
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;

  String get requestSha => _digest([
    for (final request in adapter.requests)
      {
        'method': request.method,
        'url': request.uri.toString(),
        'accept': request.headers['Accept'],
        'authorization': request.headers['Authorization'],
        'body': request.data,
      },
  ]);
}

void main() {
  test('summary keeps scalar, blank, malformed, custom and mutable rows exact', () async {
    final mangaId = '$_manga mixed-summary';
    final mutable = <String, dynamic>{
      'name': 'Original 3',
      'date': _date,
    };
    final mutatingId = _MutatingText('  legacy-19  ', () {
      mutable['name'] = 'Wrong after stringification 999';
      mutable['date'] = 'changed invalid date';
    });
    mutable['doc_id'] = mutatingId;
    final aliased = _GeoOutput(mutable);
    final custom = _SpoofMap(
      {'doc_id': 'custom-id', 'name': 'Custom 4', 'date': _date},
      'doc_id',
      'wrong-custom-id',
    );
    final customGeo = _GeoOutput(custom);
    final f = _Fixture(
      mangaId,
      (_) => _summary([
        {
          'doc_id': '  17  ',
          'name': '  الفصل 2,5  ',
          'date': null,
          'published_at': _date,
        },
        // Preserve legacy toString and null-only date precedence.
        {
          'doc_id': 18,
          'name': 19,
          'published_at': true,
          'publishedAt': _date,
        },
        {
          'doc_id': 'blank-date',
          'name': 'Special',
          'date': '',
          'publishedAt': _date,
        },
        // The manga summary historically ignores serialized row strings.
        jsonEncode({'doc_id': 'skip-string', 'name': 'Chapter 200'}),
        null,
        <String, dynamic>{},
        {'doc_id': 'placeholder-mutable', 'name': 'Placeholder'},
        {'doc_id': 'placeholder-custom', 'name': 'Placeholder'},
      ]),
      inject: (path, body) {
        expect(path, 'summary');
        final rows = _summaryWireRows(body);
        rows[6] = {'geoPointValue': aliased};
        rows[7] = {'geoPointValue': customGeo};
      },
    );
    addTearDown(f.dio.close);
    final p = f.provider;
    final beforeMaps = p.debugMapNormalizations;
    final beforeCopies = _summaryCopies(p);
    final rows = await p.getMangaChapters(_url(mangaId));
    final actual = _json(rows);
    expect(actual, _json([
      _expected(mangaId, '17', '  الفصل 2,5  ', 2.5),
      _expected(mangaId, '18', '19', 19, dated: false),
      _expected(mangaId, 'blank-date', 'Special', null, dated: false),
      _expected(mangaId, 'legacy-19', 'Original 3', 3),
      _expected(mangaId, 'custom-id', 'Custom 4', 4),
    ]));
    expect(f.trace, ['summary']);
    expect(mutatingId.conversions, 1);
    expect(mutable['name'], 'Wrong after stringification 999');
    expect(aliased.maps, 1);
    expect(customGeo.maps, 1);
    expect(custom.changedReads, 0);
    expect(custom.copies, 1);
    expect(custom.normalizations, 0);
    final maps = p.debugMapNormalizations - beforeMaps;
    expect(maps, 3); // GET root + two intentional geoPointValue maps.
    _expectCopies(p, beforeCopies, oldCopies: 6, newCopies: 3);
    final warm = await p.getMangaChapters('${_url(mangaId)}/');
    expect(_json(warm), actual);
    expect(identical(warm.first, rows.first), isTrue);
    expect(f.trace, ['summary']);
    expect(mutatingId.conversions, 1);
    expect(p.debugMapNormalizations - beforeMaps, maps);
    _expectCopies(p, beforeCopies, oldCopies: 6, newCopies: 3);
    debugPrintSynchronously(
      'MANGA_CHAPTER_ROW_MIXED_SUMMARY stock=$_stock maps=$maps '
      'copies=${_summaryCopies(p)} requests=1 dto_sha=${_digest(actual)} '
      'request_sha=${f.requestSha}',
    );
  });

  test('direct collection retains serialized rows, custom normalization and snapshot order', () async {
    final mangaId = '$_manga mixed-collection';
    final customOuter = _SpoofMap(
      {
        'document': _document(mangaId, 'custom-row', {
          'name': 'Chapter 3',
          'date': _date,
        }),
      },
      'document',
      null,
    );
    final customDocument = _SpoofMap(
      _document(mangaId, 'custom-document', {
        'name': 'Chapter 2',
        'date': _date,
      }),
      'name',
      'Wrong custom document identity',
    );
    final mutableDocument = <String, dynamic>{
      'fields': _fields({'name': 'Original 8', 'date': _date}),
    };
    final mutableName = _MutatingText(
      '${_root}manga_list/$mangaId/chapters/mutating-id',
      () {
        mutableDocument['fields'] = _fields({'name': 'Wrong after 999'});
      },
    );
    mutableDocument['name'] = mutableName;
    final f = _Fixture(
      mangaId,
      (path) => path == 'summary'
          ? _summary([])
          : <Object?>[
              {
                'document': _document(mangaId, 'normal-id', {
                  'doc_id': 'legacy-normal',
                  'name': 'Chapter 5',
                  'date': _date,
                }),
              },
              {'readTime': _date},
              {'document': '[]'},
              jsonEncode({
                'document': jsonEncode(_document(mangaId, 'serialized-id', {
                  'name': 'Chapter 4',
                  'publishedAt': _date,
                })),
              }),
              {'document': 'placeholder-custom-row'},
              {'document': 'placeholder-custom-document'},
              {'document': 'placeholder-mutating-name'},
              {
                'document': {
                  'name': 123,
                  'fields': _fields({'name': 'Numeric 7', 'date': _date}),
                },
              },
              {
                'document': {
                  'fields': _fields({
                    'doc_id': '  fallback-id  ',
                    'name': 'Name without digits',
                    'date': 'invalid',
                    'publishedAt': _date,
                  }),
                },
              },
              null,
              {'document': 17},
            ],
      inject: (path, body) {
        if (path != 'collection') return;
        final rows = body as List<dynamic>;
        rows[4] = customOuter;
        // Keep these deliberately narrower typed wrappers as separate
        // conservative controls; both must take the outer normalization.
        rows[5] = <String, _SpoofMap>{'document': customDocument};
        rows[6] = <String, Map<String, dynamic>>{'document': mutableDocument};
        final plainType = <String, dynamic>{}.runtimeType;
        expect(rows[5], isA<Map<String, dynamic>>());
        expect(rows[6], isA<Map<String, dynamic>>());
        expect(rows[5].runtimeType, isNot(plainType));
        expect(rows[6].runtimeType, isNot(plainType));
      },
    );
    addTearDown(f.dio.close);
    final p = f.provider;
    final beforeMaps = p.debugMapNormalizations;
    final beforeCopies = _summaryCopies(p);
    final rows = await p.getMangaChapters(_url(mangaId));
    final actual = _json(rows);
    expect(actual, _json([
      _expected(mangaId, 'mutating-id', 'Original 8', 8),
      _expected(mangaId, '123', 'Numeric 7', 7),
      _expected(mangaId, 'normal-id', 'Chapter 5', 5),
      _expected(mangaId, 'serialized-id', 'Chapter 4', 4),
      _expected(mangaId, 'custom-row', 'Chapter 3', 3),
      _expected(mangaId, 'custom-document', 'Chapter 2', 2),
      _expected(
        mangaId, 'fallback-id', 'Name without digits', null, dated: false,
      ),
    ]));
    expect(f.trace, ['summary', 'collection']);
    expect(mutableName.conversions, 1);
    expect(mutableDocument['fields'], _fields({'name': 'Wrong after 999'}));
    expect(customOuter.normalizations, 1);
    expect(customDocument.normalizations, 1);
    expect(customOuter.changedReads, 0);
    expect(customDocument.changedReads, 0);
    final maps = p.debugMapNormalizations - beforeMaps;
    // The two narrow wrapper types retain their outer normalization.
    expect(maps, _stock ? 23 : 12);
    _expectCopies(p, beforeCopies, oldCopies: 0, newCopies: 0);
    final warm = await p.getMangaChapters(_url(mangaId));
    expect(_json(warm), actual);
    expect(identical(warm.first, rows.first), isTrue);
    expect(f.trace, ['summary', 'collection']);
    expect(mutableName.conversions, 1);
    expect(p.debugMapNormalizations - beforeMaps, maps);
    debugPrintSynchronously(
      'MANGA_CHAPTER_ROW_MIXED_COLLECTION stock=$_stock maps=$maps '
      'requests=2 dto_sha=${_digest(actual)} request_sha=${f.requestSha}',
    );
  });

  test('malformed custom key still throws; retry recovers without caching failure', () async {
    final mangaId = '$_manga malformed-key';
    final wrongKey = _WrongKeyMap();
    final aliased = _GeoOutput(wrongKey);
    var recovered = false;
    final f = _Fixture(
      mangaId,
      (_) => _summary([
        {'doc_id': 'first-valid', 'name': 'Chapter 1', 'date': _date},
        {'doc_id': 'second-valid', 'name': 'Chapter 2', 'date': _date},
      ]),
      inject: (path, body) {
        expect(path, 'summary');
        if (!recovered) {
          _summaryWireRows(body)[1] = {'geoPointValue': aliased};
        }
      },
    );
    addTearDown(f.dio.close);
    final p = f.provider;
    final beforeCopies = _summaryCopies(p);
    await expectLater(
      p.getMangaChapters(_url(mangaId)),
      throwsA(isA<TypeError>()),
    );
    expect(f.trace, ['summary']);
    expect(wrongKey.copies, 1);
    expect(aliased.maps, 1);
    _expectCopies(p, beforeCopies, oldCopies: 2, newCopies: 1);
    recovered = true;
    final actual = _json(await p.getMangaChapters(_url(mangaId)));
    expect(actual, _json([
      _expected(mangaId, 'first-valid', 'Chapter 1', 1),
      _expected(mangaId, 'second-valid', 'Chapter 2', 2),
    ]));
    expect(f.trace, ['summary', 'summary']);
    _expectCopies(p, beforeCopies, oldCopies: 4, newCopies: 1);
    expect(_json(await p.getMangaChapters(_url(mangaId))), actual);
    expect(f.trace, hasLength(2));
    debugPrintSynchronously(
      'MANGA_CHAPTER_ROW_BAD_KEY_RETRY stock=$_stock requests=2 '
      'dto_sha=${_digest(actual)} request_sha=${f.requestSha}',
    );
  });
}
