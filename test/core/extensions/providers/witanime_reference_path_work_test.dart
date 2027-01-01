import 'dart:convert';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

const _stock = bool.fromEnvironment('AW_WITANIME_REFERENCE_PATH_STOCK');
final _origin = Uri.https('witanime.site');
typedef _Ref = ({Uri work, Uri? watch, bool movie});
typedef _Work = ({int copies, int entries, int checked});

// Actual source probes are temporarily enabled in paired CI only.
_Work? _counts() => null;

String _digest(Object input) =>
    sha256.convert(utf8.encode(jsonEncode(input))).toString();

void _checkWork(
  String phase,
  _Work? before, {
  required int copies,
  required int entries,
  required int checked,
}) {
  final after = _counts();
  if (before == null || after == null) return;
  final copied = after.copies - before.copies;
  final slots = after.entries - before.entries;
  final validations = after.checked - before.checked;
  expect(copied, _stock ? copies : 0, reason: phase);
  expect(slots, _stock ? entries : 0, reason: phase);
  expect(validations, checked, reason: phase);
  debugPrintSynchronously(
    'WITANIME_REFERENCE_PATH_COUNT stock=$_stock phase=$phase '
    'copied_lists=$copied copied_entries=$slots checked_segments=$validations',
  );
}

// The exact old admission and route oracle, using the actual pinned Dart
// Uri implementation (not an approximate manual URI parser). Both the
// pinned stock production path and candidate must match it case-by-case.
_Ref? _oldReference(
  String raw, {
  void Function(int)? onCopy,
  void Function()? onCheck,
}) {
  final parsed = Uri.tryParse(raw.trim());
  if (parsed == null || raw.trim().isEmpty) return null;
  final resolved = _origin.resolveUri(parsed);
  final https = resolved.scheme == 'https' &&
          resolved.hasAuthority &&
          resolved.host.isNotEmpty &&
          resolved.userInfo.isEmpty &&
          resolved.port == 443
      ? resolved
      : null;
  final uri = https?.host == _origin.host ? https!.removeFragment() : null;
  if (uri == null) return null;
  final parts = uri.pathSegments.toList();
  onCopy?.call(parts.length);
  if (parts.isNotEmpty && parts.last.isEmpty) parts.removeLast();
  if (parts.any((segment) {
    onCheck?.call();
    return segment.isEmpty ||
        segment.contains('/') ||
        segment.contains(r'\') ||
        segment == '.' ||
        segment == '..';
  })) {
    return null;
  }
  final (movie, slug, watch) = switch (parts) {
    ['anime', final slug] => (false, slug, false),
    ['movie', final slug] => (true, slug, false),
    ['watch', 'movie', final slug] => (true, slug, true),
    ['watch', final slug, _] => (false, slug, true),
    _ => (false, '', false),
  };
  if (slug.isEmpty) return null;
  return (
    work: Uri(
      scheme: 'https',
      host: _origin.host,
      pathSegments: [movie ? 'movie' : 'anime', slug],
    ),
    watch: watch
        ? Uri(scheme: 'https', host: _origin.host, pathSegments: parts)
        : null,
    movie: movie,
  );
}

Object? _snapshot(_Ref? Function() read) {
  try {
    final result = read();
    if (result == null) return null;
    return {
      'work': result.work.toString(),
      'watch': result.watch?.toString(),
      'movie': result.movie,
    };
  } catch (error) {
    return {
      'errorType': error.runtimeType.toString(),
      'message': error.toString(),
    };
  }
}

const _parts = <String>[
  'slug', 'movie', 'anime', 'a%20b', '%20', '%252F', '%2F', '%5C',
  '%252E', '.', '..', '%2E', '%2E%2E', '%FF', 'عربي', '%00',
  '', 'x%3Fy%23z', 'a+b', '%2525',
];
const _episodes = <String>[
  '1', '12.5', '٣', '%2F', '%5C', '%252F',
  '%20', '%FF', '', '.', '..', 'movie',
];
const _tails = <String>['', '/', '//'];

String _canonicalWatch(String token) => Uri(
  scheme: 'https',
  host: 'witanime.site',
  pathSegments: ['watch', 'edge slug', token],
).toString();

const _mixedRoute = '/watch/edge%20slug/1/?ignored=x#fragment';
const _mixedWork = 'https://witanime.site/anime/edge%20slug';

String _mixedHtml({required bool malformed}) => '''
<main>
<h1>Edge work</h1>
<div data-episode-list>
<a data-version="dub" href="/watch/edge%20slug/1/">Episode One</a>
<a href="/watch/edge%20slug/1?ref=duplicate">Duplicate</a>
<a href="/watch/edge%20slug/2">الحلقة 2 والأخيرة</a>
<a href="/watch/edge%20slug/%D9%A3/">شاهد الآن</a>
<a href="/watch/edge%20slug/%252F/">Special token</a>
<a href="/watch/edge%20slug/4//">Repeated slash</a>
<a href="/watch/edge%20slug/%2F">Decoded slash</a>
<a href="/watch/edge%20slug/%5C/">Decoded backslash</a>
<a href="https://outside.test/watch/edge%20slug/7">Foreign</a>
<a href="/watch/other/1/">Wrong work</a>
<a href="https://alice@witanime.site/watch/edge%20slug/9/">User info</a>
${malformed ? '<a href="/watch/%FF/usable/">Malformed previous segment</a>' : ''}
</div>
<section><h2>ذات صلة</h2><a href="/movie/related/"><img src="/posters/related.jpg"><h3>Related film</h3></a></section>
<section><h2>قد يعجبك أيضًا</h2>
<a href="/anime/suggested//"><h3>Rejected repeated slash</h3></a>
<a href="/anime/suggested/"><img src="/posters/suggested.jpg"><h3>Suggested</h3></a>
</section>
</main>''';

void _assertMixed(MultimediaItem item) {
  expect(item.title, 'Edge work');
  expect(item.url, _mixedWork);
  expect(item.provider, WitanimeProvider.id);
  expect(item.contentType, MultimediaContentType.anime);
  expect(item.episodes!.map((episode) => episode.toJson()).toList(), [
    Episode(
      name: 'Special token',
      url: _canonicalWatch('%2F'),
      episode: 0,
      serverName: 'Special token',
    ).toJson(),
    Episode(
      name: 'Episode One',
      url: _canonicalWatch('1'),
      episode: 1,
      serverName: 'Episode One',
      serverNumber: '1',
      dubStatus: DubStatus.dubbed,
    ).toJson(),
    Episode(
      name: 'الحلقة 2 والأخيرة',
      url: _canonicalWatch('2'),
      episode: 2,
      serverName: 'الحلقة 2 والأخيرة',
      serverNumber: '2',
      isFinal: true,
    ).toJson(),
    Episode(
      name: 'الحلقة 3',
      url: _canonicalWatch('٣'),
      episode: 3,
      serverName: 'الحلقة 3',
      serverNumber: '3',
    ).toJson(),
  ]);
  expect(item.related, hasLength(1));
  expect(item.related!.single.title, 'Related film');
  expect(item.related!.single.url, 'https://witanime.site/movie/related');
  expect(item.related!.single.contentType, MultimediaContentType.movie);
  expect(item.recommendations, hasLength(1));
  expect(item.recommendations!.single.title, 'Suggested');
  expect(item.recommendations!.single.url, 'https://witanime.site/anime/suggested');
}

void main() {
  test('all decoded Witanime path shapes and authority checks match pinned old route oracle', () {
    final inputs = <String>[
      '', ' ', '/', '/anime', '/movies', '/watch', '/anime//slug',
      '/anime/slug?foo=1#part', 'anime/slug', './anime/slug',
      '../anime/slug', r'/watch\slug\1', '/Anime/slug', '/WATCH/slug/1',
      '/watch/movie/slug', '/watch/movie/slug/', '/watch/movie',
      '/watch/movie/slug//', '/watch/slug/1/extra',
      'https://witanime.site/anime/slug',
      'https://WITANIME.SITE:443/anime/slug#fragment',
      'https://witanime.site:444/anime/slug',
      'https://alice@witanime.site/anime/slug',
      'https://www.witanime.site/anime/slug',
      'https://outside.test/anime/slug',
      'http://witanime.site/anime/slug',
      'ftp://witanime.site/anime/slug',
      '//witanime.site/anime/slug/',
      '//outside.test/anime/slug/',
      'data:text/plain,invalid',
      'http://[', 'https://witanime.site/anime/%FF',
      'https://witanime.site/bad/%FF/extra',
      '/anime/bad%', '/anime/a%3Fb', '/anime/a%23b',
      for (final prefix in ['anime', 'movie', 'watch'])
        for (final slug in _parts)
          for (final tail in _tails) '/$prefix/$slug$tail',
      for (final slug in _parts)
        for (final episode in _episodes)
          for (final tail in _tails) '/watch/$slug/$episode$tail',
    ];
    final before = _counts();
    var expectedCopies = 0;
    var expectedEntries = 0;
    var expectedChecks = 0;
    final results = <Map<String, Object?>>[];
    for (final input in inputs) {
      final expected = _snapshot(() => _oldReference(
        input,
        onCopy: (length) {
          expectedCopies++;
          expectedEntries += length;
        },
        onCheck: () {
          expectedChecks++;
        },
      ));
      final actual = _snapshot(() => WitanimeProvider.parseCatalogLink(input));
      expect(actual, expected, reason: input);
      results.add({'input': input, 'result': actual});
    }
    expect(inputs.length, greaterThan(900));
    expect(expectedCopies, greaterThan(0));
    expect(expectedChecks, greaterThan(0));
    _checkWork('matrix', before,
        copies: expectedCopies, entries: expectedEntries, checked: expectedChecks);
    debugPrintSynchronously(
      'WITANIME_REFERENCE_PATH_MATRIX stock=$_stock '
      'cases=${inputs.length} oracle_copies=$expectedCopies '
      'oracle_entries=$expectedEntries oracle_checks=$expectedChecks '
      'result_sha=${_digest(results)}',
    );

    // Explicit independent invariants on the most security-sensitive and
    // canonical shape boundaries, outside the measured matrix delta.
    final movie = WitanimeProvider.parseCatalogLink('/watch/movie/slug/')!;
    expect(movie.movie, isTrue);
    expect(movie.work.toString(), 'https://witanime.site/movie/slug');
    expect(movie.watch?.toString(), 'https://witanime.site/watch/movie/slug');
    final anime = WitanimeProvider.parseCatalogLink('/watch/slug/%252F/?x=1#f')!;
    expect(anime.movie, isFalse);
    expect(anime.work.toString(), 'https://witanime.site/anime/slug');
    expect(anime.watch?.toString(), 'https://witanime.site/watch/slug/%252F');
    for (final input in [
      '/watch/slug/1//', '/anime//slug', '/anime/a%2Fb',
      '/watch/slug/%5C', '/watch/slug/1/extra',
      'http://witanime.site/anime/slug',
      'https://witanime.site:444/anime/slug',
      'https://alice@witanime.site/anime/slug',
      'https://outside.test/anime/slug',
    ]) {
      expect(WitanimeProvider.parseCatalogLink(input), isNull, reason: input);
    }
    expect(() => WitanimeProvider.parseCatalogLink('/anime/%FF'),
        throwsFormatException);
    expect(() => WitanimeProvider.parseCatalogLink('/bad/%FF/extra'),
        throwsFormatException);
  });

  test('raw Witanime details retain exact trailing watch IDs, filters, malformed error and fresh retry', () async {
    var malformed = false;
    final requests = <String>[];
    final provider = WitanimeProvider((uri, {cancelToken}) async {
      expect(cancelToken, isNull);
      expect(uri.toString(), _mixedWork);
      requests.add(uri.toString());
      return _mixedHtml(malformed: malformed);
    });

    final before = _counts();
    final first = await provider.getDetails(_mixedRoute);
    _assertMixed(first);
    expect(requests, [_mixedWork]);
    _checkWork('raw_cold', before, copies: 13, entries: 48, checked: 38);

    malformed = true;
    final failureBefore = _counts();
    await expectLater(provider.getDetails(_mixedRoute), throwsFormatException);
    expect(requests, [_mixedWork, _mixedWork]);
    // Invalid UTF-8 getter throws before copying/checking its path; no
    // related or recommendations route projection is reached.
    _checkWork('raw_malformed', failureBefore,
        copies: 10, entries: 38, checked: 31);

    malformed = false;
    final retryBefore = _counts();
    final retry = await provider.getDetails(_mixedRoute);
    _assertMixed(retry);
    expect(retry.toJson(), first.toJson());
    expect(requests, [_mixedWork, _mixedWork, _mixedWork]);
    _checkWork('raw_retry', retryBefore, copies: 13, entries: 48, checked: 38);
    debugPrintSynchronously(
      'WITANIME_REFERENCE_PATH_RAW stock=$_stock requests=${requests.length} '
      'dto_sha=${_digest(first.toJson())} retry_sha=${_digest(retry.toJson())} '
      'request_sha=${_digest(requests)}',
    );
  });
}
