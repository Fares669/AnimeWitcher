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

const _stock = bool.fromEnvironment('AW_MANGA_ARCHIVE_NEXT_STOCK');
const _mangaId = 'many-archive-manga';
const _url = 'https://animewitcher.com/manga/$_mangaId';
const _slug = 'manga-many';
const _source = 'https://mangalik.net/manga/$_slug/';
const _sourcePath = '/manga/$_slug/';
const _archive = '/tag/$_slug/';
const _archiveHost = 'manga-leko.net';
const _mirrors = [
  'mangalik.net', 'manga-leko.net', 'lekmanga.online',
  'like-manga.net', 'lekmanga.site', 'manga-leko.site',
];
const _pages = 20;
const _perPage = 50;
const _total = _pages * _perPage;

typedef _Counts = ({
  int classes,
  int rels,
  int splits,
  int hints,
});

// Temporary paired trials wire these to actual parser operation counters.
// No production counters or alternate parser switch.
_Counts? _counts() => null;

_Counts? _delta(_Counts? before) {
  final now = _counts();
  if (before == null || now == null) return null;
  return (
    classes: now.classes - before.classes,
    rels: now.rels - before.rels,
    splits: now.splits - before.splits,
    hints: now.hints - before.hints,
  );
}

void _checkWork(_Counts? before, {required int scanned, required int positive}) {
  final actual = _delta(before);
  if (actual == null) return;
  expect(actual.classes, _stock ? scanned : positive);
  expect(actual.rels, _stock ? scanned : positive);
  expect(actual.splits, _stock ? scanned : positive);
  expect(actual.hints, _stock ? 0 : scanned);
}

String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

String _path(int page) =>
    page == 1 ? _archive : '${_archive}page/$page/';

String _chapter(int n, {bool laterDuplicate = false}) =>
    '''<article><h2><a href="/$_slug-$n${laterDuplicate ? '-late' : ''}/">${laterDuplicate ? 'Later duplicate' : 'Manga Many'} الفصل $n مترجم</a></h2></article>''';

String _archiveBody(int page) {
  final first = _total - (page - 1) * _perPage;
  final last = first - _perPage + 1;
  final pagination = page == _pages
      ? ''
      : page.isEven
      // Preserve the original suffix-attribute regex and exact rel token.
      ? '<a data-REL="prev \t NEXT \n more" DATA-HREF="${_path(page + 1)}">Follow</a>'
      // Preserve original class substring matching, not CSS token matching.
      : '<a data-class="prefixNEXTsuffix PAGE-NUMBERS-other" href="${_path(page + 1)}">Follow</a>';
  return '''<main>
${[for (var n = first; n >= last; n--) _chapter(n)].join()}
${_chapter(first, laterDuplicate: true)}
<a href="/unrelated-plain-$page/">Ordinary navigation</a>
<a title="NEXT information" href="/unrelated-hint-$page/">Unrelated hint</a>
<a rel="nextish" href="/not-a-page/">Not a rel token</a>
<a class="next" href="/not-a-page/">Missing class marker</a>
<a rel="next" href="">Missing href</a>
<a data-rel="NEXT" href="https://foreign.fixture.invalid/not-a-page/">Foreign host</a>
<a rel="&#110;ext" href="/encoded-rel/">Encoded rel not decoded</a>
<a class="ne&#120;t page-numbers" href="/encoded-class/">Encoded class not decoded</a>
$pagination
${page == _pages ? '' : '<a rel="next" href="/tag/$_slug/page/999/">Later must not override first</a>'}
</main>''';
}

MangaChapter _expected(int n) => MangaChapter(
  id: '$_slug-$n',
  mangaId: _mangaId,
  url: 'https://$_archiveHost/$_slug-$n/',
  name: 'Manga Many الفصل $n مترجم',
  number: n.toDouble(),
);

List<Map<String, Object?>> _json(Iterable<MangaChapter> rows) =>
    [for (final row in rows) row.toJson()];

class _Fixture {
  _Fixture() {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(
      dio, SettingsRepository(MemoryStorageService()),
    );
  }

  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;
  final trace = <String>[];
  final responses = <Object>[];

  ResponseBody _wire(String body, int status, String type) {
    responses.add({
      'status': status,
      'sha': sha256.convert(utf8.encode(body)).toString(),
    });
    return ResponseBody.fromString(
      body, status,
      headers: {Headers.contentTypeHeader: [type]},
    );
  }

