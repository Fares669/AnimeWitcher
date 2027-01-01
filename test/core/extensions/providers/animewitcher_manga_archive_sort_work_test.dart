import 'dart:convert';

import 'package:animewitcher/core/account/firestore_rest_client.dart'
    show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_manga_mapping.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_MANGA_ARCHIVE_SORT_STOCK');
const _mangaId = 'mixed-archive';
const _url = 'https://animewitcher.com/manga/$_mangaId';
const _slug = 'manga-mixed';
const _source = 'https://mangalik.net/manga/$_slug/';
const _sourcePath = '/manga/$_slug/';
const _archiveHost = 'manga-leko.net';
const _archive = '/tag/$_slug/';
const _mirrors = [
  'mangalik.net', 'manga-leko.net', 'lekmanga.online',
  'like-manga.net', 'manga-leko.site', 'manga-leko.site',
];

typedef _Work = ({
  int pageSorts,
  int pageRows,
  int pageComparisons,
  int finalSorts,
  int finalRows,
  int finalComparisons,
});

// Actual temporary paired source probes only; no permanent debug seam.
_Work? _counts(AnimeWitcherNativeProvider? provider) => null;

String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

String _repeat(String value, int n) => List<String>.filled(n, value).join();

String _path(int page) => page == 1 ? _archive : '${_archive}page/$page/';

String _chapterId(String suffix) => '$_slug-$suffix';

class _Input {
  const _Input(this.suffix, this.label, this.number);
  final String suffix;
  final String label;
  final double number;

  String get id => _chapterId(suffix);
  String get anchor => '<a href="/$id/">$label</a>';
  MangaChapter get expected => MangaChapter(
    id: id,
    mangaId: _mangaId,
    url: 'https://$_archiveHost/$id/',
    name: label,
    number: number,
  );
}

final _overflow = _repeat('9', 400);
final _overflowAgain = _repeat('8', 400);
final _underflow = '0.${_repeat('0', 400)}1';

List<_Input> _pageRows(int page) => switch (page) {
  1 => [
    const _Input('zero', 'First zero الفصل 0', 0),
    const _Input('ten', 'Ten الفصل 10,25', 10.25),
    const _Input('one', 'One الفصل 1.0', 1),
    _Input('overflow', 'Overflow الفصل $_overflow', double.infinity),
    const _Input('three', 'Three الفصل 3', 3),
    const _Input('one-duplicate', 'Duplicate الفصل 01', 1),
    const _Input('zero-negative', 'Duplicate الفصل -0 مترجم', 0),
    _Input('zero-underflow', 'Duplicate الفصل $_underflow', 0),
    _Input('overflow-duplicate', 'Duplicate الفصل $_overflowAgain', double.infinity),
    const _Input('three-duplicate', 'Duplicate الفصل 3.00', 3),
  ],
  2 => [
    const _Input('two-half', 'Two half الفصل 2,5', 2.5),
    const _Input('later-ten', 'Reissued الفصل 10.250', 10.25),
    const _Input('later-zero', 'Reissued الفصل 0', 0),
    const _Input('five', 'Five الفصل 5', 5),
    const _Input('later-one', 'Reissued الفصل 1', 1),
    _Input('later-overflow', 'Reissued الفصل $_overflowAgain', double.infinity),
    const _Input('two-point-zero-five', 'Two small الفصل 2.05', 2.05),
    const _Input('two-half-duplicate', 'Duplicate الفصل 02.500', 2.5),
  ],
  3 => [
    const _Input('nine', 'Nine الفصل 9', 9),
    const _Input('later-two-half', 'Reissued الفصل 2.50', 2.5),
    const _Input('four', 'Four الفصل 4.125', 4.125),
    const _Input('later-zero-three', 'Reissued الفصل 0.0', 0),
    const _Input('twelve', 'Twelve الفصل 12', 12),
    const _Input('nine-duplicate', 'Duplicate الفصل 9.00', 9),
  ],
  _ => throw StateError('Unexpected page'),
};

String _body(int page) => '''
<main>
${_pageRows(page).map((row) => row.anchor).join('\n')}
<a href="/other-title-999/">Unrelated الفصل 999</a>
<a href="https://foreign.fixture.invalid/$_slug-999/">Foreign الفصل 999</a>
<a href="/$_slug-no-number/">No numeric label</a>
<a href="/$_slug-nan/">Story الفصل NaN</a>
<a href="/$_slug-empty/"><b></b></a>
<a href="">No href الفصل 999</a>
${page < 3 ? '<a rel="next" href="${_path(page + 1)}">Next</a>' : ''}
</main>
''';

