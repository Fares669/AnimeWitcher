import 'dart:async';
import 'dart:convert';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/anime3rb_provider.dart';
import 'package:animewitcher/core/extensions/providers/anime3rb_transport.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_ANIME3RB_EXTERNAL_ID_WALK_STOCK');
const _workUrl = 'https://anime3rb.com/titles/external-fixture';
const _watchUrl = 'https://anime3rb.com/episode/external-fixture/7';

typedef _Work = ({
  int queries,
  int slots,
  int elements,
  int anchors,
  int inspections,
});

// Temporary paired source probe only: default tests do not need counters.
_Work? _work() => null;

const _zero = (
  queries: 0, slots: 0, elements: 0, anchors: 0, inspections: 0,
);

String _hash(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

class _Case {
  const _Case(
    this.name,
    this.links,
    this.sameAs,
    this.malId,
    this.anidbId,
  );

  final String name;
  final String links;
  final Object? sameAs;
  final String? malId;
  final String? anidbId;
}

String _filler(int count) => [
  for (var i = 0; i < count; i++)
    '<section><a href="/unrelated/$i"><span>Unrelated $i</span></a></section>',
].join();

List<_Case> _cases() => [
  _Case(
    'early_dom',
    '''
<a id="missing">Does not match href selector</a>
<a id="empty" href="">Empty href still matches</a>
<svg xmlns:xlink="http://www.w3.org/1999/xlink"><g>
  <a id="svg-xlink" xlink:href="https://myanimelist.net/anime/999"><text>Only xlink</text></a>
  <a id="svg-direct" href="https://fixture.invalid/path/MYANIMELIST.NET/anime/0042?x=1"><text>First MAL</text></a>
</g></svg>
<div><A ID="anidb" HREF="prefix ANIDB.NET/a007 &amp; suffix">First AniDB</A></div>
${_filler(900)}
<a id="late" href="https://myanimelist.net/anime/444?other=anidb.net/anime/555">Later both</a>
''',
    const <Object?>[
      'https://myanimelist.net/anime/666',
      123,
      null,
      'https://anidb.net/anime/777',
    ],
    '0042',
    '007',
  ),
  _Case(
    'both_one_link',
    '''
<div href="https://myanimelist.net/anime/99?x=anidb.net/a99">Not an anchor</div>
<a id="both" href="not a URI: myanimelist.net/anime/007?ref=anidb.net/a008">Both from one raw href</a>
${_filler(160)}
<a href="https://anidb.net/a999">Ignored override</a>
''',
    'https://myanimelist.net/anime/111?x=anidb.net/a112',
    '007',
    '008',
  ),
  _Case(
    'late_dom',
    '''
${_filler(160)}
<a href="https://myanimelist.net/anime/no-digits">Malformed id</a>
<div><div><a id="late-mal" href="https://myanimelist.net/anime/123suffix">First MAL</a></div></div>
<a href="https://myanimelist.net/anime/456">Duplicate MAL</a>
<svg><g><a id="late-anidb" href="https://ANIDB.NET/anime/009"><text>First AniDB</text></a></g></svg>
${_filler(160)}
<a href="https://anidb.net/a234">Duplicate AniDB</a>
''',
    null,
    '123',
    '009',
  ),
  _Case(
    'partial_dom',
    '''
${_filler(128)}
<a id="only-anidb" href="https://anidb.net/a0009">AniDB from DOM</a>
<a href="https://anidb.net/anime/111">Duplicate AniDB</a>
<a href="https://myanimelist.net/anime/no-digits">No MAL</a>
''',
    const <Object?>[
      null, 42, <String, String>{'mal': 'myanimelist.net/anime/999'},
      'https://myanimelist.net/anime/not-numeric',
      'https://myanimelist.net/anime/00123',
      'https://anidb.net/a555',
      'https://myanimelist.net/anime/987',
    ],
    '00123',
    '0009',
  ),
  const _Case(
    'json_string',
    '''
<a id="invalid" href="https://myanimelist.net/anime/not-digits">Invalid MAL</a>
<svg xmlns:xlink="http://www.w3.org/1999/xlink"><a id="xlink-only" xlink:href="https://anidb.net/a999"><text>Not plain href</text></a></svg>
<a href="">Empty</a>
''',
    ' leading text myanimelist.net/anime/00051 and anidb.net/anime/0062 trailing ',
    '00051',
    '0062',
  ),
  const _Case(
    'no_ids',
    '''
<a id="without-href">No attribute</a>
<a href="myanimelist.net/anime/invalid?x=anidb.net/anime/invalid">Malformed ids</a>
<svg xmlns:xlink="http://www.w3.org/1999/xlink"><a xlink:href="https://myanimelist.net/anime/999"><text>No plain href</text></a></svg>
<a href="">Empty</a>
''',
    <String, Object?>{
      'value': 'https://myanimelist.net/anime/888?x=anidb.net/a999',
    },
    null,
    null,
  ),
  const _Case('empty_links', '<main><p>No links</p></main>', null, null, null),
];

String _page(_Case fixture, int revision) => '''
<html><head>
<script type="application/ld+json">${jsonEncode({
  '@type': 'TVSeries',
  'name': 'External fixture',
  'datePublished': '2024-01-01',
  'description': 'Metadata only',
  'duration': 'PT24M',
  'contentRating': 'PG-13',
  'genre': ['دراما'],
  'aggregateRating': {'ratingValue': '8.2'},
  'sameAs': fixture.sameAs,
})}</script>
<meta property="og:image" content="https://fixture.invalid/external.webp">
</head><body>
<h1><span dir="ltr">External fixture r$revision</span><span class="font-light">( مسلسل )</span></h1>
${fixture.links}
</body></html>''';

final _malRegex = RegExp(r'myanimelist\.net/anime/(\d+)', caseSensitive: false);
final _aniRegex = RegExp(r'anidb\.net/(?:anime/|a)(\d+)', caseSensitive: false);

typedef _Oracle = ({
  String? malId,
  String? anidbId,
  int slots,
  int elements,
  int anchors,
  int inspections,
});

_Oracle _selectorOracle(_Case fixture, String body) {
  final doc = html.parse(body);
  final allElements = doc.querySelectorAll('*');
  final anchors = doc.querySelectorAll('a[href]');
  // Exact pinned selector attribute/tag/namespace and order semantics.
  if (fixture.name == 'early_dom') {
    expect(anchors.take(3).map((a) => a.id).toList(),
        ['empty', 'svg-direct', 'anidb']);
    expect(anchors.map((a) => a.id), isNot(contains('missing')));
    expect(anchors.map((a) => a.id), isNot(contains('svg-xlink')));
    expect(doc.getElementById('svg-direct')!.localName, 'a');
    expect(anchors, hasLength(904));
  }
  if (fixture.name == 'json_string') {
    expect(anchors.map((a) => a.id), isNot(contains('xlink-only')));
  }

  String? mal;
  String? ani;
  Element? last;
  var inspectedAnchors = 0;
  var inspections = 0;
  void inspect(String? raw) {
    inspections++;
    if (raw == null || raw.isEmpty) return;
    mal ??= _malRegex.firstMatch(raw)?.group(1);
    ani ??= _aniRegex.firstMatch(raw)?.group(1);
  }

  // Independent actual pinned CSS selection and first-match old oracle, not
  // candidate traversal. The expected prefix derives from identity/order of
  // actual package selector objects (allElements includes every Element).
  for (final anchor in anchors) {
    inspectedAnchors++;
    inspect(anchor.attributes['href']?.trim());
    if (mal != null && ani != null) {
      last = anchor;
      break;
    }
  }
  final elements = last == null ? allElements.length : allElements.indexOf(last) + 1;
  if (last != null) expect(elements, greaterThan(0));
  final sameAs = fixture.sameAs;
  if (sameAs is String) {
    inspect(sameAs);
  } else if (sameAs is List<Object?>) {
    for (final entry in sameAs) {
      if (entry is String) inspect(entry);
    }
  }
  expect((mal, ani), (fixture.malId, fixture.anidbId));
  return (
    malId: mal,
    anidbId: ani,
    slots: anchors.length,
    elements: elements,
    anchors: inspectedAnchors,
    inspections: inspections,
  );
}

class _Fixture {
  _Fixture(this.fixture) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = Anime3rbProvider.withTransport(DioAnime3rbTransport(dio: dio));
  }

  final _Case fixture;
  final arrived = Completer<void>();
  final release = Completer<void>();
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final Anime3rbProvider provider;
  int revision = 0;
  bool rejectNext = false;
  final responses = <Object>[];

  String get page => _page(fixture, revision);

  Future<ResponseBody> _respond(RequestOptions request) async {
    expect(request.uri.toString(), _workUrl);
    expect(request.method, 'GET');
    expect(request.headers['Accept'], contains('text/html'));
    expect(request.headers['Authorization'], isNull);
    expect(request.headers['Cookie'], isNull);
    if (fixture.name == 'early_dom' && !arrived.isCompleted) {
      arrived.complete();
      await release.future;
    }
    final status = rejectNext ? 429 : 200;
    rejectNext = false;
    final body = status == 429 ? 'Synthetic rate limit' : page;
    responses.add({'status': status, 'sha': sha256.convert(utf8.encode(body)).toString()});
    return ResponseBody.fromString(
      body,
      status,
      headers: {Headers.contentTypeHeader: ['text/html; charset=utf-8']},
    );
  }

  String requestSha(int start) => _hash([
    for (final request in adapter.requests.skip(start))
      {
        'url': request.uri.toString(),
        'method': request.method,
        'accept': request.headers['Accept'],
        'ua': request.headers['User-Agent'],
        'authorization': request.headers['Authorization'],
        'cookie': request.headers['Cookie'],
        'body': request.data,
      },
  ]);
}

