import 'dart:convert';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/providers/anime3rb_provider.dart';
import 'package:animewitcher/core/extensions/providers/anime3rb_transport.dart';
import 'package:animewitcher/core/utils/digit_normalization.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_ANIME3RB_SIMPLE_TITLE_DOM_STOCK');
const _update = '/livewire-fixture/update';
const _filters = ProviderSearchFilters();
final _origin = Uri.parse('https://anime3rb.com/');

String _regular() => '''
<div class="title-card">
  <a href="/titles/regular-fallback"><img src="/regular.webp"></a>
  <h2>Regular fallback</h2>
</div>''';

String _invalidSimple() => '''
<a class="simple-title-card" href="/titles/invalid-only">
  <h4>   </h4><h2>Never use later heading</h2>
  <img src="/first-invalid-title.webp" alt=" ">
  <img src="/later-invalid-title.webp" alt="Never use later image alt">
  <h5>Never use alt title as main title</h5><span class="badge">9.7</span>
</a>''';

String _foreignSimple() => '''
<a class="simple-title-card" href="https://foreign.invalid/titles/blocked">
  <h4>Foreign must not be selected</h4><img src="/foreign.webp">
  <span class="badge">9.9</span>
</a>''';

String _mixed(String revision) => '''
<!-- outer non-card text -->
<section>
  <a class="simple-title-card badge" href="/titles/order-first">
    <div><h2>First heading $revision</h2></div><h4>Later heading</h4>
    <h5>   </h5><h5>Later alt title must not win</h5>
    <img src="/order.webp"><img src="/later-order.webp">
    <div class="BADGE">9.9</div>
    <svg><g class="badge"><text>٨.٧</text></g><image class="wrong" href="/svg.webp"/></svg>
    <span class="other	badge">٢٠٢٥</span>
    <span class="badge
other">١٢ حلقة</span>
    <span class="badged">1999</span>
  </a>
  <a class="simple-title-card" href="/titles/image-alt">
    <h4> </h4><h2>Never use later heading</h2>
    <img alt="  First image alt  " data-src="http://invalid.invalid/first.webp" src="/image-alt.webp">
    <img alt="Never use later image" src="/later-image.webp">
    <h5>English alt</h5><span class="badge">٨.٢</span>
  </a>
  <a class="simple-title-card" href="/titles/replace">
    <h3>Before replacement</h3>
    <img src="http://invalid.invalid/a.webp"><img src="/not-first.webp">
    <span class="badge">1.0</span>
  </a>
  <a class="simple-title-card" href="/episode/replace/4">
    <h4>Replacement $revision</h4><img src="/replacement.webp">
    <span class="badge">8.6</span>
  </a>
  <a class="simple-title-card" href="https://www.anime3rb.com/titles/replace?q=1#anchor">
    <h4>Discard later duplicate</h4><img src="/discard.webp">
    <span class="badge">9.9</span>
  </a>
  <a class="simple-title-card" href="/titles/image-bad">
    <h3>Bad image remains absent</h3>
    <img data-src="http://invalid.invalid/a.webp" src="javascript:invalid">
    <img src="/never-use-second.webp"><span class="badge">8.1</span>
  </a>
  ${_invalidSimple()}
  <a class="simple-title-card" href="/titles/missing-heading">
    <img alt="Alt only" src="/alt-only.webp"><h5>Alt only</h5>
    <span class="badge badge">7.5</span>
  </a>
  <a class="simple-title-card" href="/titles/no-image">
    <h4>No image</h4><h5>English without image</h5>
    <div class="badge">٢٠٢٤</div><div class="badge">حلقات ٩</div>
  </a>
  <a class="simple-title-card" href="/titles/badge-order">
    <h4>Badge order</h4><img src="/badge-order.webp">
    <div class="badge">التقييم ٧.٦ <span class="badge">٩.٩</span></div>
    <div class="badge">حلقات ٢</div><span class="badge">٢٠٢٤</span>
    <div class="badged">1980</div>
    <div class="fake&nbsp;badge">9.1</div>
    <div class="badge&#12;extra">9.3</div>
  </a>
  <a class="simple-title-card" href="/titles/template">
    <template><h3>Template heading</h3><img alt="Template alt" src="/template.webp"><span class="badge">9.8</span></template>
    <h3>Actual heading</h3><h5>Actual alt title</h5><img src="/actual.webp">
    <span class="badge">8.4</span>
  </a>
  ${_foreignSimple()}
  <a class="simple-title-card" href="/titles/list"><h4>Invalid route</h4></a>
  ${_regular()}
</section>''';

