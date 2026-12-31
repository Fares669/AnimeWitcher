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

const _stock = bool.fromEnvironment('AW_MANGA_CHAPTER_PREFIX_STOCK');
const _rowCopyStock = _stock || bool.fromEnvironment('AW_MANGA_CHAPTER_ROW_COPY_STOCK');
const _root = 'projects/animewitcher-1c66d/databases/(default)/documents/';
const _count = 1000;
const _date = '2026-01-02T03:04:05Z';
const _arabicId = 'مانجا طويلة للاختبار + %20 حرف آخر % واسم طويل';

String _mangaId(String mode) => '$_arabicId $mode';
String _url(String mangaId) =>
    'https://animewitcher.com/manga/${Uri.encodeComponent(mangaId)}';
String _chapterUrl(String mangaId, String chapterId) =>
    '${_url(mangaId)}/chapters/${Uri.encodeComponent(chapterId)}';
String _chapterId(int n) => 'الفصل $n + %20';
String _name(int n) =>
    n.isEven ? '  الفصل $n,5  ' : 'الفصل $n';
double _number(int n) => n.toDouble() + (n.isEven ? 0.5 : 0.0);

// Only temporary paired jobs wire the actual source encoding counter.
int? _encodes(AnimeWitcherNativeProvider provider) => null;
int? _summaryCopies(AnimeWitcherNativeProvider provider) => null;

void _rowWork(
  AnimeWitcherNativeProvider provider, {
  required int beforeMap,
  required int? beforeSummary,
  required String phase,
  required int oldMaps,
  required int newMaps,
  required int oldSummary,
}) {
  final maps = provider.debugMapNormalizations - beforeMap;
  expect(maps, _rowCopyStock ? oldMaps : newMaps, reason: phase);
  final after = _summaryCopies(provider);
  final copies = beforeSummary == null || after == null
      ? null
      : after - beforeSummary;
  if (copies != null) {
    expect(copies, _rowCopyStock ? oldSummary : 0, reason: phase);
  }
  debugPrintSynchronously(
    'MANGA_CHAPTER_ROW_WORK stock=$_rowCopyStock phase=$phase '
    'maps=$maps summary_copies=$copies',
  );
}


String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

ResponseBody _wire(Object body, {int status = 200}) => ResponseBody.fromString(
  jsonEncode(body),
  status,
  headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
);

List<Map<String, Object?>> _json(Iterable<MangaChapter> rows) =>
    [for (final row in rows) row.toJson()];

List<int> get _summaryOrder => [
  for (var n = 1; n <= _count; n += 2) n,
  for (var n = _count; n >= 2; n -= 2) n,
];

Map<String, dynamic> _baseFields(int n, {required bool direct}) => {
  // Collection identity is its document name; summary identity is doc_id.
  'doc_id': direct ? 'legacy-row-$n' : ' ${_chapterId(n)} ',
  'name': _name(n),
  ...switch (n % 4) {
    0 => {'date': 'invalid date', 'published_at': _date},
    1 => {'date': _date},
    2 => {'published_at': _date},
    _ => {'publishedAt': _date},
  },
};

MangaChapter _baseExpected(String mangaId, int n) => MangaChapter(
  id: _chapterId(n),
  mangaId: mangaId,
  url: _chapterUrl(mangaId, _chapterId(n)),
  name: _name(n),
  number: _number(n),
  publishedAt: n % 4 == 0 ? null : DateTime.parse(_date),
);

const _specialName = '  فـصل خاص  ';
const _unnumberedName = '  خاص &amp; <b>ليلة</b>  ';

List<({String id, Map<String, dynamic> fields})> _extras({
  required bool direct,
}) => [
  (
    id: direct ? 'special + %20' : '1001.25',
    fields: {'doc_id': '1001.25', 'name': _specialName, 'date': _date},
  ),
  (
    id: 'special-no-number',
    fields: {'doc_id': 'special-no-number', 'name': _unnumberedName},
  ),
  (
    id: 'x-low',
    fields: {'doc_id': 'x-low', 'name': 'AAA 1002', 'publishedAt': _date},
  ),
  (
    id: 'x-high',
    fields: {'doc_id': 'x-high', 'name': 'ZZZ 1002', 'published_at': _date},
  ),
];

