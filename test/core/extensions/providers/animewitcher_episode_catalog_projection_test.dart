import 'dart:collection';
import 'dart:convert';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import 'firestore_wire_fixture.dart';

const _url = 'https://fixture.invalid/watch/c13-episode-show';
const _showPath = '/anime_list/c13-episode-show';
const _episodePath = '$_showPath/episodes';
const _summaryPath = '$_showPath/episodes_summery/summery';

Map<String, dynamic> _s(String value) => {'stringValue': value};

Map<String, dynamic> _i(int value) => {'integerValue': '$value'};

Map<String, dynamic> _m(Map<String, dynamic> fields) => {
  'mapValue': {'fields': fields},
};

Map<String, dynamic> _a(List<dynamic> values) => {
  'arrayValue': {'values': values},
};

Map<String, dynamic> _document(String id, Map<dynamic, dynamic> fields) => {
  'name': 'fixture/catalog/episodes/$id',
  'fields': fields,
};

class _IgnoredFieldWork {
  int mapCopies = 0;
  int inspectedFields = 0;
  int instrumentedMaps = 0;

  Map<String, dynamic> wrap(Map<String, dynamic> value) {
    instrumentedMaps++;
    return _CountedMap(value, this);
  }

  Map<String, dynamic> payload(int episode) => {
    'stream_sources': wrap({
      'arrayValue': wrap({
        'values': [
          for (var i = 0; i < 12; i++)
            wrap({
              'mapValue': wrap({
                'fields': wrap({
                  'name': wrap(_s('fixture-source-$i')),
                  'url': wrap(_s('https://stream.invalid/$episode/$i')),
                  'priority': wrap(_i(i)),
                  'options': wrap({
                    'arrayValue': wrap({
                      'values': [
                        wrap(_s('fixture-option-a')),
                        wrap(_s('fixture-option-b')),
                      ],
                    }),
                  }),
                }),
              }),
            }),
        ],
      }),
    }),
    'future_provider_notes': wrap({
      'mapValue': wrap({
        'fields': wrap({
          'en': wrap(_s('unused fallback note')),
          'ar': wrap(_s('حقل لا يظهر في صفحة الحلقات')),
        }),
      }),
    }),
  };
}

final class _CountedMap extends MapBase<String, dynamic> {
  _CountedMap(this._source, this._work);

  final Map<String, dynamic> _source;
  final _IgnoredFieldWork _work;

  @override
  dynamic operator [](Object? key) => _source[key];

  @override
  void operator []=(String key, dynamic value) => _source[key] = value;

  @override
  Iterable<String> get keys => _source.keys;

  @override
  dynamic remove(Object? key) => _source.remove(key);

  @override
  void clear() => _source.clear();

  @override
  Map<K, V> map<K, V>(
    MapEntry<K, V> Function(String key, dynamic value) convert,
  ) {
    _work.mapCopies++;
    return _source.map((key, value) {
      _work.inspectedFields++;
      return convert(key, value);
    });
  }
}

typedef _Page = ({List<Map<String, dynamic>> docs, String? nextToken});

final class _Fixture {
  _Fixture() {
    final dio = Dio();
    addTearDown(() => dio.close(force: true));
    addTearDown(() => expect(unexpected, isEmpty));
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          final uri = request.uri;
          requests.add(uri);
          if (uri.host != 'firestore.googleapis.com') {
            unexpected.add(uri);
          } else if (uri.path.endsWith(_episodePath)) {
            final token = uri.queryParameters['pageToken'] ?? '';
            final page = pages[token];
            if (collectionFailure) {
              handler.reject(DioException(requestOptions: request));
              return;
            }
            if (page != null) {
              handler.resolve(
                Response<Object>(
                  requestOptions: request,
                  statusCode: 200,
                  data: {
                    'documents': page.docs,
                    if (page.nextToken != null) 'nextPageToken': page.nextToken,
                  },
                ),
              );
              return;
            }
            unexpected.add(uri);
          } else if (uri.path.endsWith(_summaryPath)) {
            final value = summary;
            if (value != null) {
              handler.resolve(
                Response<Object>(
                  requestOptions: request,
                  statusCode: 200,
                  data: value,
                ),
              );
              return;
            }
            if (summaryFailure) {
              handler.reject(DioException(requestOptions: request));
              return;
            }
            unexpected.add(uri);
          } else {
            unexpected.add(uri);
          }
          handler.reject(DioException(requestOptions: request));
        },
      ),
    );
    provider = AnimeWitcherNativeProvider(
      dio,
      SettingsRepository(MemoryStorageService()),
    );
  }

  final requests = <Uri>[];
  final unexpected = <Uri>[];
  final pages = <String, _Page>{};
  Map<String, dynamic>? summary;
  bool collectionFailure = false;
  bool summaryFailure = false;
  late final AnimeWitcherNativeProvider provider;

  List<String> get collectionTokens => [
    for (final uri in requests)
      if (uri.path.endsWith(_episodePath))
        uri.queryParameters['pageToken'] ?? '',
  ];
}