List<Map<String, Object?>> _json(Iterable<MangaChapter> rows) => [
  for (final row in rows)
    {
      ...row.toJson(),
      // JSON cannot encode infinity; preserve its exact nonfinite spelling
      // for a deterministic full DTO digest. Finite values remain numeric.
      if (row.number != null && !row.number!.isFinite)
        'number': row.number!.toString(),
    },
];

int _compare(MangaChapter a, MangaChapter b) =>
    (b.number ?? -1).compareTo(a.number ?? -1);

({List<MangaChapter> rows, _Work work}) _oracle(
  int pageCount, {
  required bool sortPages,
}) {
  final global = <String, MangaChapter>{};
  var localSorts = 0;
  var localRows = 0;
  var localComparisons = 0;
  for (var page = 1; page <= pageCount; page++) {
    // Independent explicit expected chapter rows, not reconstructed parser.
    final seen = <String>{};
    final unique = <MangaChapter>[
      for (final raw in _pageRows(page))
        if (seen.add(raw.number.toString())) raw.expected,
    ];
    if (sortPages) {
      localSorts++;
      localRows += unique.length;
      unique.sort((a, b) {
        localComparisons++;
        return _compare(a, b);
      });
    }
    for (final row in unique) {
      global.putIfAbsent(row.number!.toString(), () => row);
    }
  }
  var finalComparisons = 0;
  final rows = global.values.toList()
    ..sort((a, b) {
      finalComparisons++;
      return _compare(a, b);
    });
  return (
    rows: rows,
    work: (
      pageSorts: localSorts,
      pageRows: localRows,
      pageComparisons: localComparisons,
      finalSorts: 1,
      finalRows: rows.length,
      finalComparisons: finalComparisons,
    ),
  );
}

void _assertWork(
  AnimeWitcherNativeProvider? provider,
  _Work? before,
  String phase,
  _Work expected,
) {
  final after = _counts(provider);
  if (before == null || after == null) return;
  final actual = (
    pageSorts: after.pageSorts - before.pageSorts,
    pageRows: after.pageRows - before.pageRows,
    pageComparisons: after.pageComparisons - before.pageComparisons,
    finalSorts: after.finalSorts - before.finalSorts,
    finalRows: after.finalRows - before.finalRows,
    finalComparisons: after.finalComparisons - before.finalComparisons,
  );
  expect(actual, expected, reason: phase);
  debugPrintSynchronously(
    'MANGA_ARCHIVE_SORT_COUNT stock=$_stock phase=$phase '
    'page_sorts=${actual.pageSorts} page_rows=${actual.pageRows} '
    'page_comparisons=${actual.pageComparisons} final_sorts=${actual.finalSorts} '
    'final_rows=${actual.finalRows} final_comparisons=${actual.finalComparisons} '
    'total_comparisons=${actual.pageComparisons + actual.finalComparisons}',
  );
}

const _zeroWork = (
  pageSorts: 0, pageRows: 0, pageComparisons: 0,
  finalSorts: 0, finalRows: 0, finalComparisons: 0,
);