List<MangaChapter> _extrasExpected(String mangaId, {required bool direct}) => [
  MangaChapter(
    id: direct ? 'special + %20' : '1001.25',
    mangaId: mangaId,
    url: _chapterUrl(mangaId, direct ? 'special + %20' : '1001.25'),
    name: _specialName,
    number: 1001.25,
    publishedAt: DateTime.parse(_date),
  ),
  MangaChapter(
    id: 'special-no-number',
    mangaId: mangaId,
    url: _chapterUrl(mangaId, 'special-no-number'),
    name: _unnumberedName,
  ),
  MangaChapter(
    id: 'x-low',
    mangaId: mangaId,
    url: _chapterUrl(mangaId, 'x-low'),
    name: 'AAA 1002',
    number: 1002,
    publishedAt: DateTime.parse(_date),
  ),
  MangaChapter(
    id: 'x-high',
    mangaId: mangaId,
    url: _chapterUrl(mangaId, 'x-high'),
    name: 'ZZZ 1002',
    number: 1002,
    publishedAt: DateTime.parse(_date),
  ),
];

Map<String, dynamic> _summary(Iterable<Object?> chapters) => {
  'fields': FirestoreValueCodec.encodeFields({'chapters': chapters.toList()}),
};

List<Object?> _invalidSummaryRows() => [
  null,
  17,
  {'name': 'No chapter id'},
  {'doc_id': 'blank-name', 'name': '   '},
  {'doc_id': '', 'name': 'Empty id'},
];

List<Object?> _summaryRows() => [
  ..._invalidSummaryRows(),
  for (final n in _summaryOrder) _baseFields(n, direct: false),
  for (final extra in _extras(direct: false)) extra.fields,
  // Must retain first chapter for duplicate identity, but stock still
  // constructs its URL before the existing seen.add check.
  {'doc_id': _chapterId(7), 'name': 'Duplicate 77777'},
];

Map<String, dynamic> _document(
  String mangaId,
  String id,
  Map<String, dynamic> fields,
) => {
  'document': {
    'name': '${_root}manga_list/$mangaId/chapters/$id',
    'fields': FirestoreValueCodec.encodeFields(fields),
  },
};

List<Object?> _invalidCollectionRows(String mangaId) => [
  {'readTime': '2026-12-29T20:00:00Z'},
  _document(mangaId, 'blank-name', {'doc_id': 'invalid', 'name': '   '}),
  {
    'document': {
      'name': '',
      'fields': FirestoreValueCodec.encodeFields({'name': 'No id'}),
    },
  },
];

List<Object?> _collectionRows(String mangaId) => [
  ..._invalidCollectionRows(mangaId),
  for (var n = 1; n <= _count; n++)
    _document(mangaId, _chapterId(n), _baseFields(n, direct: true)),
  for (final extra in _extras(direct: true))
    _document(mangaId, extra.id, extra.fields),
  _document(mangaId, _chapterId(7), {'doc_id': 'duplicate', 'name': 'Duplicate 77777'}),
];