String _fallback() => '${_invalidSimple()}${_foreignSimple()}${_regular()}';

String? _trimmed(String? raw) {
  final text = raw?.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
  return text.isEmpty ? null : text;
}

String? _art(String? raw) {
  final value = raw?.trim() ?? '';
  if (value.isEmpty) return null;
  final parsed = Uri.tryParse(value);
  if (parsed == null) return null;
  final uri = _origin.resolveUri(parsed);
  return uri.scheme == 'https' && uri.hasAuthority &&
          uri.host.isNotEmpty && uri.userInfo.isEmpty && uri.port == 443
      ? uri.toString()
      : null;
}

typedef _Oracle = ({
  List<MultimediaItem> items,
  int queries,
  int walks,
  int visits,
});

// Independently evaluate the existing exact selectors using the pinned html
// package; actual paired CI also executes the original production parser.
_Oracle _cssOracle(String fragment) {
  final parsed = html.parseFragment(fragment);
  final wrapper = Element.tag('div')..nodes.addAll(parsed.nodes.toList(growable: false));
  final items = <String, MultimediaItem>{};
  var queries = 0;
  var walks = 0;
  var visits = 0;
  for (final anchor in wrapper.querySelectorAll('a.simple-title-card[href]')) {
    final link = Anime3rbProvider.parseCatalogLink(anchor.attributes['href'] ?? '');
    if (link == null) continue;
    walks++;
    visits += anchor.querySelectorAll('*').length;
    queries++;
    var title = _trimmed(anchor.querySelector('h4, h3, h2')?.text);
    if (title == null) {
      queries++;
      title = _trimmed(anchor.querySelector('img')?.attributes['alt']);
    }
    if (title == null || title.isEmpty) continue;
    queries += 3;
    final altTitle = _trimmed(anchor.querySelector('h5')?.text);
    final image = anchor.querySelector('img');
    final poster = _art(image?.attributes['data-src']) ??
        _art(image?.attributes['src']) ?? '';
    double? score;
    String? badge;
    int? year;
    for (final element in anchor.querySelectorAll('.badge, span.badge')) {
      final text = normalizeLocalizedDigits(_trimmed(element.text) ?? '');
      if (text.isEmpty) continue;
      if (text.contains('حلقة') || text.contains('حلقات')) {
        badge ??= text;
      } else if (RegExp(r'\b(19|20)\d{2}\b').hasMatch(text)) {
        final match = RegExp(r'\b(19\d{2}|20\d{2})\b').firstMatch(
          normalizeLocalizedDigits(text),
        );
        year ??= int.tryParse(match?.group(1) ?? '');
      } else {
        final match = RegExp(r'^(\d+(?:\.\d+)?)$').firstMatch(text);
        final parsed = double.tryParse(match?.group(1) ?? '');
        if (parsed != null && parsed >= 0 && parsed <= 10) {
          score ??= parsed;
        } else if (text.contains('التقييم')) {
          final match = RegExp(r'(\d+(?:\.\d+)?)').firstMatch(text);
          score ??= double.tryParse(match?.group(1) ?? '');
        }
      }
    }
    final key = link.work.toString();
    if (items[key]?.posterUrl.isNotEmpty == true) continue;
    items[key] = MultimediaItem(
      title: title, url: key, posterUrl: poster, provider: Anime3rbProvider.id,
      contentType: MultimediaContentType.anime, year: year, score: score,
      episodeBadge: badge,
      syncData: altTitle != null && altTitle != title
          ? <String, String>{'awEnglishTitle': altTitle}
          : null,
    );
  }
  return (items: items.values.toList(growable: false),
      queries: queries, walks: walks, visits: visits);
}

