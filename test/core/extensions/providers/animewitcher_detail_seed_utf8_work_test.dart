import 'dart:convert';

import 'package:animewitcher/core/account/firestore_rest_client.dart'
    show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_DETAIL_SEED_UTF8_STOCK');
const _native = 'com.fares669.animewitcher.native';
const _prefix =
    'projects/animewitcher-1c66d/databases/(default)/documents/anime_list/';
const _mask = <String>[
  'name', 'english_title', 'story', 'description',
  'details.story', 'details.description', 'details.english_title',
  'poster.original', 'poster.full', 'poster.extraLarge', 'poster.extra_large',
  'poster.extralarge', 'poster.xlarge', 'poster.large', 'poster.medium',
  'poster_uri', 'cover_uri', 'poster_url_aniList', 'posterUrlAniList',
  'type', 'details.type', 'state', 'status', 'details.state',
  'details.status', 'year', 'details.year', 'details.season',
  'details.season_name', 'details.seasonName', 'details.eps_num',
  'details.episodes', 'details.source', 'source', 'details.duration',
  'duration', 'details.age', 'details.age_rating', 'details.content_rating',
  'tags', 'details.mal_mean', 'details.mal_score', 'mal_id', 'malId',
  'malID', 'details.mal_id', 'details.malId', 'details.malID', 'rating.rate',
  'imdb_id', 'imdbId', 'imdbID', 'details.imdb_id', 'details.imdbId',
  'details.imdbID', 'imdb_rate', 'imdbRate', 'imdb_score', 'imdbScore',
  'details.imdb_rate', 'details.imdbRate', 'details.imdb_score',
  'details.imdbScore',
];

typedef _Work = ({int calls, int bytes});

// Temporary paired CI connects actual source counters. Ordinary regression
// does not need instrumentation in production.
_Work? _counts(AnimeWitcherNativeProvider provider) => null;

String _repeat(String value, int n) => List<String>.filled(n, value).join();
String _url(String id) =>
    'https://animewitcher.com/watch/${Uri.encodeComponent(id)}';
