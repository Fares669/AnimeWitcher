import 'dart:convert';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/utils/digit_normalization.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';
import 'package:html/dom.dart' show Element;
import 'package:html/parser.dart' as html;

const _stock = bool.fromEnvironment('AW_WITANIME_DETAILS_SCORE_STOCK');
const _count = 600;
const _url = 'https://witanime.site/anime/work';
const _episodePrefix = 'https://witanime.site/watch/work/';

typedef _Work = ({
  int queries,
  int svg,
  int textReads,
  int ancestorChecks,
  int ancestorSteps,
  int parses,
});

// Paired tests temporarily connect actual source counters. No production
// debug/instrumentation dependency in ordinary regression.
_Work? _counts(WitanimeProvider provider) => null;

String _digest(Object? value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

String _episodeName(int n) => '9.9 الحلقة $n${n == _count ? ' والأخيرة' : ''}';
String _episode(int n) => '''
    <a href="/watch/work/$n"><div><span><svg></svg>9.9</span>
      <span>الحلقة $n${n == _count ? ' والأخيرة' : ''}</span></div></a>
''';

const _nonScoreHeader = '''
    <h1>Fixture work</h1>
    <span data-status="ongoing">مستمر</span>
    <img src="/posters/work.jpg"><img src="/banners/work.jpg">
    <div><span>المدة</span><p>٢٤ دقيقة</p></div>
    <div><span>الاستوديو</span><p>Fixture Studio</p></div>
''';

const _invalidBadges = '''
    <p><svg></svg>9.99</p>
    <span>9.99</span>
    <span><svg></svg></span>
    <span><svg></svg>0</span>
    <span><svg></svg>11</span>
    <span><svg></svg>8,4</span>
    <span><svg></svg>text</span>
''';

// A parent span has its star INSIDE an anchor, but no ancestor anchor of
// its own. Stock counts it as eligible, even though the linked badge child
// elsewhere is excluded. Do not prune the descendant SVG query.
const _linkedChildScore = '''
    <span><a href="https://outside.test/star"><svg></svg></a> ٧.٧٠</span>
    <span><svg></svg>9.8</span>
''';

const _related = '''
    <section><h2>ذات صلة</h2>
      <a href="/movie/related"><img src="/posters/related.jpg">
        <span><svg></svg>0</span><span><svg></svg>٨.١</span>
        <span><svg></svg>9.9</span><h3>Related Film</h3>
      </a>
    </section>
    <section><h2>قد يعجبك أيضًا</h2>
      <a href="/anime/other"><img src="/posters/other.jpg">
        <span>9.9</span><span><svg></svg>6.4</span><h3>Suggested</h3>
      </a>
    </section>
''';

String _page({
  required int episodes,
  String head = '',
  String tail = '',
  Object? jsonRating = 8.5,
}) => '''
    <script type="application/ld+json">
      {"@type":"TVSeries","name":"JSON title",
       "description":"Fixture story","genre":["Drama"],
       "aggregateRating":{"ratingValue":${jsonEncode(jsonRating)}}}
    </script>
    <main>
      $_nonScoreHeader
      $head
      <a href="https://www.youtube.com/watch?v=fixture">Trailer</a>
      <div data-episode-list>${[
        for (var i = 1; i <= episodes; i++) _episode(i),
      ].join()}</div>
      $tail
      $_related
    </main>
''';

double? _oracleScoreText(String raw) {
  final text = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
  final normalized = normalizeLocalizedDigits(text);
  final match = RegExp(r'^([0-9]+(?:\.[0-9]+)?)$').firstMatch(normalized);
  final score = double.tryParse(match?.group(1) ?? '');
  return score != null && score > 0 && score <= 10 ? score : null;
}

({double? score, _Work work}) _oracle(
  Element scope,
  List<Element> spans, {
  required bool old,
}) {
  var svg = 0;
  var textReads = 0;
  var ancestorChecks = 0;
  var ancestorSteps = 0;
  var parses = 0;
  double? score;
  for (final span in spans) {
    if (old) {
      svg++;
      if (span.querySelector('svg') == null) continue;
    }
    ancestorChecks++;
    var linked = false;
    for (
      var parent = span.parent;
      parent != null && parent != scope;
      parent = parent.parent
    ) {
      ancestorSteps++;
      if (parent.localName == 'a') {
        linked = true;
        break;
      }
    }
    if (linked) continue;
    if (!old) {
      svg++;
      if (span.querySelector('svg') == null) continue;
    }
    if (old) textReads++;
    parses++;
    score = _oracleScoreText(span.text);
    if (score != null) break;
  }
  return (
    score: score,
    work: (
      queries: old ? 1 : 0,
      svg: svg,
      textReads: textReads,
      ancestorChecks: ancestorChecks,
      ancestorSteps: ancestorSteps,
      parses: parses,
    ),
  );
}

({double? score, _Work old, _Work folded}) _plans(String source) {
  final main = html.parse(source).querySelector('main')!;
  final standalone = main.querySelectorAll('span');
  final union = main.querySelectorAll('p, dt, span')
      .where((node) => node.localName == 'span')
      .toList(growable: false);
  // Actual pinned CSS library identity/order, not a recreated CSS selector.
  expect(union, hasLength(standalone.length));
  for (var i = 0; i < standalone.length; i++) {
    expect(union[i], same(standalone[i]), reason: 'span $i');
  }
  final stock = _oracle(main, standalone, old: true);
  final folded = _oracle(main, union, old: false);
  expect(folded.score, stock.score);
  expect(folded.work.parses, stock.work.parses);
  return (score: stock.score, old: stock.work, folded: folded.work);
}

void _assertWork(
  WitanimeProvider provider,
  _Work? before,
  String phase,
  _Work expected,
) {
  final after = _counts(provider);
  if (before == null || after == null) return;
  final actual = (
    queries: after.queries - before.queries,
    svg: after.svg - before.svg,
    textReads: after.textReads - before.textReads,
    ancestorChecks: after.ancestorChecks - before.ancestorChecks,
    ancestorSteps: after.ancestorSteps - before.ancestorSteps,
    parses: after.parses - before.parses,
  );
  expect(actual, expected, reason: phase);
  debugPrintSynchronously(
    'WITANIME_DETAILS_SCORE_COUNT stock=$_stock phase=$phase '
    'span_queries=${actual.queries} svg_probes=${actual.svg} '
    'extra_text_reads=${actual.textReads} '
    'ancestor_checks=${actual.ancestorChecks} '
    'ancestor_steps=${actual.ancestorSteps} parses=${actual.parses}',
  );
}

void _expectDetails(MultimediaItem item, int episodes, double? score) {
  expect(item.title, 'Fixture work');
  expect(item.url, _url);
  expect(item.provider, WitanimeProvider.id);
  expect(item.contentType, MultimediaContentType.anime);
  expect(item.catalogType, 'TVSeries');
  expect(item.posterUrl, 'https://witanime.site/posters/work.jpg');
  expect(item.bannerUrl, 'https://witanime.site/banners/work.jpg');
  expect(item.description, 'Fixture story');
  expect(item.status, ShowStatus.ongoing);
  expect(item.duration, 24);
  expect(item.syncData?['awStudio'], 'Fixture Studio');
  expect(item.score, score);
  expect(item.tags, ['Drama']);
  expect(item.trailers!.map((t) => t.url),
      ['https://www.youtube.com/watch?v=fixture']);
  expect(item.related!.single.title, 'Related Film');
  expect(item.related!.single.url, 'https://witanime.site/movie/related');
  expect(item.related!.single.contentType, MultimediaContentType.movie);
  expect(item.related!.single.score, 8.1);
  expect(item.recommendations!.single.title, 'Suggested');
  expect(item.recommendations!.single.url, 'https://witanime.site/anime/other');
  expect(item.recommendations!.single.score, 6.4);
  expect(item.episodes!.map((e) => e.toJson()).toList(), [
    for (var n = 1; n <= episodes; n++)
      Episode(
        name: _episodeName(n),
        url: '$_episodePrefix$n',
        episode: n,
        serverName: _episodeName(n),
        serverNumber: '$n',
        isFinal: n == _count,
      ).toJson(),
  ]);
}

void _report(String phase, Object output, List<String> requests) {
  debugPrintSynchronously(
    'WITANIME_DETAILS_SCORE_RESULT stock=$_stock phase=$phase '
    'requests=${requests.length} json_sha=${_digest(output)} '
    'request_sha=${_digest(requests)}',
  );
}

void main() {
  test('actual 600 linked episode badges are not eligible main scores', () async {
    final source = _page(
      episodes: _count,
      tail: _invalidBadges + _linkedChildScore,
    );
    final plans = _plans(source);
    expect(plans.score, 7.7);
    // Three metadata spans, 1,200 linked spans, one non-SVG and five
    // rejected SVG badges, then the first eligible parent of child link.
    expect(plans.old, (
      queries: 1, svg: 1210, textReads: 6,
      ancestorChecks: 606, ancestorSteps: 1200, parses: 6,
    ));
    expect(plans.folded, (
      queries: 0, svg: 10, textReads: 0,
      ancestorChecks: 1210, ancestorSteps: 2402, parses: 6,
    ));
    final requests = <String>[];
    final provider = WitanimeProvider((uri, {cancelToken}) async {
      expect(cancelToken, isNull);
      expect(uri.toString(), _url);
      requests.add(uri.toString());
      return source;
    });
    final before = _counts(provider);
    final details = await provider.getDetails('/watch/work/1');
    _expectDetails(details, _count, 7.7);
    expect(requests, [_url]);
    _assertWork(provider, before, 'linked_600', _stock ? plans.old : plans.folded);
    _report('linked_600', details.toJson(), requests);
  });

  test('exact nested span order, eligible parent link, rating fallback and card scores', () async {
    const cases = <({
      String phase, String head, String tail, double? rating,
      double? badge, double? expected,
    })>[
      (
        phase: 'outer_span_first',
        head: '<span>1<span><svg></svg>0</span></span><span><svg></svg>9.1</span>',
        tail: '', rating: 8.5, badge: 10, expected: 10,
      ),
      (
        phase: 'outer_invalid_inner_valid',
        head: '<span>2<span><svg></svg>5</span></span><span><svg></svg>9.1</span>',
        tail: '', rating: 8.5, badge: 5, expected: 5,
      ),
      (
        phase: 'union_document_order',
        head: '<a><span><svg></svg>9.9</span></a>'
            '<p><svg></svg>9.9</p><p><span><svg></svg>٦.١</span></p>'
            '<dl><dt><span><svg></svg>7.1</span></dt></dl>',
        tail: '', rating: 8.5, badge: 6.1, expected: 6.1,
      ),
      (
        phase: 'linked_parent_svg',
        head: '',
        tail: _invalidBadges + _linkedChildScore,
        rating: 8.5, badge: 7.7, expected: 7.7,
      ),
      (
        phase: 'zero_json_fallback',
        head: '<span><svg></svg>0</span><span><svg></svg>+5</span>'
            '<span><svg></svg>-5</span><span><svg></svg>5e0</span>'
            '<span><svg></svg>٥٫١</span>',
        tail: _invalidBadges,
        rating: 0, badge: null, expected: 0,
      ),
      (
        phase: 'null_json_fallback',
        head: '', tail: _invalidBadges,
        rating: 11, badge: null, expected: null,
      ),
      (
        phase: 'normal_json_fallback',
        head: '', tail: _invalidBadges,
        rating: 8.5, badge: null, expected: 8.5,
      ),
      (
        phase: 'foreign_dom_and_template',
        head: '<template><span><svg></svg>not a score</span></template>'
            '<svg><foreignObject><p><span><svg></svg>7.1</span></p></foreignObject></svg>',
        tail: '<span><svg></svg>6.2</span>',
        rating: 8.5, badge: 7.1, expected: 7.1,
      ),
    ];
    final allResults = <Object?>[];
    final requests = <String>[];
    for (final c in cases) {
      final source = _page(
        episodes: 2, head: c.head, tail: c.tail, jsonRating: c.rating,
      );
      final plans = _plans(source);
      // Explicit independent expected score, plus real pinned CSS identity
      // and exact old/candidate work oracle used by actual provider counts.
      expect(plans.score, c.badge, reason: c.phase);
      final previousRequests = requests.length;
      final provider = WitanimeProvider((uri, {cancelToken}) async {
        expect(cancelToken, isNull);
        expect(uri.toString(), _url);
        requests.add(uri.toString());
        return source;
      });
      final before = _counts(provider);
      final details = await provider.getDetails('/anime/work');
      _expectDetails(details, 2, c.expected);
      expect(requests.length, previousRequests + 1);
      _assertWork(provider, before, c.phase, _stock ? plans.old : plans.folded);
      allResults.add([c.phase, details.toJson()]);
    }
    expect(requests, List<String>.filled(cases.length, _url));
    _report('edge_cases', allResults, requests);
  });

  test('invalid work, transport failure and fresh retry retain exact behavior', () async {
    var mode = 'missing';
    final requests = <String>[];
    final source = _page(episodes: 2, tail: _linkedChildScore);
    final plans = _plans(source);
    expect(plans.score, 7.7);
    final provider = WitanimeProvider((uri, {cancelToken}) async {
      expect(cancelToken, isNull);
      expect(uri.toString(), _url);
      requests.add(uri.toString());
      return switch (mode) {
        'missing' => '<html><body>Missing main</body></html>',
        'title' => '<main><h2>Missing title</h2></main>',
        'error' => throw StateError('fixture transport failure'),
        _ => source,
      };
    });
    final before = _counts(provider);
    await expectLater(provider.getDetails('https://outside.test/anime/work'),
        throwsFormatException);
    expect(requests, isEmpty);
    await expectLater(
      provider.getDetails('/anime/work'),
      throwsA(isA<FormatException>().having(
        (error) => error.message, 'message', 'Witanime main content missing',
      )),
    );
    mode = 'title';
    await expectLater(
      provider.getDetails('/anime/work'),
      throwsA(isA<FormatException>().having(
        (error) => error.message, 'message', 'Witanime work title missing',
      )),
    );
    mode = 'error';
    await expectLater(
      provider.getDetails('/anime/work'),
      throwsA(isA<StateError>().having(
        (error) => error.message, 'message', 'fixture transport failure',
      )),
    );
    expect(requests, [_url, _url, _url]);
    expect(_counts(provider), before);
    mode = 'found';
    final details = await provider.getDetails('/anime/work');
    _expectDetails(details, 2, 7.7);
    expect(requests, [_url, _url, _url, _url]);
    _assertWork(provider, before, 'retry', _stock ? plans.old : plans.folded);
    _report('retry', details.toJson(), requests);
  });
}