_Work _expected(_Oracle oracle) => (
  queries: _stock ? 1 : 0,
  slots: _stock ? oracle.slots : 0,
  elements: _stock ? 0 : oracle.elements,
  anchors: oracle.anchors,
  inspections: oracle.inspections,
);

void _checkWork(String phase, _Work? before, _Work expected) {
  final now = _work();
  if (before == null || now == null) return;
  final actual = (
    queries: now.queries - before.queries,
    slots: now.slots - before.slots,
    elements: now.elements - before.elements,
    anchors: now.anchors - before.anchors,
    inspections: now.inspections - before.inspections,
  );
  expect(actual, expected, reason: phase);
  debugPrintSynchronously(
    'ANIME3RB_EXTERNAL_ID_WORK stock=$_stock phase=$phase '
    'queries=${actual.queries} slots=${actual.slots} elements=${actual.elements} '
    'anchors=${actual.anchors} inspections=${actual.inspections}',
  );
}

void _expectItem(_Fixture f, MultimediaItem item, _Oracle oracle) {
  expect(item.title, 'External fixture r${f.revision}');
  expect(item.url, _workUrl);
  expect(item.provider, Anime3rbProvider.id);
  expect(item.description, 'Metadata only');
  expect(item.year, 2024);
  expect(item.duration, 24);
  expect(item.contentRating, 'PG-13');
  expect(item.score, 8.2);
  expect(item.posterUrl, 'https://fixture.invalid/external.webp');
  expect(item.tags, ['دراما']);
  expect(item.episodes, isEmpty);
  expect(item.syncData?['malId'], oracle.malId);
  expect(item.syncData?['anidbId'], oracle.anidbId);
}