Map<String, dynamic> _episodeFields(
  int n, {
  String? title,
  _IgnoredFieldWork? unused,
}) => {
  'doc_id': _s('episode-$n'),
  'episode_number': _i(n),
  'name': _s(n == 3 ? ' الحلقة ٣ والأخيرة ' : 'الحلقة $n'),
  'sort_order': _i(n),
  'title_translated': _m({'ar': _s(title ?? 'قصة $n'), 'en': _s('Story $n')}),
  'thumb_uri': _s('https://image.invalid/$n.jpg'),
  'filler': {'booleanValue': n == 17},
  ...?unused?.payload(n),
};

List<Object?> _visibleRecord(Episode episode) => [
  episode.url,
  episode.season,
  episode.episode,
  episode.name,
  episode.serverName,
  episode.serverNumber,
  episode.posterUrl,
  episode.isFiller,
  episode.isFinal,
  episode.dubStatus,
];

List<Object?> _expectedRow(int n, {String? title}) => [
  'c13-episode-show|episode-$n',
  1,
  n,
  title ?? 'قصة $n',
  n == 3 ? ' الحلقة ٣ والأخيرة ' : 'الحلقة $n',
  '$n',
  'https://image.invalid/$n.jpg',
  n == 17,
  n == 3,
  DubStatus.none,
];

const _expectedEpisodeMask = <String>[
  'doc_id', 'id', 'episode_id', 'name', 'episode_name', 'episodeName',
  'episode_number', 'episodeNumber', 'episode', 'ep', 'number',
  'sortOrder', 'sort_order', 'sort', 'title_translated', 'titleTranslated',
  'title_ar', 'titleAr', 'arabic_title', 'arabicTitle', 'title_en',
  'titleEn', 'title_english', 'titleEnglish', 'english_title', 'englishTitle',
  'episode_title', 'episodeTitle', 'title', 'thumb_uri', 'image',
  'image_url', 'poster', 'filler', 'is_filler', 'isFiller', 'intro',
];