class _Fixture {
  _Fixture({required this.partial}) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(
      dio, SettingsRepository(MemoryStorageService()),
    );
  }

  final bool partial;
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;
  final trace = <String>[];
  final responses = <Object>[];

  ResponseBody _wire(String body, int status, String type) {
    responses.add({'status': status, 'sha': sha256.convert(utf8.encode(body)).toString()});
    return ResponseBody.fromString(body, status,
        headers: {Headers.contentTypeHeader: [type]});
  }

  ResponseBody _jsonWire(Object data) => _wire(jsonEncode(data), 200, Headers.jsonContentType);
  ResponseBody _htmlWire(String body, {int status = 200}) =>
      _wire(body, status, 'text/html; charset=utf-8');

  ResponseBody _respond(RequestOptions request) {
    final uri = request.uri;
    expect(request.headers['Authorization'], isNull);
    expect(uri.query, isEmpty);
    if (uri.host == 'firestore.googleapis.com') {
      if (uri.path.endsWith('/documents/manga_list/$_mangaId/chapters_summery/summery')) {
        expect(request.method, 'GET');
        trace.add('summary');
        return _jsonWire({'fields': <String, dynamic>{}});
      }
      if (uri.path.endsWith('/documents/manga_list/$_mangaId:runQuery')) {
        expect(request.method, 'POST');
        expect(request.data, {'structuredQuery': {'from': [{'collectionId': 'chapters'}]}});
        trace.add('query');
        return _jsonWire(<Object?>[]);
      }
      expect(uri.path, endsWith('/documents/manga_list/$_mangaId'));
      expect(request.method, 'GET');
      trace.add('details');
      return _jsonWire({
        'fields': FirestoreValueCodec.encodeFields({
          'name': 'Manga Mixed',
          'mangalek_page_url': _source,
        }),
      });
    }
    expect(_mirrors, contains(uri.host));
    expect(request.method, 'GET');
    expect(request.responseType, ResponseType.plain);
    expect(request.headers['Accept'], 'text/html,application/xhtml+xml');
    expect(request.headers['Referer'], 'https://${uri.host}/');
    trace.add('${uri.host}${uri.path}');
    if (uri.path == _sourcePath) {
      return _htmlWire('<main>Legacy source moved</main>');
    }
    if (uri.path == _archive) {
      if (uri.host == _archiveHost) {
        // Parser throws before publishing a complete accepted page. The
        // early row must NEVER enter global chapters even when no page sort.
        return _htmlWire('''
<a href="/$_slug-before-bad/">Rejected الفصل 900</a>
<a href="http://[">Malformed</a>
<a href="/$_slug-after-bad/">Rejected الفصل 901</a>
''');
      }
      expect(uri.host, 'mangalik.net');
      return _htmlWire(_body(1));
    }
    if (uri.path == _path(2)) {
      if (uri.host == _archiveHost) return _htmlWire('Not found', status: 404);
      expect(uri.host, 'mangalik.net');
      return _htmlWire(_body(2));
    }
    expect(uri.path, _path(3));
    if (partial) {
      return _htmlWire('Synthetic unavailable mirror', status: 503);
    }
    expect(uri.host, _archiveHost);
    return _htmlWire(_body(3));
  }

  String get requestSha => _digest([
    for (final request in adapter.requests)
      {
        'method': request.method,
        'url': request.uri.toString(),
        'body': request.data,
        'responseType': request.responseType.name,
        'accept': request.headers['Accept'],
        'referer': request.headers['Referer'],
        'ua': request.headers['User-Agent'],
        'authorization': request.headers['Authorization'],
        'cookie': request.headers['Cookie'],
        'connectMs': request.connectTimeout?.inMilliseconds,
        'receiveMs': request.receiveTimeout?.inMilliseconds,
        'sendMs': request.sendTimeout?.inMilliseconds,
      },
  ]);

  String get responseSha => _digest(responses);
}

