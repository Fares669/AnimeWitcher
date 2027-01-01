import 'dart:convert';

import 'package:animewitcher/core/account/firestore_rest_client.dart'
    show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_manga_mapping.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';
import 'package:html_unescape/html_unescape.dart';

import '../../../support/memory_storage_service.dart';
import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_MANGA_HTML_STRIP_STOCK');
const _base = 'https://animewitcher.com/manga/';
typedef _Work = ({int calls, int guards, int replacements});
_Work? _work() => null;

String _sha(Object? value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

_Work _expected(int calls, int decoded, int markup) => (
  calls: calls,
  guards: _stock ? 0 : decoded,
  replacements: _stock ? decoded : markup,
);

void _check(String phase, _Work? before, int calls, int decoded, int markup) {
  final now = _work();
  if (before == null || now == null) return;
  final actual = (
    calls: now.calls - before.calls,
    guards: now.guards - before.guards,
    replacements: now.replacements - before.replacements,
  );
  expect(actual, _expected(calls, decoded, markup), reason: phase);
  debugPrintSynchronously(
    'MANGA_HTML_STRIP_COUNT stock=$_stock phase=$phase '
    'calls=${actual.calls} guards=${actual.guards} replacements=${actual.replacements}',
  );
}

// Independent pinned HtmlUnescape + original regex oracle. selected is the
// manually expected field's text before decode, not candidate projection.
({String? description, bool markup}) _old(String? selected) {
  final decoded = HtmlUnescape().convert((selected ?? '').trim());
  final text = decoded.replaceAll(RegExp(r'<[^>]+>'), '').trim();
  return (description: text.isEmpty ? null : text, markup: decoded.contains('<'));
}

class _Story {
  const _Story(this.id, this.fields, this.selected, this.expected);
  final String id;
  final Map<String, Object?> fields;
  final String? selected;
  final String? expected;
}

const _stories = <_Story>[
  _Story('missing', {}, null, null),
  _Story('explicit_null', {'story': null}, null, null),
  _Story('empty', {'story': '  ', 'story_ar': 'Ignored'}, '  ', null),
  _Story('plain', {'story': '  قصة &amp; تفاصيل  '},
      '  قصة &amp; تفاصيل  ', 'قصة & تفاصيل'),
  _Story('tagged', {'story': '<p>Plain &amp; text</p>'},
      '<p>Plain &amp; text</p>', 'Plain & text'),
  _Story('escaped', {'story': '&lt;b&gt;escaped&lt;/b&gt;'},
      '&lt;b&gt;escaped&lt;/b&gt;', 'escaped'),
  _Story('numeric_entity', {'story': '&#60;i&#62;numeric&#60;/i&#62;'},
      '&#60;i&#62;numeric&#60;/i&#62;', 'numeric'),
  _Story('unclosed', {'story': 'literal <open'}, 'literal <open', 'literal <open'),
  _Story('literal_gt', {'story': 'literal > &gt;'}, 'literal > &gt;', 'literal > >'),
  _Story('angle_pair', {'story': '<>'}, '<>', '<>'),
  _Story('regex_quirk', {'story': '2 < 3 &gt; 1'}, '2 < 3 &gt; 1', '2  1'),
  _Story('unicode_space', {'story': ' \u2003قصة\u00a0 '},
      ' \u2003قصة\u00a0 ', 'قصة'),
  _Story('localized', {
    'story': {'ar': ' ', 'arabic': null, 'en': '&lt;em&gt;English&lt;/em&gt;'},
  }, '&lt;em&gt;English&lt;/em&gt;', 'English'),
  _Story('story_ar', {'story': null, 'story_ar': {'ar': ' قصة بديلة '}},
      ' قصة بديلة ', 'قصة بديلة'),
  _Story('nested_story', {'details': {'story': '<p>Nested</p>'}},
      '<p>Nested</p>', 'Nested'),
  _Story('number', {'story': 42}, '42', '42'),
  _Story('bool', {'story': false}, 'false', 'false'),
  _Story('list', {'story': ['<i>One</i>', 'Two']},
      '[<i>One</i>, Two]', '[One, Two]'),
  _Story('unknown_locales', {'story': {'ja': 'Ignored', 'ko': 'Ignored'}}, null, null),
];

Map<String, Object?> _fields(_Story story) => {
  'name': 'Story ${story.id}',
  'type': 'مانجا',
  'poster_uri': 'https://fixture.invalid/${story.id}.webp',
  'details': {'year': '2025', 'state': 'مستمر'},
  ...story.fields,
};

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
  bool rejectNext = false;
  final responses = <Object>[];

  ResponseBody _respond(RequestOptions request) {
    final uri = request.uri;
    expect(request.method, 'GET');
    expect(uri.host, 'firestore.googleapis.com');
    expect(uri.path, contains('/documents/manga_list/'));
    expect(uri.query, isEmpty);
    expect(request.headers['Accept'], 'application/json');
    expect(request.headers['Authorization'], isNull);
    final id = uri.pathSegments.last;
    final story = _stories.firstWhere((s) => s.id == id);
    final deny = rejectNext;
    rejectNext = false;
    final body = jsonEncode(deny
        ? {'error': {'code': 403, 'status': 'PERMISSION_DENIED'}}
        : {'fields': FirestoreValueCodec.encodeFields(_fields(story))});
    responses.add({
      'status': deny ? 403 : 200,
      'bytes': utf8.encode(body).length,
      'sha': sha256.convert(utf8.encode(body)).toString(),
    });
    return ResponseBody.fromString(body, deny ? 403 : 200,
        headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});
  }

  String requestSha(int start) => _sha([
    for (final r in adapter.requests.skip(start))
      {
        'method': r.method, 'url': r.uri.toString(),
        'accept': r.headers['Accept'], 'ua': r.headers['User-Agent'],
        'auth': r.headers['Authorization'], 'body': r.data,
      },
  ]);
}