void main() {
  test('episode ListDocuments sends only catalog aliases and full intro on every page', () async {
    const token = 'fixture next+page / %';
    final unused = _IgnoredFieldWork();
    Map<String, dynamic> normal(int n) => _document('episode-$n', {
      ..._episodeFields(n, unused: unused),
      if (n == 1) 'intro': _m({
        '1_start': _i(12), '2_end': _i(101), 'future_intro_field': _s('kept whole'),
      }),
    });
    final pages = <String, _Page>{
      '': (docs: [for (var n = 548; n >= 1; n--) normal(n)], nextToken: token),
      token: (docs: [
        for (var n = 612; n > 548; n--) normal(n),
        _document('duplicate-first', _episodeFields(12, title: 'Later duplicate')),
        _document('episode-613', {
          'episode_id': _s('episode-613'),
          'episodeNumber': _s(' ٠٦١٣٫٥ '),
          'episode_name': _s(' الحلقة ٦١٣ والأخيرة '),
          'sortOrder': _i(613),
          'episodeTitle': _m({'ar_SA': _s('المغامرة &amp; العودة')}),
          'image_url': _s('https://image.invalid/variant.jpg'),
          'is_filler': {'booleanValue': true},
        }),
        _document('movie-sub', {
          'episode': _i(0), 'episodeName': _s(' مترجم '), 'sort': _i(614),
          'poster': _s('https://image.invalid/sub.jpg'),
          'intro': _m({'1_start': _i(12000), '2_end': _i(101000)}),
        }),
        _document('movie-dub', {
          'id': _s('movie-dub'), 'ep': _i(0), 'episode_name': _s('مدبلج'),
          'sort_order': _i(615), 'image': _s('https://image.invalid/dub.jpg'),
          'isFiller': {'booleanValue': true},
        }),
        _document('episode-614', {
          'number': _s(' ٠٦١٤ '), 'name': _s('Episode 614'), 'sort': _i(616),
          'title': _m({'customLocale': _s('عنوان احتياطي')}),
        }),
      ], nextToken: null),
    };
    final requests = <Uri>[];
    final masks = <List<String>>[];
    var fullBytes = 0;
    var deliveredBytes = 0;
    final wire = FirestoreWireAdapter((request) {
      final uri = request.uri;
      expect(request.method, 'GET');
      expect(request.headers['Accept'], 'application/json');
      expect(uri.host, 'firestore.googleapis.com');
      expect(uri.path, endsWith(_episodePath));
      expect(uri.queryParameters['pageSize'], '1000');
      requests.add(uri);
      final mask = uri.queryParametersAll['mask.fieldPaths'] ?? const <String>[];
      masks.add(mask);
      final page = pages[uri.queryParameters['pageToken'] ?? '']!;
      Map<String, dynamic> body(List<Map<String, dynamic>> docs) => {
        'documents': docs,
        if (page.nextToken != null) 'nextPageToken': page.nextToken,
      };
      final full = jsonEncode(body(page.docs));
      fullBytes += utf8.encode(full).length;
      final supplied = mask.isEmpty ? page.docs : [
        for (final doc in page.docs) {
          ...doc,
          'fields': {
            for (final entry in Map<String, dynamic>.from(doc['fields'] as Map).entries)
              if (mask.contains(entry.key)) entry.key: entry.value,
          },
        },
      ];
      final encoded = jsonEncode(body(supplied));
      deliveredBytes += utf8.encode(encoded).length;
      return ResponseBody.fromString(encoded, 200,
        headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});
    });
    final dio = Dio()..httpClientAdapter = wire;
    addTearDown(dio.close);
    final provider = AnimeWitcherNativeProvider(dio, SettingsRepository(MemoryStorageService()));
    final episodes = await provider.getEpisodes(_url);
    expect(episodes, hasLength(616));
    expect(episodes.take(612).map(_visibleRecord), [
      for (var n = 1; n <= 612; n++) _expectedRow(n),
    ]);
    expect(episodes.skip(612).take(3).map(_visibleRecord), [
      ['c13-episode-show|episode-613', 1, 613, 'المغامرة & العودة',
        ' الحلقة ٦١٣ والأخيرة ', ' ٠٦١٣٫٥ ', 'https://image.invalid/variant.jpg',
        true, true, DubStatus.none],
      ['c13-episode-show|movie-sub', 1, 0, '', ' مترجم ', '0',
        'https://image.invalid/sub.jpg', false, false, DubStatus.subbed],
      ['c13-episode-show|movie-dub', 1, 0, '', 'مدبلج', '0',
        'https://image.invalid/dub.jpg', true, false, DubStatus.dubbed],
    ]);
    expect(episodes.last.url, 'c13-episode-show|episode-614');
    expect(episodes.last.episode, 614);
    expect(episodes.last.name, 'عنوان احتياطي');
    expect(await provider.getEpisodeIntro(episodes.first.url), (start: 12, end: 101));
    expect(await provider.getEpisodeIntro(episodes[1].url), isNull);
    expect(await provider.getEpisodeIntro(episodes[613].url), (start: 12000, end: 101000));
    expect(await provider.getEpisodeIntro(episodes[614].url), isNull);
    expect((await provider.getEpisodes(_url)).map(_visibleRecord), episodes.map(_visibleRecord));
    expect(requests, hasLength(2));
    expect(requests.map((uri) => uri.queryParameters['pageToken'] ?? ''), ['', token]);
    expect(masks.first, unorderedEquals(_expectedEpisodeMask));
    expect(masks.last, masks.first);
    expect(deliveredBytes, lessThan(fullBytes));
    debugPrintSynchronously('Synthetic episode collection bytes: $fullBytes -> $deliveredBytes');
  });

  test('masked episode list denial keeps the existing summary path and retry', () async {
    var denied = true;
    final requests = <Uri>[];
    final wire = FirestoreWireAdapter((request) {
      final uri = request.uri;
      requests.add(uri);
      final collection = uri.path.endsWith(_episodePath);
      if (collection) {
        expect(uri.queryParametersAll['mask.fieldPaths'], unorderedEquals(_expectedEpisodeMask));
        expect(uri.queryParameters['pageSize'], '1000');
      } else {
        expect(uri.path, endsWith(_summaryPath));
        expect(uri.query, isEmpty);
      }
      return ResponseBody.fromString(
        denied ? '{"error":{"code":403,"status":"PERMISSION_DENIED"}}' :
          jsonEncode({'documents': [_document('episode-7', _episodeFields(7))]}),
        denied ? 403 : 200,
        headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
      );
    });
    final dio = Dio()..httpClientAdapter = wire;
    addTearDown(dio.close);
    final provider = AnimeWitcherNativeProvider(dio, SettingsRepository(MemoryStorageService()));
    await expectLater(provider.getEpisodes(_url), throwsStateError);
    expect(requests.map((uri) => uri.path.endsWith(_episodePath)), [true, false]);
    denied = false;
    expect((await provider.getEpisodes(_url)).map(_visibleRecord), [_expectedRow(7)]);
    expect(requests.map((uri) => uri.path.endsWith(_episodePath)), [true, false, true]);
  });

  test(
    'authoritative episode pages decode only fields used by Details',
    () async {
      final fixture = _Fixture();
      final ignored = _IgnoredFieldWork();
      final visible = const _ExpectedRange();
      fixture.pages[''] = (
        docs: [
          for (var n = visible.page1End; n >= 1; n--)
            _document('episode-$n', _episodeFields(n, unused: ignored)),
        ],
        nextToken: 'fixture next+page',
      );
      fixture.pages['fixture next+page'] = (
        docs: [
          for (var n = visible.end; n > visible.page1End; n--)
            _document('episode-$n', _episodeFields(n, unused: ignored)),
          _document(
            'duplicate-first',
            _episodeFields(12, title: 'النسخة اللاحقة'),
          ),
        ],
        nextToken: null,
      );

      expect(ignored.instrumentedMaps, greaterThan(50000));
      final first = await fixture.provider.getEpisodes(_url);
      expect(first.map(_visibleRecord), [
        for (var n = 1; n <= visible.end; n++) _expectedRow(n),
      ]);
      expect(fixture.collectionTokens, ['', 'fixture next+page']);
      expect(fixture.requests, hasLength(2));
      expect(
        fixture.requests.every(
          (uri) => uri.queryParameters['pageSize'] == '1000',
        ),
        isTrue,
      );
      expect(ignored.mapCopies, 0);
      expect(ignored.inspectedFields, 0);

      final reused = await fixture.provider.getEpisodes(_url);
      expect(reused.map(_visibleRecord), first.map(_visibleRecord));
      expect(fixture.collectionTokens, ['', 'fixture next+page']);
      fixture.provider.invalidateDetailCaches(_url);
      fixture.pages[''] = (
        docs: [
          _document(
            'episode-3',
            _episodeFields(3, title: 'قصة جديدة', unused: ignored),
          ),
        ],
        nextToken: null,
      );
      const updatedTitle = 'قصة جديدة';
      final fresh = await fixture.provider.getEpisodes(_url);
      expect(fresh.map(_visibleRecord), [_expectedRow(3, title: updatedTitle)]);
      expect(fixture.collectionTokens, ['', 'fixture next+page', '']);
    },
  );

  test('selected aliases preserve localized data, zero movie variants and fallback ids', () async {
    final fixture = _Fixture();
    fixture.pages[''] = (
      docs: [
        _document('unused-direct-id', {
          'episode_id': _s('episode-10'),
          'episodeNumber': _s(' ٠٠١٠٫٥ '),
          'episode_name': _s(' الحلقة ١٠ والأخيرة '),
          'sortOrder': _i(1),
          'title_translated': _s('الحلقة 10'),
          'episodeTitle': _m({'ar_SA': _s('المغامرة &amp; العودة')}),
          'image_url': _s('https://image.invalid/variant.jpg'),
          'is_filler': {'booleanValue': true},
        }),
        _document('movie-sub', {
          'episode': _i(0),
          'episodeName': _s(' مترجم '),
          'sort': _i(2),
          'poster': _s('https://image.invalid/subbed.jpg'),
        }),
        _document(
          'movie-dub',
          _mixedKeyFields({
            'id': _s('movie-dub'),
            'ep': _i(0),
            'episode_name': _s('مدبلج'),
            'sort_order': _i(3),
            'image': _s('https://image.invalid/dubbed.jpg'),
            'isFiller': {'booleanValue': true},
          }),
        ),
        _document('leading-zero', {
          'episode': _i(0),
          'number': _s(' ٠٠٤ '),
          'name': _s('Episode 0'),
          'title': _m({'customLocale': _s('عنوان من اللغة الاحتياطية')}),
          'sort_order': _i(4),
        }),
      ],
      nextToken: null,
    );
    final episodes = await fixture.provider.getEpisodes(_url);
    expect(episodes.map(_visibleRecord), [
      [
        'c13-episode-show|episode-10',
        1,
        10,
        'المغامرة & العودة',
        ' الحلقة ١٠ والأخيرة ',
        ' ٠٠١٠٫٥ ',
        'https://image.invalid/variant.jpg',
        true,
        true,
        DubStatus.none,
      ],
      [
        'c13-episode-show|movie-sub',
        1,
        0,
        '',
        ' مترجم ',
        '0',
        'https://image.invalid/subbed.jpg',
        false,
        false,
        DubStatus.subbed,
      ],
      [
        'c13-episode-show|movie-dub',
        1,
        0,
        '',
        'مدبلج',
        '0',
        'https://image.invalid/dubbed.jpg',
        true,
        false,
        DubStatus.dubbed,
      ],
      [
        'c13-episode-show|leading-zero',
        1,
        0,
        'عنوان من اللغة الاحتياطية',
        'Episode 0',
        '0',
        null,
        false,
        false,
        DubStatus.none,
      ],
    ]);
  });

  test('summary compatibility, source authority and genuine retry keep their behavior', () async {
    final fixture = _Fixture()
      ..collectionFailure = true
      ..summaryFailure = true;
    await expectLater(fixture.provider.getEpisodes(_url), throwsStateError);
    fixture
      ..summaryFailure = false
      ..summary = {
        'fields': {
          'episodes': _a([_s(jsonEncode(_episodeFieldsAsPlainMap()))]),
        },
      };
    final summary = await fixture.provider.getEpisodes(_url);
    expect(summary.single.name, 'عنوان النسخة الاحتياطية');
    expect(summary.single.url, 'c13-episode-show|legacy-seven');
    expect(summary.single.episode, 7);
    expect(
      fixture.requests.where((uri) => uri.path.endsWith(_summaryPath)),
      hasLength(2),
    );

    fixture.provider.invalidateDetailCaches(_url);
    fixture.collectionFailure = false;
    fixture.pages[''] = (
      docs: [_document('episode-7', _episodeFields(7))],
      nextToken: null,
    );
    final canonical = await fixture.provider.getEpisodes(_url);
    expect(canonical.map(_visibleRecord), [_expectedRow(7)]);
    expect(
      fixture.requests.where((uri) => uri.path.endsWith(_summaryPath)),
      hasLength(2),
    );
  });
}

// Preserve non-string-key normalization, including ignored mixed map keys.
Map<dynamic, dynamic> _mixedKeyFields(Map<String, dynamic> values) => {
  ...values,
  999: {'stringValue': 'opaque-unused-field'},
};

Map<String, dynamic> _episodeFieldsAsPlainMap() => {
  'doc_id': 'legacy-seven',
  'episode_number': 7,
  'name': 'الحلقة القديمة',
  'title_ar': 'عنوان النسخة الاحتياطية',
};

class _ExpectedRange {
  const _ExpectedRange();
  int get page1End => 548;
  int get end => 612;
}