void _report(
  _Fixture f,
  String phase,
  MultimediaItem? item,
  int start,
  _Work? before,
  _Work expected,
  int count,
) {
  _checkWork(phase, before, expected);
  expect(f.adapter.requests.length - start, count);
  expect(f.responses.length, f.adapter.requests.length);
  debugPrintSynchronously(
    'ANIME3RB_EXTERNAL_ID_RESULT stock=$_stock phase=$phase '
    'requests=$count dto_sha=${_hash(item?.toJson() ?? const <String, Object?>{})} '
    'request_sha=${f.requestSha(start)} '
    'response_sha=${_hash(f.responses.skip(start).toList())}',
  );
}

void main() {
  for (final fixture in _cases()) {
    test('actual external IDs: ${fixture.name}', () async {
      final f = _Fixture(fixture);
      addTearDown(f.dio.close);
      final oracle = _selectorOracle(fixture, f.page);
      // A real 900-link tail remains unvisited once the three earlier
      // anchors supply both IDs. Old selector materializes all 904 slots.
      if (fixture.name == 'early_dom') {
        expect(oracle.slots, 904);
        expect(oracle.anchors, 3);
        expect(oracle.inspections, 5);
        expect(oracle.elements, lessThan(30));
      }
      final before = _work();
      final first = f.provider.getDetails(_watchUrl);
      Future<MultimediaItem>? joined;
      if (fixture.name == 'early_dom') {
        joined = f.provider.getDetails(_workUrl);
        try {
          await f.arrived.future.timeout(const Duration(seconds: 5));
          expect(f.adapter.requests, hasLength(1));
          expect(identical(first, joined), isTrue);
        } finally {
          if (!f.release.isCompleted) f.release.complete();
        }
      }
      final item = await first;
      if (joined != null) expect(await joined, same(item));
      _expectItem(f, item, oracle);
      _report(f, '${fixture.name}_cold', item, 0, before, _expected(oracle), 1);

      final warmBefore = _work();
      expect(await f.provider.getDetails(
        'https://www.anime3rb.com/titles/external-fixture?retired=1#alias',
      ), same(item));
      _report(f, '${fixture.name}_warm', item, 1, warmBefore, _zero, 0);

      if (fixture.name == 'early_dom') {
        f.provider.invalidateDetailCaches(_watchUrl);
        f.rejectNext = true;
        final denialBefore = _work();
        await expectLater(
          f.provider.getDetails(_workUrl),
          throwsA(isA<Anime3rbRateLimitException>()),
        );
        _report(f, 'early_dom_denial', null, 1, denialBefore, _zero, 1);
        f.revision++;
        final retryBefore = _work();
        final refreshed = await f.provider.getDetails(_workUrl);
        final refreshedOracle = _selectorOracle(fixture, f.page);
        _expectItem(f, refreshed, refreshedOracle);
        expect(refreshed, isNot(same(item)));
        _report(f, 'early_dom_retry', refreshed, 2, retryBefore,
          _expected(refreshedOracle), 1);
      }
    });
  }
}