void _expectItem(MultimediaItem item, _Story story) {
  expect(item.title, 'Story ${story.id}');
  expect(item.url, '$_base${story.id}');
  expect(item.contentType, MultimediaContentType.manga);
  expect(item.provider, 'com.fares669.animewitcher.native');
  expect(item.catalogType, 'مانجا');
  expect(item.posterUrl, 'https://fixture.invalid/${story.id}.webp');
  expect(item.description, story.expected);
  expect(item.description, _old(story.selected).description);
}

void _result(_Fixture f, String phase, int start, Object? dto, int requests) {
  expect(f.adapter.requests.length - start, requests);
  expect(f.responses.length, f.adapter.requests.length);
  debugPrintSynchronously(
    'MANGA_HTML_STRIP_RESULT stock=$_stock phase=$phase requests=$requests '
    'json_sha=${_sha(dto)} request_sha=${f.requestSha(start)} '
    'response_sha=${_sha(f.responses.skip(start).toList())}',
  );
}

MultimediaItem _direct(Object? story) => mapAnimeWitcherMangaHit({
  'objectID': 'direct', 'name': 'Direct', 'story': story,
});

class _Observed {
  _Observed(this.read);
  final String Function(int count) read;
  int calls = 0;
  @override
  String toString() => read(++calls);
}

class _ObservedKey {
  int calls = 0;
  @override
  String toString() {
    calls++;
    return 'ar';
  }
}

List<Map<String, Object?>> _chapterJson(Iterable<MangaChapter> chapters) =>
    [for (final chapter in chapters) chapter.toJson()];