void main() {
  test('pinned double equality rank implies identical chapter dedup key', () {
    final values = <double>[
      double.negativeInfinity, -double.maxFinite, -1.0, -0.0, 0.0,
      double.minPositive, 1.0, double.parse('1.00000000000000001'),
      2.05, 2.5, double.maxFinite, double.infinity, double.nan,
      double.parse(_overflow), double.parse(_overflowAgain),
      double.parse(_underflow),
    ];
    expect(double.parse(_overflow), double.infinity);
    expect(double.parse(_underflow), 0.0);
    expect(double.parse(_underflow).isNegative, isFalse);
    expect((-0.0).compareTo(0.0), isNot(0));
    for (final a in values) {
      for (final b in values) {
        if (a.compareTo(b) == 0) {
          expect(a.toString(), b.toString());
        }
      }
    }
  });

  test('public archive parser still sorts by default, including overflow and underflow', () {
    final expected = _oracle(1, sortPages: true);
    // Standalone default retains original page sort regardless of new
    // provider-only encounter-order path. Final-oracle sort doesn't apply.
    final before = _counts(null);
    final actual = parseMangaLekArchiveChapters(
      html: _body(1), mangaId: _mangaId,
      documentUrl: 'https://$_archiveHost$_archive',
    );
    expect(_json(actual), _json(expected.rows));
    expect(actual.map((row) => row.id), [
      for (final suffix in ['overflow', 'ten', 'three', 'one', 'zero'])
        _chapterId(suffix),
    ]);
    expect(actual.first.number, double.infinity);
    expect(actual.last.number, 0.0);
    expect(actual.last.number!.isNegative, isFalse);
    _assertWork(null, before, 'public_default', (
      pageSorts: 1, pageRows: expected.rows.length,
      pageComparisons: expected.work.pageComparisons,
      finalSorts: 0, finalRows: 0, finalComparisons: 0,
    ));

    final underflowBefore = _counts(null);
    final underflow = parseMangaLekArchiveChapters(
      html: '''
<a href="/$_slug-underflow-first/">Tiny الفصل $_underflow</a>
<a href="/$_slug-explicit-zero/">Later الفصل 0</a>
<a href="/$_slug-negative-label/">Later الفصل -0 مترجم</a>
''',
      mangaId: _mangaId,
      documentUrl: 'https://$_archiveHost$_archive',
    );
    expect(underflow.single.id, _chapterId('underflow-first'));
    expect(underflow.single.number, 0.0);
    expect(underflow.single.number!.isNegative, isFalse);
    _assertWork(null, underflowBefore, 'public_underflow', (
      pageSorts: 1, pageRows: 1, pageComparisons: 0,
      finalSorts: 0, finalRows: 0, finalComparisons: 0,
    ));
    debugPrintSynchronously(
      'MANGA_ARCHIVE_SORT_RESULT stock=$_stock phase=public_default '
      'requests=0 json_sha=${_digest([_json(actual), _json(underflow)])}',
    );
  });

  for (final partial in [false, true]) {
    test('actual mixed archive pages: ${partial ? 'partial' : 'complete'}', () async {
      final f = _Fixture(partial: partial);
      addTearDown(f.dio.close);
      final pageCount = partial ? 2 : 3;
      final old = _oracle(pageCount, sortPages: true);
      final folded = _oracle(pageCount, sortPages: false);
      // Both actual pinned List.sort oracles, but the rows themselves are
      // independent explicit expected data. Final ordering must agree
      // despite unsorted encounter order and across-page duplicate winners.
      expect(_json(folded.rows), _json(old.rows));
      expect(old.rows.map((row) => row.id), [
        for (final suffix in [
          'overflow', if (!partial) 'twelve', 'ten', if (!partial) 'nine',
          'five', if (!partial) 'four', 'three', 'two-half',
          'two-point-zero-five', 'one', 'zero',
        ]) _chapterId(suffix),
      ]);
      expect(old.work.pageRows, partial ? 12 : 17);
      expect(old.work.finalRows, partial ? 8 : 11);
      final before = _counts(f.provider);
      final chapters = await f.provider.getMangaChapters(_url);
      final actual = _json(chapters);
      expect(actual, _json(old.rows));
      expect(chapters, hasLength(partial ? 8 : 11));
      expect(chapters.first.number, double.infinity);
      expect(chapters.last.number, 0.0);
      expect(chapters.last.number!.isNegative, isFalse);
      expect(chapters.map((row) => row.number!.toString()).toSet(),
          hasLength(chapters.length));
      expect(chapters.map((row) => Uri.parse(row.url).host), everyElement(_archiveHost));
      expect(chapters.map((row) => row.number), isNot(contains(900.0)));
      expect(chapters.map((row) => row.number), isNot(contains(901.0)));
      expect(() => chapters.add(chapters.first), throwsUnsupportedError);
      final expectedTrace = [
        'summary', 'query', 'details',
        for (final host in _mirrors) '$host$_sourcePath',
        '$_archiveHost$_archive', 'mangalik.net$_archive',
        '$_archiveHost${_path(2)}', 'mangalik.net${_path(2)}',
        '$_archiveHost${_path(3)}',
        if (partial)
          for (final host in _mirrors.where((host) => host != _archiveHost))
            '$host${_path(3)}',
      ];
      expect(f.trace, expectedTrace);
      expect(f.adapter.requests, hasLength(partial ? 19 : 14));
      // Malformed first mirror parsed then failed before any page sort.
      // HTTP errors never get to the parser.
      expect(f.provider.debugMangaArchiveChapterParses, pageCount + 1);
      final phase = partial ? 'partial' : 'complete';
      _assertWork(f.provider, before, '${phase}_cold', _stock ? old.work : folded.work);

      final warmBefore = _counts(f.provider);
      final warm = await f.provider.getMangaChapters(_url);
      expect(_json(warm), actual);
      expect(identical(warm.first, chapters.first), isTrue);
      expect(f.trace, expectedTrace);
      expect(f.provider.debugMangaArchiveChapterParses, pageCount + 1);
      _assertWork(f.provider, warmBefore, '${phase}_warm', _zeroWork);
      debugPrintSynchronously(
        'MANGA_ARCHIVE_SORT_RESULT stock=$_stock phase=$phase '
        'requests=${f.adapter.requests.length} json_sha=${_digest(actual)} '
        'request_sha=${f.requestSha} response_sha=${f.responseSha}',
      );
    });
  }
}