String _sha(Object? value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

class _Storage extends MemoryStorageService {
  @override
  bool isHighQualityPostersEnabled() => false;
}

MultimediaItem _item(
  String label,
  String id, {
  String? rawUrl,
  String? provider = _native,
  MultimediaContentType type = MultimediaContentType.anime,
  List<String>? tags,
}) => MultimediaItem(
  title: 'Original $label',
  url: rawUrl ?? _url(id),
  posterUrl: 'https://fixture.invalid/card.jpg',
  contentType: type,
  provider: provider,
  status: ShowStatus.upcoming,
  tags: tags,
  episodeBadge: '12',
  relationLabel: 'Sequel',
  syncData: const {'existing': 'kept'},
);

class _Case {
  const _Case(this.label, this.card, this.boundId, this.acceptedId);
  final String label;
  final MultimediaItem card;
  // Independent expected exact ID reaching the old UTF8 byte-bound test;
  // may be rejected by that bound. Null means an earlier gate rejects.
  final String? boundId;
  final String? acceptedId;
}

_Case _case(
  String label,
  String id, {
  String? rawUrl,
  String? provider = _native,
  MultimediaContentType type = MultimediaContentType.anime,
  List<String>? tags,
  bool reachesBound = true,
  bool accepted = true,
}) => _Case(
  label,
  _item(label, id, rawUrl: rawUrl, provider: provider, type: type, tags: tags),
  reachesBound ? id : null,
  reachesBound && accepted ? id : null,
);

List<_Case> _cases() => [
  _case('ascii', 'small'),
  _case('movie', 'film', type: MultimediaContentType.movie),
  _case('series', 'series', type: MultimediaContentType.series),
  _case('legacy provider', 'legacy', provider: 'AnimeWitcher'),
  _case('arabic', 'عنوان الأنمي'),
  _case('ascii500', _repeat('a', 500)),
  _case('cjk500', _repeat('界', 500)),
  _case('hebrew500', _repeat('א', 500)),
  _case('emoji250', _repeat('😀', 250)),
  _case('trim', 'trim',
      rawUrl: 'https://animewitcher.com/watch/%20trim%20'),
  _case('legacy URL', 'older',
      rawUrl: 'http://www.animewitcher.com/WATCH/older?x=1#part'),
  _case('literal percent', 'literal%2F'),
  _case('repaired percent', 'bad%zz',
      rawUrl: 'https://animewitcher.com/watch/bad%zz'),
  _case('card adult', 'card-adult', tags: const ['Ecchi']),
  _case('source adult', 'source-adult'),
  _case('ascii501', _repeat('a', 501)),
  _case('ascii1500', _repeat('a', 1500)),
  _case('ascii1501', _repeat('a', 1501), accepted: false),
  _case('cjk501', _repeat('界', 501), accepted: false),
  _case('latin750', _repeat('é', 750)),
  _case('latin751', _repeat('é', 751), accepted: false),
  _case('emoji375', _repeat('😀', 375)),
  _case('emoji376', _repeat('😀', 376), accepted: false),
  _case('mixed1500', '${_repeat('界', 499)}abc'),
  _case('mixed1501', '${_repeat('界', 499)}abcd', accepted: false),
  _case('slash', 'a/b', reachesBound: false),
  _case('backslash', r'a\b', reachesBound: false),
  _case('control', 'a\u0000b', reachesBound: false),
  _case('delete', 'a\u007fb', reachesBound: false),
  _case('dot', '.', reachesBound: false),
  _case('dotdot', '..', reachesBound: false),
  _case('blank', '', reachesBound: false),
  _case('null provider', 'foreign', provider: null, reachesBound: false),
  _case('other provider', 'foreign', provider: 'Other', reachesBound: false),
  _case('local provider', 'local', provider: 'Local', reachesBound: false),
  _case('manga', 'manga', type: MultimediaContentType.manga, reachesBound: false),
  _case('other type', 'other', type: MultimediaContentType.other, reachesBound: false),
  _case('foreign host', 'foreign', reachesBound: false,
      rawUrl: 'https://fixture.invalid/watch/foreign'),
  _case('nested URL', 'one', reachesBound: false,
      rawUrl: 'https://animewitcher.com/watch/one/two'),
  _case('userinfo', 'one', reachesBound: false,
      rawUrl: 'https://name@animewitcher.com/watch/one'),
  _case('wrong scheme', 'one', reachesBound: false,
      rawUrl: 'ftp://animewitcher.com/watch/one'),
];

class _ChangingAnime extends MultimediaItem {
  _ChangingAnime(this.urls, {MultimediaContentType type = MultimediaContentType.anime})
      : super(
          title: 'Virtual item',
          url: urls.first,
          posterUrl: '',
          provider: _native,
          contentType: type,
        );

  final List<String> urls;
  final reads = <String>[];
  int _index = 0;

  @override
  String? get provider {
    reads.add('provider');
    return super.provider;
  }

  @override
  MultimediaContentType get contentType {
    reads.add('type');
    return super.contentType;
  }

  @override
  String get url {
    reads.add('url');
    return urls[_index++];
  }
}

Map<String, dynamic> _fields(String id, int revision) => {
  'name': 'Title revision $revision',
  'story': 'A &amp; B',
  'poster_uri': 'https://fixture.invalid/poster-$revision.jpg',
  'cover_uri': 'https://fixture.invalid/banner-$revision.jpg',
  'type': 'مسلسل',
  'mal_id': '17',
  'tags': ['أكشن', if (id == 'source-adult') 'Ecchi'],
  'rating': {'rate': 9.44, 'count': 999},
  'details': {
    'state': 'مكتمل',
    'year': 2024,
    'season': 'خريف',
    'eps_num': 12,
    'age': '+17',
    'duration': 23,
    'source': 'مانجا',
    'mal_mean': 8.48,
    'studio': ['Not masked'],
  },
};

class _Fixture {
  _Fixture(Iterable<String> allowed) : allowedIds = allowed.toSet() {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(
      dio, SettingsRepository(_Storage()),
      isEcchiHidden: () => hideEcchi,
      algoliaSearchApiKey: '',
    );
  }

  final Set<String> allowedIds;
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;
  final batches = <List<String>>[];
  bool hideEcchi = false;
  String mode = 'found';
  int revision = 0;

  ResponseBody _respond(RequestOptions request) {
    expect(request.method, 'POST');
    expect(request.uri.host, 'firestore.googleapis.com');
    expect(request.uri.path, endsWith('/documents:batchGet'));
    expect(request.headers['Accept'], 'application/json');
    expect(request.headers['Authorization'], isNull);
    expect(request.responseType, ResponseType.plain);
    final body = request.data as Map<String, dynamic>;
    final docs = (body['documents'] as List<dynamic>).cast<String>();
    final ids = [
      for (final doc in docs)
        if (doc.startsWith(_prefix)) doc.substring(_prefix.length),
    ];
    expect(docs, [for (final id in ids) '$_prefix$id']);
    expect(ids.length, inInclusiveRange(1, 30));
    expect(ids.every(allowedIds.contains), isTrue);
    expect(ids.toSet(), hasLength(ids.length));
    expect(body, {'documents': docs, 'mask': {'fieldPaths': _mask}});
    batches.add(ids);
    if (mode == 'denied') {
      return firestoreNdjson([
        {'error': {'code': 403, 'status': 'PERMISSION_DENIED'}},
      ], status: 403);
    }
    if (mode == 'incomplete') {
      return firestoreNdjson([{'readTime': '2026-01-01T00:00:00Z'}]);
    }
    return firestoreNdjson([
      for (final id in ids.reversed)
        if (mode == 'missing')
          {'missing': '$_prefix$id'}
        else
          {
            'found': {
              'name': '$_prefix$id',
              'fields': FirestoreValueCodec.encodeFields(_fields(id, revision)),
            },
          },
      {'readTime': '2026-01-01T00:00:00Z'},
    ]);
  }

  String get requestSha => _sha([
    for (final r in adapter.requests)
      {
        'method': r.method,
        'uri': r.uri.toString(),
        'accept': r.headers['Accept'],
        'authorization': r.headers['Authorization'],
        'body': r.data,
      },
  ]);
}

void _assertWork(
  _Fixture fixture,
  _Work? before,
  String phase,
  Iterable<String> boundIds,
) {
  final after = _counts(fixture.provider);
  if (before == null || after == null) return;
  // The actual source encoder probe counts allocations/encoded lengths.
  // Oracle counts independently come from explicit expected gate inputs.
  final encoded = [
    for (final id in boundIds)
      if (_stock || id.length > 500) utf8.encode(id).length,
  ];
  final calls = after.calls - before.calls;
  final bytes = after.bytes - before.bytes;
  expect(calls, encoded.length, reason: phase);
  expect(bytes, encoded.fold<int>(0, (sum, n) => sum + n), reason: phase);
  debugPrintSynchronously(
    'DETAIL_SEED_UTF8_COUNT stock=$_stock phase=$phase '
    'encoder_calls=$calls encoded_bytes=$bytes',
  );
}

void _assertSeed(MultimediaItem seed, MultimediaItem original, int revision) {
  expect(seed.title, 'Title revision $revision');
  expect(seed.description, 'A & B');
  expect(seed.posterUrl, 'https://fixture.invalid/poster-$revision.jpg');
  expect(seed.bannerUrl, 'https://fixture.invalid/banner-$revision.jpg');
  expect(seed.url, original.url);
  expect(seed.provider, original.provider);
  expect(seed.episodeBadge, original.episodeBadge);
  expect(seed.relationLabel, original.relationLabel);
  expect(seed.status, ShowStatus.completed);
  expect(seed.year, 2024);
  expect(seed.duration, 23);
  expect(seed.contentRating, '+17');
  expect(seed.syncData?['existing'], 'kept');
  expect(seed.syncData?['malId'], '17');
  expect(seed.syncData?['awMalScore'], '8.48');
  expect(seed.syncData?['awStudio'], isNull);
  expect(seed.episodes, isNull);
}

void _report(_Fixture f, String phase, Object result) {
  debugPrintSynchronously(
    'DETAIL_SEED_UTF8_RESULT stock=$_stock phase=$phase '
    'requests=${f.adapter.requests.length} '
    'json_sha=${_sha(result)} request_sha=${f.requestSha}',
  );
}

void main() {
  test('pinned encoder bound covers UTF16 units, pairs and unpaired replacement', () {
    final malformed = String.fromCharCodes([0xd800, 0x61, 0xdc00]);
    expect(utf8.encode(malformed), [
      0xef, 0xbf, 0xbd, 0x61, 0xef, 0xbf, 0xbd,
    ]);
    final units = <String>[
      'a', 'é', '界', 'א', '😀', '\u0000', '\u007f', '\ufffd',
      String.fromCharCode(0xd800), String.fromCharCode(0xdc00), malformed,
    ];
    final result = <Object?>[];
    for (final unit in units) {
      for (final n in [1, 249, 250, 499, 500, 501, 749, 750, 751, 1500, 1501]) {
        final id = _repeat(unit, n);
        final bytes = utf8.encode(id).length;
        final old = bytes <= 1500;
        final bound = id.length <= 500 || bytes <= 1500;
        expect(bound, old, reason: 'units=${id.length},bytes=$bytes');
        if (id.length <= 500) expect(bytes, lessThanOrEqualTo(1500));
        result.add([id.length, bytes, old]);
      }
    }
    debugPrintSynchronously(
      'DETAIL_SEED_UTF8_BOUND stock=$_stock cases=${result.length} '
      'result_sha=${_sha(result)}',
    );
  });

  test('actual masked seed admission and cached reads preserve Unicode boundaries', () async {
    final cases = _cases();
    final allowed = [for (final c in cases) if (c.acceptedId case final id?) id];
    final bound = [for (final c in cases) if (c.boundId case final id?) id];
    final f = _Fixture(allowed);
    addTearDown(f.dio.close);
    final p = f.provider;

    // Every case predicted to reach the byte guard independently agrees
    // with the old bound. Rejected authority/URL/type cases are separate.
    expect(allowed, [for (final id in bound) if (utf8.encode(id).length <= 1500) id]);
    expect(allowed, hasLength(20));
    expect(bound, hasLength(25));

    final before = _counts(p);
    await p.prefetchDetailsSeeds([
      for (final c in cases) c.card,
      cases.first.card, // duplicate still validates; one authoritative doc.
    ]);
    expect(f.batches, [allowed]);
    expect(f.adapter.requests, hasLength(1));
    _assertWork(f, before, 'boundary_cold', [...bound, cases.first.boundId!]);

    final lookupBefore = _counts(p);
    final first = <Object?>[];
    for (final c in cases) {
      final seed = p.cachedDetailsSeed(c.card);
      if (c.acceptedId == null) {
        expect(seed, isNull, reason: c.label);
      } else {
        expect(seed, isNotNull, reason: c.label);
        _assertSeed(seed!, c.card, 0);
        expect(seed.tags, ['أكشن', if (c.acceptedId == 'source-adult') 'Ecchi']);
      }
      first.add([c.label, seed?.toJson()]);
    }
    _assertWork(f, lookupBefore, 'boundary_lookup', bound);
    expect(f.adapter.requests, hasLength(1));

    final readinessBefore = _counts(p);
    final ready = [for (final c in cases) p.hasCachedDetailsSeed(c.card)];
    expect(ready, [for (final c in cases) c.acceptedId != null]);
    _assertWork(f, readinessBefore, 'boundary_readiness', bound);
    final warmBefore = _counts(p);
    await p.prefetchDetailsSeeds([for (final c in cases) c.card]);
    for (final c in cases) {
      expect(p.pendingDetailsSeed(c.card), isNull);
    }
    final again = [
      for (final c in cases) [c.label, p.cachedDetailsSeed(c.card)?.toJson()],
    ];
    expect(again, first);
    expect(f.adapter.requests, hasLength(1));
    _assertWork(f, warmBefore, 'boundary_warm', [...bound, ...bound, ...bound]);

    // Both card and source content filtering remain live AFTER byte bound.
    final liveBefore = _counts(p);
    final cardAdult = cases.singleWhere((c) => c.label == 'card adult').card;
    final sourceAdult = cases.singleWhere((c) => c.label == 'source adult').card;
    f.hideEcchi = true;
    expect(p.cachedDetailsSeed(cardAdult), isNull);
    expect(p.cachedDetailsSeed(sourceAdult), isNull);
    expect(p.hasCachedDetailsSeed(cardAdult), isFalse);
    expect(p.hasCachedDetailsSeed(sourceAdult), isFalse);
    await p.prefetchDetailsSeeds([cardAdult, sourceAdult]);
    expect(f.adapter.requests, hasLength(1));
    f.hideEcchi = false;
    final visible = [
      p.cachedDetailsSeed(cardAdult)?.toJson(),
      p.cachedDetailsSeed(sourceAdult)?.toJson(),
    ];
    expect(visible.every((seed) => seed != null), isTrue);
    _assertWork(f, liveBefore, 'boundary_live', [
      'card-adult', 'source-adult', 'card-adult', 'source-adult',
      'card-adult', 'source-adult', 'card-adult', 'source-adult',
    ]);
    _report(f, 'boundary', [first, ready, again, visible]);
  });

  test('custom independent URL observations and malformed URI outcomes remain exact', () async {
    final f = _Fixture(['second', 'series-second']);
    addTearDown(f.dio.close);
    final p = f.provider;
    final one = _ChangingAnime([_url('first'), _url('second')]);
    final series = _ChangingAnime(
      [_url('series-first'), _url('series-second')],
      type: MultimediaContentType.series,
    );
    final refused = _ChangingAnime([
      _url('first-valid'), 'https://fixture.invalid/watch/rejected',
    ]);
    final before = _counts(p);
    await p.prefetchDetailsSeeds([one, series, refused]);
    expect(one.reads, ['provider', 'type', 'url', 'url']);
    expect(series.reads, ['provider', 'type', 'type', 'url', 'url']);
    expect(refused.reads, ['provider', 'type', 'url', 'url']);
    expect(f.batches, [['second', 'series-second']]);
    _assertWork(f, before, 'virtual', ['second', 'series-second']);

    final unpaired = String.fromCharCodes([0xd800, 0x61, 0xdc00]);
    final outcomes = <Object?>[];
    for (final raw in [
      'https://animewitcher.com/watch/$unpaired',
      'https://animewitcher.com/watch/%ED%A0%80',
      'https://animewitcher.com/watch/%FF',
      'https://animewitcher.com/watch/%E2%82',
    ]) {
      // Earlier Uri decoding may reject or repair malformed values. Pair
      // the exact pinned outcome rather than assigning an invented ID.
      final item = _item('malformed', '', rawUrl: raw);
      Object? result;
      try {
        result = {'value': p.cachedDetailsSeed(item)?.toJson()};
      } catch (error) {
        result = {'error': error.runtimeType.toString()};
      }
      outcomes.add([raw.codeUnits, result]);
    }
    expect(f.adapter.requests, hasLength(1));
    _report(f, 'virtual_and_malformed', [
      one.reads, series.reads, refused.reads, outcomes,
      p.cachedDetailsSeed(_item('second', 'second'))?.toJson(),
      p.cachedDetailsSeed(_item('series-second', 'series-second'))?.toJson(),
    ]);
  });

  test('denied/incomplete retries and negative cache preserve exact short and long identity', () async {
    final long = _repeat('z', 501);
    final f = _Fixture(['retry', long]);
    addTearDown(f.dio.close);
    final p = f.provider;
    final cards = [_item('retry', 'retry'), _item('long', long)];
    final output = <Object?>[];

    for (final mode in ['denied', 'incomplete', 'found']) {
      f.mode = mode;
      final before = _counts(p);
      await p.prefetchDetailsSeeds(cards);
      final rows = [for (final card in cards) p.cachedDetailsSeed(card)];
      if (mode == 'found') {
        for (var i = 0; i < cards.length; i++) {
          expect(rows[i], isNotNull);
          _assertSeed(rows[i]!, cards[i], 0);
        }
      } else {
        expect(rows, [null, null]);
      }
      _assertWork(f, before, 'retry_$mode', ['retry', long, 'retry', long]);
      output.add([for (final row in rows) row?.toJson()]);
    }
    expect(f.batches, List<List<String>>.filled(3, ['retry', long]));

    p.invalidateDetailCaches(cards.first.url);
    p.invalidateDetailCaches(cards.last.url);
    f.mode = 'missing';
    final missingBefore = _counts(p);
    await p.prefetchDetailsSeeds(cards);
    expect([for (final card in cards) p.cachedDetailsSeed(card)], [null, null]);
    f.mode = 'found';
    f.revision = 1;
    await p.prefetchDetailsSeeds(cards);
    expect([for (final card in cards) p.cachedDetailsSeed(card)], [null, null]);
    expect(f.adapter.requests, hasLength(4));
    _assertWork(f, missingBefore, 'retry_negative', [
      'retry', long, 'retry', long, 'retry', long, 'retry', long,
    ]);

    p.invalidateDetailCaches(cards.first.url);
    p.invalidateDetailCaches(cards.last.url);
    final freshBefore = _counts(p);
    await p.prefetchDetailsSeeds(cards);
    final fresh = <Object?>[];
    for (final card in cards) {
      final row = p.cachedDetailsSeed(card)!;
      _assertSeed(row, card, 1);
      fresh.add(row.toJson());
    }
    expect(f.batches, List<List<String>>.filled(5, ['retry', long]));
    _assertWork(f, freshBefore, 'retry_invalidated', ['retry', long, 'retry', long]);
    _report(f, 'retry', [output, fresh]);
  });
}