void main() {
  test('actual Firestore manga synopsis variants, cache and wire parity', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final before = _work();
    final items = <MultimediaItem>[];
    for (final story in _stories) {
      final item = await f.provider.getMangaDetails('$_base${story.id}');
      _expectItem(item, story);
      items.add(item);
    }
    final json = items.map((item) => item.toJson()).toList();
    final markup = _stories.where((s) => _old(s.selected).markup).length;
    // Actual decoded tags + entity-created tags, malformed/literal '<' and
    // localized/list text. Other stories remain entirely on the plain path.
    expect(markup, 9);
    _check('wire_cold', before, _stories.length, _stories.length, markup);
    _result(f, 'wire_cold', 0, json, _stories.length);

    final warmBefore = _work();
    for (var i = 0; i < _stories.length; i++) {
      expect(await f.provider.getMangaDetails('$_base${_stories[i].id}'), same(items[i]));
    }
    _check('wire_warm', warmBefore, 0, 0, 0);
    _result(f, 'wire_warm', _stories.length, json, 0);
  });

  test('denied full detail is not projected or cached; successful retry unchanged', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final story = _stories.firstWhere((s) => s.id == 'escaped');
    f.rejectNext = true;
    final denialBefore = _work();
    await expectLater(f.provider.getMangaDetails('$_base${story.id}'), throwsStateError);
    _check('wire_denied', denialBefore, 0, 0, 0);
    _result(f, 'wire_denied', 0, null, 1);

    final retryBefore = _work();
    final item = await f.provider.getMangaDetails('$_base${story.id}');
    _expectItem(item, story);
    _check('wire_retry', retryBefore, 1, 1, 1);
    _result(f, 'wire_retry', 1, item.toJson(), 1);
    final warmBefore = _work();
    expect(await f.provider.getMangaDetails('$_base${story.id}'), same(item));
    _check('wire_retry_warm', warmBefore, 0, 0, 0);
    _result(f, 'wire_retry_warm', 2, item.toJson(), 0);
  });

  test('malformed entities, unmatched brackets, and Unicode preserve pinned decoder outcome', () {
    final before = _work();
    final inputs = <String>[
      '&amp;lt;b&amp;gt;double&amp;lt;/b&amp;gt;',
      'bad &lt;tag still open',
      '&#x3c;b&#x3e;hex&#x3c;/b&#x3e;',
      '&#160; &lt;b&gt;edge&lt;/b&gt; &#160;',
      'first <\nspan>line</\nspan> after',
      '<<x>>',
      'unknown &not-a-real-entity; end',
      '&#x110000;',
      '&#1114112;',
      '&#xD800;',
      String.fromCharCodes([0xd800, 0x20, 0x3e]),
      ' \u2029\u202f<strong>نص</strong>\u3000 ',
      'emoji \u{1F642} &gt;',
      ' \u2003 ',
    ];
    var decoded = 0;
    var markup = 0;
    final results = <Object?>[];
    for (final value in inputs) {
      ({String? description, bool markup})? expected;
      Object? error;
      try {
        expected = _old(value);
      } catch (e) {
        error = e;
      }
      if (error != null) {
        // Preserve any actual pinned decoder exception before the new guard.
        Object? observed;
        try {
          _direct(value);
        } catch (e) {
          observed = e;
        }
        expect(observed?.runtimeType, error.runtimeType);
        expect(observed.toString(), error.toString());
        results.add({'error': error.runtimeType.toString(), 'message': error.toString()});
      } else {
        final oracle = expected!;
        decoded++;
        if (oracle.markup) markup++;
        final item = _direct(value);
        expect(item.description?.codeUnits.toList(), oracle.description?.codeUnits.toList());
        results.add({'dto': item.toJson(), 'codeUnits': item.description?.codeUnits.toList()});
      }
    }
    _check('decoder_edges', before, inputs.length, decoded, markup);
    debugPrintSynchronously(
      'MANGA_HTML_STRIP_DIRECT stock=$_stock phase=decoder_edges '
      'json_sha=${_sha(results)}',
    );
  });

  test('custom and localized story coercion/order/throw remain exact', () {
    final raw = _Observed((n) =>
        n == 1 ? '&lt;b&gt;First&lt;/b&gt;' : ' Plain $n ');
    final before = _work();
    final first = _direct(raw);
    expect(first.description, 'First');
    expect(raw.calls, 1);
    final second = _direct(raw);
    expect(second.description, 'Plain 2');
    expect(raw.calls, 2);

    final key = _ObservedKey();
    final blank = _Observed((_) => '   ');
    final localized = _Observed((_) => '&lt;i&gt;Fallback&lt;/i&gt;');
    final never = _Observed((_) => throw StateError('Unexpected locale'));
    final mapped = _direct(<Object?, Object?>{
      key: blank, 'en': localized, 'english': never,
    });
    expect(mapped.description, 'Fallback');
    expect([key.calls, blank.calls, localized.calls, never.calls], [1, 1, 1, 0]);

    final failure = StateError('Synthetic raw story error');
    final throwing = _Observed((_) => throw failure);
    expect(() => _direct(throwing), throwsA(same(failure)));
    expect(throwing.calls, 1);
    // First/second/localized decoded; throwing never reaches guard/replacer.
    _check('custom', before, 4, 3, 2);
    debugPrintSynchronously(
      'MANGA_HTML_STRIP_DIRECT stock=$_stock phase=custom '
      'json_sha=${_sha([first.toJson(), second.toJson(), mapped.toJson(),
          raw.calls, key.calls, blank.calls, localized.calls, never.calls,
          throwing.calls, failure.toString()])}',
    );
  });

  test('raw Madara labels/date and WordPress labels retain exact parser outputs', () {
    final madaraBefore = _work();
    final madara = parseMangaLekChapters(
      mangaId: 'm',
      documentUrl: 'https://mangalik.net/manga/strip-series/',
      html: '''
<li class="wp-manga-chapter"><a href="/chapter-1/">Plain الفصل 1</a><span class="chapter-release-date">2026-01-01</span></li>
<li class="wp-manga-chapter"><a href="/chapter-2/">&lt;b&gt;الفصل 2&lt;/b&gt;</a><span class="chapter-release-date">&lt;i&gt;2026-01-02&lt;/i&gt;</span></li>
<li class="wp-manga-chapter"><a href="/special/">Special &gt; extra</a></li>
<li class="wp-manga-chapter"><a href="/empty/"><b></b></a></li>
<li class="wp-manga-chapter"><a href="/chapter-1/">&lt;i&gt;Ignored duplicate&lt;/i&gt;</a></li>
''',
    );
    expect(madara.map((c) => c.id), ['chapter-1', 'chapter-2', 'special']);
    expect(madara.map((c) => c.name), ['Plain الفصل 1', 'الفصل 2', 'Special > extra']);
    expect(madara.map((c) => c.number), [1.0, 2.0, null]);
    expect(madara.map((c) => c.publishedAt), [DateTime(2026, 1, 1), DateTime(2026, 1, 2), null]);
    _check('madara', madaraBefore, 7, 7, 3);

    final archiveBefore = _work();
    final archive = parseMangaLekArchiveChapters(
      mangaId: 'm',
      documentUrl: 'https://manga-leko.net/tag/strip-series/',
      html: '''
<a href="/strip-series-a/">Book الفصل 1</a>
<a href="/strip-series-b/"> &lt;b&gt;Book الفصل 2&lt;/b&gt; </a>
<a href="/strip-series-c/">Book الفصل 3 &gt; 0</a>
<a href="/strip-series-d/">Broken &lt;open الفصل 4</a>
<a href="/strip-series-empty/"><b></b></a>
<a href="/unrelated-99/">Ignored الفصل 99</a>
''',
    );
    expect(archive.map((c) => c.id), ['strip-series-d', 'strip-series-c', 'strip-series-b', 'strip-series-a']);
    expect(archive.map((c) => c.name), ['Broken <open الفصل 4', 'Book الفصل 3 > 0', 'Book الفصل 2', 'Book الفصل 1']);
    expect(archive.map((c) => c.number), [4.0, 3.0, 2.0, 1.0]);
    expect(archive.map((c) => c.publishedAt), everyElement(isNull));
    _check('archive', archiveBefore, 5, 5, 3);
    debugPrintSynchronously(
      'MANGA_HTML_STRIP_DIRECT stock=$_stock phase=chapter_labels '
      'json_sha=${_sha([_chapterJson(madara), _chapterJson(archive)])}',
    );
  });
}