class _Fixture {
  _Fixture({this.fallback = false}) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = Anime3rbProvider.withTransport(DioAnime3rbTransport(dio: dio));
  }

  final bool fallback;
  String revision = 'v1';
  bool challengeNext = false;
  int boots = 0;
  int posts = 0;
  String expectedSnapshot = '';
  final routes = <String>[];
  final queries = <String>[];
  final responses = <String>[];
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final Anime3rbProvider provider;

  String get fragment => fallback ? _fallback() : _mixed(revision);

  ResponseBody _wire(
    String body, {
    int status = 200,
    String content = 'text/html; charset=utf-8',
    bool challenged = false,
  }) {
    responses.add(body);
    return ResponseBody.fromString(body, status, headers: {
      Headers.contentTypeHeader: [content],
      if (challenged) 'cf-mitigated': ['challenge'],
    });
  }

  ResponseBody _respond(RequestOptions request) {
    final uri = request.uri;
    expect(uri.host, 'anime3rb.com');
    expect(uri.query, isEmpty);
    expect(request.headers['Authorization'], isNull);
    final path = uri.path.isEmpty ? '/' : uri.path;
    routes.add('${request.method} $path');
    if (request.method == 'GET' && path == '/') {
      boots++;
      expectedSnapshot = jsonEncode({'data': {'boot': boots}});
      return _wire('<html><body><script data-csrf="fixture-csrf-$boots" '
          'data-update-uri="$_update"></script><div wire:name="search" '
          "wire:snapshot='$expectedSnapshot'></div></body></html>");
    }
    expect(request.method, 'POST');
    expect(path, _update);
    expect(request.headers['X-Livewire'], '1');
    expect(request.headers['X-CSRF-TOKEN'], 'fixture-csrf-$boots');
    expect(request.headers['Origin'], 'https://anime3rb.com');
    expect(request.headers['Referer'], 'https://anime3rb.com/');
    final payload = jsonDecode(request.data as String) as Map<String, dynamic>;
    expect(payload['_token'], 'fixture-csrf-$boots');
    final component =
        (payload['components'] as List<dynamic>).single as Map<String, dynamic>;
    expect(component['snapshot'], expectedSnapshot);
    expect(component['calls'], isEmpty);
    final updates = component['updates'] as Map<String, dynamic>;
    expect(updates['ready'], isTrue);
    queries.add(updates['query'] as String);
    posts++;
    if (challengeNext) {
      challengeNext = false;
      // A wholly synthetic unsolved challenge; no browser, solver, cookies,
      // or bypass. The provider must report its original error.
      return _wire('Just a moment', status: 403, challenged: true);
    }
    expectedSnapshot = jsonEncode({'data': {'query': queries.last, 'post': posts}});
    return _wire(jsonEncode({'components': [
      {'snapshot': expectedSnapshot, 'effects': {'html': fragment}},
    ]}), content: 'application/json');
  }

  String get requestSha => _sha([
    for (final r in adapter.requests)
      {
        'method': r.method, 'uri': r.uri.toString(),
        'accept': r.headers['Accept'], 'content': r.headers['Content-Type'],
        'csrf': r.headers['X-CSRF-TOKEN'], 'livewire': r.headers['X-Livewire'],
        'origin': r.headers['Origin'], 'referer': r.headers['Referer'],
        'auth': r.headers['Authorization'], 'body': r.data,
      },
  ]);

  String get responseSha => _sha(responses);
}

String _sha(Object? raw) =>
    sha256.convert(utf8.encode(jsonEncode(raw))).toString();
List<Map<String, dynamic>> _json(Iterable<MultimediaItem> rows) =>
    rows.map((row) => row.toJson()).toList();

// Temporary paired CI wires actual inner production CSS probes and candidate
// actual preorder walk/element visits; pinned-oracle queries are separate.
List<int>? _probe() => null;

void _work(
  List<int>? before, int oldQueries, int newWalks, int newVisits, String phase,
) {
  final after = _probe();
  if (before == null || after == null) return;
  final delta = [for (var i = 0; i < after.length; i++) after[i] - before[i]];
  expect(delta, _stock ? [oldQueries, 0, 0] : [0, newWalks, newVisits],
      reason: phase);
  debugPrintSynchronously(
    'SIMPLE_TITLE_DOM_COUNT stock=$_stock phase=$phase '
    'inner_css_queries=${delta[0]} walks=${delta[1]} '
    'element_visits=${delta[2]}',
  );
}