  ResponseBody _jsonWire(Object body) =>
      _wire(jsonEncode(body), 200, Headers.jsonContentType);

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
        expect(request.data, {
          'structuredQuery': {'from': [{'collectionId': 'chapters'}]},
        });
        trace.add('query');
        return _jsonWire(<Object?>[]);
      }
      expect(uri.path, endsWith('/documents/manga_list/$_mangaId'));
      expect(request.method, 'GET');
      trace.add('details');
      return _jsonWire({
        'fields': FirestoreValueCodec.encodeFields({
          'name': 'Manga Many',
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
      return _htmlWire('<html><main>Archive has moved</main></html>');
    }
    final page = uri.path == _archive
        ? 1
        : int.parse(RegExp(r'^/tag/manga-many/page/([0-9]+)/$')
            .firstMatch(uri.path)!.group(1)!);
    expect(page, inInclusiveRange(1, _pages));
    // Existing mirror acceptance/retry behavior. Rejected mirror HTML
    // never reaches next-page parsing; HTTP failures precede acceptance.
    if (page == 1 && uri.host == _archiveHost) {
      return _htmlWire('<main><a href="/wrong-series-99/">Wrong series</a></main>');
    }
    if (page == 2 && uri.host == _archiveHost) {
      return _htmlWire('Not found', status: 404);
    }
    if (page == 7 && uri.host == _archiveHost) {
      return _htmlWire('Synthetic source rate limit', status: 429);
    }
    if (const {1, 2, 7}.contains(page)) {
      expect(uri.host, 'mangalik.net');
    } else {
      expect(uri.host, _archiveHost);
    }
    return _htmlWire(_archiveBody(page));
  }

  String requestSha(int start) => _digest([
    for (final request in adapter.requests.skip(start))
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

  String responseSha(int start) => _digest(responses.skip(start).toList());
}

void _report(
  _Fixture f,
  String phase,
  List<MangaChapter> chapters, {
  required int start,
  required _Counts? before,
  required int scanned,
  required int positive,
}) {
  _checkWork(before, scanned: scanned, positive: positive);
  final work = _delta(before);
  debugPrintSynchronously(
    'MANGA_ARCHIVE_NEXT_WORK stock=$_stock phase=$phase '
    'chapters=${chapters.length} requests=${f.adapter.requests.length - start} '
    'class_probes=${work?.classes} rel_probes=${work?.rels} '
    'rel_splits=${work?.splits} literal_hints=${work?.hints} '
    'dto_sha=${_digest(_json(chapters))} request_sha=${f.requestSha(start)} '
    'response_sha=${f.responseSha(start)}',
  );
}

void _parserReport(
  String phase, Object? value, _Counts? before, {
  required int scanned,
  required int positive,
}) {
  _checkWork(before, scanned: scanned, positive: positive);
  final work = _delta(before);
  debugPrintSynchronously(
    'MANGA_ARCHIVE_NEXT_PARSER stock=$_stock phase=$phase '
    'class_probes=${work?.classes} rel_probes=${work?.rels} '
    'rel_splits=${work?.splits} literal_hints=${work?.hints} '
    'result_sha=${_digest({'value': value})}',
  );
}

void main() {
  test('20 real archive pages of 50 chapters retain exact first-next, mirror retry and cache', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final before = _counts();
    final chapters = await f.provider.getMangaChapters(_url);
    final actual = _json(chapters);
    expect(actual, _json([
      for (var n = _total; n >= 1; n--) _expected(n),
    ]));
    expect(chapters, hasLength(1000));
    expect(chapters.map((row) => row.number).toSet(), hasLength(1000));
    expect(chapters.map((row) => Uri.parse(row.url).host),
      everyElement(_archiveHost));

    expect(f.trace, [
      'summary', 'query', 'details',
      for (final host in _mirrors) '$host$_sourcePath',
      for (var page = 1; page <= _pages; page++) ...[
        '$_archiveHost${_path(page)}',
        if (const {1, 2, 7}.contains(page)) 'mangalik.net${_path(page)}',
      ],
    ]);
    expect(f.adapter.requests, hasLength(32));
    // Twenty successful chapter parses and one rejected mirror body. No
    // next-page parse occurs for the rejected body, or HTTP 404/429.
    expect(f.provider.debugMangaArchiveChapterParses, 21);
    // Each of the first 19 pages scans 54 negative hints, 5 possible but
    // rejected markers, and the first accepted marker. The final page
    // has only the 54+5 anchors. The later valid marker is never reached.
    // Thus exactly 1199 scanned and 119 positive across accepted pages.
    _report(f, 'archive_cold', chapters, start: 0, before: before,
      scanned: 1199, positive: 119);

    expect(() => chapters.add(_expected(2000)), throwsUnsupportedError);
    final warmBefore = _counts();
    final warm = await f.provider.getMangaChapters(_url);
    expect(_json(warm), actual);
    expect(identical(warm.first, chapters.first), isTrue);
    expect(f.adapter.requests, hasLength(32));
    expect(f.provider.debugMangaArchiveChapterParses, 21);
    _report(f, 'archive_warm', warm, start: 32, before: warmBefore,
      scanned: 0, positive: 0);
  });

  test('raw hints preserve suffix regexes, case, literal entities, and first valid href', () {
    final before = _counts();
    final next = parseMangaLekArchiveNextPage(
      documentUrl: 'https://$_archiveHost${_path(2)}',
      html: '''
<a href="/plain/">ordinary</a>
<a rel="&#110;ext" href="/encoded-rel/">not decoded</a>
<a class="ne&#120;t page-numbers" href="/encoded-class/">not decoded</a>
<a href="http://[">malformed href without a marker is never resolved</a>
<a title="NEXT text" href="/unrelated/">unrelated hint</a>
<a rel=next href="/unquoted/">unquoted attribute stays unsupported</a>
<a rel="NEXTISH" href="/not-token/">not exact rel token</a>
<a class="NEXT PAGE-NUMBERS" href=" ">missing href</a>
<a data-rel="next" href="https://foreign.fixture.invalid/">foreign host</a>
<a data-REL="other \t NEXT \n " data-href="/tag/$_slug/page/3/?a=1&amp;b=2">first valid suffix</a>
<a rel="next" href="/wrong-later/">never visited</a>
''',
    );
    expect(next, 'https://$_archiveHost${_path(3)}?a=1&b=2');
    _parserReport('mixed_suffix', next, before, scanned: 10, positive: 6);
  });

  test('class uses substring rather than token matching; final absence still null', () {
    final beforeClass = _counts();
    final next = parseMangaLekArchiveNextPage(
      documentUrl: 'https://$_archiveHost$_archive',
      html: '''
<a data-class="xxPAGE-NUMBERSyy prefixNEXTsuffix" data-href="/selected/">class substring</a>
<a rel="next" href="/wrong-later/">later</a>
''',
    );
    expect(next, 'https://$_archiveHost/selected/');
    _parserReport('class_substring', next, beforeClass,
      scanned: 1, positive: 1);

    final beforeFinal = _counts();
    final absent = parseMangaLekArchiveNextPage(
      documentUrl: 'https://$_archiveHost$_archive',
      html: '''
<a href="/ordinary/">ordinary</a>
<a rel="&#110;ext" href="/encoded-rel/">not decoded</a>
<a title="NEXT" href="/unrelated/">unrelated positive</a>
''',
    );
    expect(absent, isNull);
    _parserReport('final_absent', absent, beforeFinal,
      scanned: 3, positive: 1);
  });

  test('malformed actual positive href still raises before later markers; later call recovers', () {
    final before = _counts();
    expect(
      () => parseMangaLekArchiveNextPage(
        documentUrl: 'https://$_archiveHost$_archive',
        html: '''
<a href="/ordinary/">ordinary</a>
<a rel="next" href="http://[">malformed positive href</a>
<a rel="next" href="/not-reached/">later</a>
''',
      ),
      throwsFormatException,
    );
    _parserReport('malformed_error', 'FormatException', before,
      scanned: 2, positive: 1);

    final recoveredBefore = _counts();
    final recovered = parseMangaLekArchiveNextPage(
      documentUrl: 'https://$_archiveHost$_archive',
      html: '<a rel="NEXT" href="/recovered/">valid retry</a>',
    );
    expect(recovered, 'https://$_archiveHost/recovered/');
    _parserReport('parser_retry', recovered, recoveredBefore,
      scanned: 1, positive: 1);
  });
}