class _Fixture {
  _Fixture(this.mode) : mangaId = _mangaId(mode) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(
      dio, SettingsRepository(MemoryStorageService()),
    );
  }

  final String mode;
  final String mangaId;
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;
  bool recovered = false;
  final trace = <String>[];

  String get requestDigest => _digest([
    for (final request in adapter.requests)
      {
        'method': request.method,
        'url': request.uri.toString(),
        'accept': request.headers['Accept'],
        'authorization': request.headers['Authorization'],
        'body': request.data,
      },
  ]);

  ResponseBody _respond(RequestOptions request) {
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
      expect(request.uri.toString(), contains(Uri.encodeComponent(mangaId)));
      trace.add('summary');
      if (mode == 'denied' && !recovered) {
        return _wire({'error': {'code': 403}}, status: 403);
      }
      if (mode == 'summary') return _wire(_summary(_summaryRows()));
      if (mode == 'denied' && recovered) {
        return _wire(_summary([
          ..._invalidSummaryRows(), _baseFields(1, direct: false),
        ]));
      }
      return _wire(_summary(_invalidSummaryRows()));
    }

    if (request.path.endsWith(':runQuery')) {
      expect(request.method, 'POST');
      expect(segments.sublist(segments.length - 2), [
        'manga_list', '$mangaId:runQuery',
      ]);
      expect(request.uri.toString(), contains(Uri.encodeComponent(mangaId)));
      expect(request.data, {
        'structuredQuery': {
          'from': [{'collectionId': 'chapters'}],
        },
      });
      trace.add('collection');
      if (mode == 'denied' && !recovered) {
        return _wire({'error': {'code': 403}}, status: 403);
      }
      if (mode == 'collection') return _wire(_collectionRows(mangaId));
      return _wire(_invalidCollectionRows(mangaId));
    }

    expect(request.method, 'GET');
    expect(segments.sublist(segments.length - 2), ['manga_list', mangaId]);
    expect(request.uri.toString(), contains(Uri.encodeComponent(mangaId)));
    trace.add('details');
    if (mode == 'denied' && !recovered) {
      return _wire({'error': {'code': 403}}, status: 403);
    }
    expect(mode, 'empty');
    // No external source link; the existing empty fallback returns safely.
    return _wire({
      'fields': FirestoreValueCodec.encodeFields({'name': 'No source', 'type': 'مانجا'}),
    });
  }
}

void _work(
  _Fixture fixture,
  int? before, {
  required String phase,
  required int oldCalls,
  required int newCalls,
}) {
  final after = _encodes(fixture.provider);
  if (before == null || after == null) return;
  final calls = after - before;
  expect(calls, _stock ? oldCalls : newCalls, reason: phase);
  debugPrintSynchronously(
    'MANGA_CHAPTER_PREFIX_COUNT stock=$_stock phase=$phase prefix_encodes=$calls',
  );
}