void _report(_Fixture f, String phase, Object? json) {
  debugPrintSynchronously(
    'SIMPLE_TITLE_DOM_RESULT stock=$_stock phase=$phase '
    'requests=${f.adapter.requests.length} json_sha=${_sha(json)} '
    'request_sha=${f.requestSha} response_sha=${f.responseSha}',
  );
}

Future<List<Map<String, dynamic>>> _readMixed(_Fixture f, String query) async {
  final oracle = _cssOracle(f.fragment);
  final before = _probe();
  final page = await f.provider.searchPage(query, _filters, limit: 100);
  expect(page.items.map((item) => Uri.parse(item.url).pathSegments.last), [
    'order-first', 'image-alt', 'replace', 'image-bad', 'missing-heading',
    'no-image', 'badge-order', 'template',
  ]);
  final json = _json(page.items);
  expect(json, _json(oracle.items));
  expect(page.nextOffset, 8);
  expect(page.hasMore, isFalse);
  expect(page.items[0].title, 'First heading ${f.revision}');
  expect(page.items[0].syncData, isNull);
  expect(page.items[1].title, 'First image alt');
  expect(page.items[1].posterUrl, 'https://anime3rb.com/image-alt.webp');
  expect(page.items[2].title, 'Replacement ${f.revision}');
  expect(page.items[2].posterUrl, 'https://anime3rb.com/replacement.webp');
  expect(page.items[3].posterUrl, isEmpty);
  expect(page.items[4].title, 'Alt only');
  expect(page.items[4].syncData, isNull);
  expect(page.items[5].posterUrl, isEmpty);
  expect(page.items[6].score, 7.6);
  expect(page.items[6].episodeBadge, 'حلقات 2');
  expect(page.items[6].year, 2024);
  _work(before, oracle.queries, oracle.walks, oracle.visits, query);
  return json;
}

void main() {
  test('simple Livewire cards retain pinned selector matches, order, duplicates and warm challenge retry', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final first = await _readMixed(f, 'mixed first');
    expect(f.routes, ['GET /', 'POST $_update']);
    f.revision = 'v2';
    final warm = await _readMixed(f, 'mixed warm');
    expect(f.routes, ['GET /', 'POST $_update', 'POST $_update']);
    expect(first, isNot(warm));
    f.challengeNext = true;
    final beforeChallenge = _probe();
    await expectLater(
      f.provider.searchPage('blocked', _filters),
      throwsA(isA<Anime3rbBrowserRequiredException>()),
    );
    _work(beforeChallenge, 0, 0, 0, 'synthetic_challenge');
    expect(f.routes, ['GET /', 'POST $_update', 'POST $_update', 'POST $_update']);
    f.revision = 'v3';
    final retry = await _readMixed(f, 'after blocked');
    expect(f.routes, [
      'GET /', 'POST $_update', 'POST $_update', 'POST $_update', 'POST $_update',
    ]);
    expect(f.boots, 1);
    expect(f.queries, ['mixed first', 'mixed warm', 'blocked', 'after blocked']);
    expect(f.adapter.requests, hasLength(5));
    _report(f, 'mixed_challenge_retry', [first, warm, retry]);
  });

  test('valid-link but invalid-first title does not suppress original regular fragment fallback', () async {
    final f = _Fixture(fallback: true);
    addTearDown(f.dio.close);
    final oracle = _cssOracle(f.fragment);
    expect(oracle.items, isEmpty);
    expect(oracle.walks, 1);
    expect(oracle.queries, 2);
    final before = _probe();
    final page = await f.provider.searchPage('fallback', _filters);
    final expected = MultimediaItem(
      title: 'Regular fallback', url: 'https://anime3rb.com/titles/regular-fallback',
      posterUrl: 'https://anime3rb.com/regular.webp', provider: Anime3rbProvider.id,
      contentType: MultimediaContentType.anime, tags: <String>[],
    );
    expect(_json(page.items), _json([expected]));
    expect(page.nextOffset, 1);
    expect(page.hasMore, isFalse);
    expect(f.routes, ['GET /', 'POST $_update']);
    _work(before, oracle.queries, oracle.walks, oracle.visits, 'fallback');
    _report(f, 'fallback', _json(page.items));
  });
}