void main() {
  test('1004 summary chapters reuse one exact URI prefix in original row order', () async {
    final f = _Fixture('summary');
    addTearDown(f.dio.close);
    final p = f.provider;
    final before = _encodes(p);
    final beforeMap = p.debugMapNormalizations;
    final beforeSummary = _summaryCopies(p);
    final rows = await p.getMangaChapters(_url(f.mangaId));
    final actual = _json(rows);
    expect(actual, _json([
      for (final n in _summaryOrder) _baseExpected(f.mangaId, n),
      ..._extrasExpected(f.mangaId, direct: false),
    ]));
    expect(rows, hasLength(1004));
    expect(f.trace, ['summary']);
    _work(f, before, phase: 'summary', oldCalls: 1005, newCalls: 1);
    _rowWork(
      p, beforeMap: beforeMap, beforeSummary: beforeSummary,
      phase: 'summary', oldMaps: 1, newMaps: 1, oldSummary: 1008,
    );
    expect(() => rows.add(rows.first), throwsUnsupportedError);

    // URI path decoding and cache use the same canonical title ID as stock.
    final alias = ' ${_url(f.mangaId)}/ ';
    final warm = await p.getMangaChapters(alias);
    expect(_json(warm), actual);
    expect(identical(warm.first, rows.first), isTrue);
    expect(f.trace, ['summary']);
    _work(f, before, phase: 'summary_warm', oldCalls: 1005, newCalls: 1);
    _rowWork(
      p, beforeMap: beforeMap, beforeSummary: beforeSummary,
      phase: 'summary_warm', oldMaps: 1, newMaps: 1, oldSummary: 1008,
    );
    debugPrintSynchronously(
      'MANGA_CHAPTER_PREFIX_SUMMARY stock=$_stock rows=${rows.length} '
      'requests=1 json_sha=${_digest(actual)} request_sha=${f.requestDigest}',
    );
  });

  test('1004 collection fallback chapters preserve authoritative document IDs and order', () async {
    final f = _Fixture('collection');
    addTearDown(f.dio.close);
    final p = f.provider;
    final before = _encodes(p);
    final beforeMap = p.debugMapNormalizations;
    final beforeSummary = _summaryCopies(p);
    final rows = await p.getMangaChapters(_url(f.mangaId));
    final actual = _json(rows);
    final extras = _extrasExpected(f.mangaId, direct: true);
    expect(actual, _json([
      // Number ties sort descending by raw name. The canonical document
      // ID still differs from the doc_id used by the number fallback.
      extras[3],
      extras[2],
      extras[0],
      for (var n = _count; n >= 1; n--) _baseExpected(f.mangaId, n),
      extras[1],
    ]));
    expect(rows, hasLength(1004));
    expect(f.trace, ['summary', 'collection']);
    // Invalid summary rows never compute a prefix. The collection creates
    // exactly one on first valid row, despite two independent loaders.
    _work(f, before, phase: 'collection', oldCalls: 1005, newCalls: 1);
    _rowWork(
      p, beforeMap: beforeMap, beforeSummary: beforeSummary,
      phase: 'collection', oldMaps: 2017, newMaps: 1, oldSummary: 3,
    );
    expect(() => rows.add(rows.first), throwsUnsupportedError);
    final warm = await p.getMangaChapters('${_url(f.mangaId)}/');
    expect(_json(warm), actual);
    expect(identical(warm.first, rows.first), isTrue);
    expect(f.trace, ['summary', 'collection']);
    _work(f, before, phase: 'collection_warm', oldCalls: 1005, newCalls: 1);
    _rowWork(
      p, beforeMap: beforeMap, beforeSummary: beforeSummary,
      phase: 'collection_warm', oldMaps: 2017, newMaps: 1, oldSummary: 3,
    );
    debugPrintSynchronously(
      'MANGA_CHAPTER_PREFIX_COLLECTION stock=$_stock rows=${rows.length} '
      'requests=2 json_sha=${_digest(actual)} request_sha=${f.requestDigest}',
    );
  });

  test('invalid URLs and wholly invalid chapter rows never encode a prefix', () async {
    final f = _Fixture('empty');
    addTearDown(f.dio.close);
    final p = f.provider;
    final before = _encodes(p);
    expect(await p.getMangaChapters('https://animewitcher.com/manga'), isEmpty);
    expect(f.trace, isEmpty);
    expect(await p.getMangaChapters(_url(f.mangaId)), isEmpty);
    expect(f.trace, ['summary', 'collection', 'details']);
    _work(f, before, phase: 'empty', oldCalls: 0, newCalls: 0);
    debugPrintSynchronously(
      'MANGA_CHAPTER_PREFIX_EMPTY stock=$_stock requests=3 '
      'json_sha=${_digest(<Object?>[])} request_sha=${f.requestDigest}',
    );
  });

  test('denied catalogue requests retain the exact error and retry', () async {
    final f = _Fixture('denied');
    addTearDown(f.dio.close);
    final p = f.provider;
    final before = _encodes(p);
    await expectLater(
      p.getMangaChapters(_url(f.mangaId)),
      throwsA(isA<StateError>().having(
        (error) => error.message, 'message', 'AnimeWitcher Manga was not found.',
      )),
    );
    expect(f.trace, ['summary', 'collection', 'details']);
    _work(f, before, phase: 'denied', oldCalls: 0, newCalls: 0);
    f.recovered = true;
    final rows = await p.getMangaChapters(_url(f.mangaId));
    final actual = _json(rows);
    expect(actual, [_baseExpected(f.mangaId, 1).toJson()]);
    expect(f.trace, ['summary', 'collection', 'details', 'summary']);
    _work(f, before, phase: 'retry', oldCalls: 1, newCalls: 1);
    expect(_json(await p.getMangaChapters(_url(f.mangaId))), actual);
    expect(f.trace, hasLength(4));
    _work(f, before, phase: 'retry_warm', oldCalls: 1, newCalls: 1);
    debugPrintSynchronously(
      'MANGA_CHAPTER_PREFIX_RETRY stock=$_stock requests=4 '
      'json_sha=${_digest(actual)} request_sha=${f.requestDigest}',
    );
  });
}
