import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart'
    show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/shared/widgets/native_details_warmup.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_ANIME_DETAILS_READINESS_STOCK');
const _probe = bool.fromEnvironment('AW_ANIME_DETAILS_READINESS_PROBE');
const _prefix =
    'projects/animewitcher-1c66d/databases/(default)/documents/anime_list/';
const _native = 'com.fares669.animewitcher.native';
const _latestTitle = 'الحلقات الجديدة';

class _Storage extends MemoryStorageService {
  int qualityReads = 0;
  bool failQuality = false;

  @override
  bool isHighQualityPostersEnabled() {
    qualityReads++;
    if (failQuality) throw StateError('Fixture quality read failed');
    return false;
  }
}

Map<String, dynamic> _fields(String id, {bool full = false, bool adult = false}) {
  final level = full ? 'Full' : 'Masked';
  return {
    'objectID': id,
    'name': '$level $id',
    'english_title': 'English $id',
    'story': '<p>$level $id &amp; story</p>',
    'type': 'مسلسل',
    'mal_id': '17',
    'poster_uri': 'https://fixture.invalid/$level-$id.jpg',
    'cover_uri': 'https://fixture.invalid/$level-banner-$id.jpg',
    'poster': {
      'medium': 'https://fixture.invalid/$level-medium-$id.jpg',
      'large': 'https://fixture.invalid/$level-large-$id.jpg',
    },
    'tags': ['أكشن', if (adult) 'ايتشي' else 'دراما'],
    'rating': {'rate': 9.44, 'count': 999},
    'details': {
      'state': 'مكتمل',
      'year': 2024,
      'season': 'خريف',
      'eps_num': 24,
      'age': '+17',
      'duration': 23,
      'source': 'مانجا',
      'mal_mean': 8.48,
      'studio': ['Secondary studio'],
      'mal_rank': 12,
    },
    'related_anime_ids': [999],
  };
}

ResponseBody _jsonWire(Object body, {int status = 200}) =>
    ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
    );

class _Fixture {
  _Fixture() {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(
      dio,
      SettingsRepository(storage),
      isEcchiHidden: () => hideEcchi,
      algoliaSearchApiKey: '',
    );
  }

  final storage = _Storage();
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;
  bool hideEcchi = false;
  bool denyBatch = false;
  bool omitLast = false;
  final missing = <String>{};
  final nanDuration = <String>{};
  final maskedRows = <String, Map<String, dynamic>>{};
  final fullRows = <String, Map<String, dynamic>>{};
  final batches = <List<String>>[];

  Map<String, dynamic> _wireFields(String id) {
    final encoded = FirestoreValueCodec.encodeFields(
      maskedRows[id] ?? _fields(id),
    );
    if (nanDuration.contains(id)) {
      final details = encoded['details'] as Map<String, dynamic>;
      final value = details['mapValue'] as Map<String, dynamic>;
      final fields = value['fields'] as Map<String, dynamic>;
      fields['duration'] = {'doubleValue': 'NaN'};
    }
    return encoded;
  }

  ResponseBody _respond(RequestOptions request) {
    expect(request.headers['Accept'], 'application/json');
    expect(request.headers['Authorization'], isNull);
    final path = request.uri.path;
    if (request.uri.host == 'firestore.googleapis.com') {
      if (path.endsWith('/Settings/constants')) {
        expect(request.method, 'GET');
        return _jsonWire({
          'fields': FirestoreValueCodec.encodeFields({
            'search_settings': {
              'app_id_v3': 'SYNTHAPP1',
              'api_key': 'SYNTHKEY1',
              'is_search_active': true,
            },
          }),
        });
      }
      if (path.endsWith('/Settings/home_sections2')) {
        expect(request.method, 'GET');
        return _jsonWire({
          'fields': FirestoreValueCodec.encodeFields({
            'sections': [
              {
                'title': 'مميز',
                'type': 'carousel',
                'index_name': 'hero_fixture',
                'hits_per_page': 10,
                'order': 1,
                'enabled': true,
              },
              {
                'title': _latestTitle,
                'type': 'recent',
                'index_name': 'recent',
                'hits_per_page': 10,
                'order': 2,
                'enabled': true,
              },
            ],
          }),
        });
      }
      if (path.endsWith(':batchGet')) {
        expect(request.method, 'POST');
        expect(request.responseType, ResponseType.plain);
        final payload = request.data as Map<String, dynamic>;
        final docs = (payload['documents'] as List<dynamic>).cast<String>();
        batches.add(List<String>.of(docs));
        expect(docs.every((doc) => doc.startsWith(_prefix)), isTrue);
        expect(docs.length, inInclusiveRange(1, 30));
        final mask = (payload['mask'] as Map<String, dynamic>)['fieldPaths']
            as List<dynamic>;
        expect(mask, containsAll([
          'name', 'story', 'poster.large', 'poster_uri', 'cover_uri', 'tags',
          'details.state', 'details.age', 'details.mal_mean', 'rating.rate',
        ]));
        expect(mask, isNot(contains('details')));
        expect(mask, isNot(contains('related_anime_ids')));
        if (denyBatch) {
          return _jsonWire({
            'error': {'code': 403, 'status': 'PERMISSION_DENIED'},
          }, status: 403);
        }
        final rows = <Object?>[
          for (final doc in docs.reversed)
            if (missing.contains(doc.substring(_prefix.length)))
              {'missing': doc}
            else
              {
                'found': {
                  'name': doc,
                  'fields': _wireFields(doc.substring(_prefix.length)),
                },
              },
        ];
        if (omitLast) rows.removeLast();
        return firestoreNdjson([
          ...rows,
          {'readTime': '2026-01-01T00:00:00Z'},
        ]);
      }
      fail('Unexpected Firestore fixture path: $path');
    }

    expect(request.uri.host, 'synthapp1-dsn.algolia.net');
    expect(request.headers['X-Algolia-Application-Id'], 'SYNTHAPP1');
    expect(request.headers['X-Algolia-API-Key'], 'SYNTHKEY1');
    if (request.method == 'POST' && path.endsWith('/query')) {
      final params = Uri.splitQueryString(
        (request.data as Map<String, dynamic>)['params'] as String,
      );
      expect(params['hitsPerPage'], '10');
      expect(params['page'], '0');
      expect(params['query'], '');
      expect(params['attributesToHighlight'], '[]');
      expect(jsonDecode(params['attributesToRetrieve']!), isA<List>());
      if (path == '/1/indexes/hero_fixture/query') {
        return _jsonWire({
          'hits': [
            {
              'objectID': 'hero',
              'name': 'Hero',
              'type': 'مسلسل',
              'poster_uri': 'https://fixture.invalid/base-hero.jpg',
              'cover_uri': 'https://fixture.invalid/base-hero-banner.jpg',
            },
          ],
          'nbPages': 1,
        });
      }
      if (path == '/1/indexes/recent/query') {
        return _jsonWire({
          'hits': [
            for (var i = 0; i < 6; i++)
              {
                'objectID': 'episode-$i',
                'anime_id': 'show-$i',
                'name': 'عنوان $i',
                'episode_name': 'حلقة ${i + 1}',
                'episode_number': i + 1,
                'poster_uri': 'https://fixture.invalid/base-$i.jpg',
                'doc_ref': 'episodes/episode-$i',
                'date': '2026-01-01T00:00:00Z',
                'tags': ['أكشن'],
              },
          ],
          'nbPages': 1,
        });
      }
      fail('Unexpected Algolia query fixture: $path');
    }
    expect(request.method, 'GET');
    expect(path, startsWith('/1/indexes/series/'));
    final id = request.uri.pathSegments.last;
    return _jsonWire(fullRows[id] ?? _fields(id, full: true));
  }
}

class _Registry extends ExtensionManager {
  _Registry(this.provider);
  final AnimeWitcherNativeProvider provider;
  @override
  List<AnimeWitcherProvider> build() => [provider];
}

class _Virtual extends AnimeWitcherNativeProvider {
  _Virtual(Dio dio) :
      super(dio, SettingsRepository(_Storage()), algoliaSearchApiKey: '');
  int checks = 0;
  final warmed = <String>[];

  @override
  MultimediaItem? cachedDetailsSeed(MultimediaItem item) {
    checks++;
    return item.url.endsWith('/virtual-ready') ? item : null;
  }

  @override
  Future<void> prefetchDetailsSeeds(Iterable<MultimediaItem> items) async {
    warmed.addAll(items.map((item) => item.url));
  }
}

class _VirtualItem extends MultimediaItem {
  _VirtualItem(String id) : super(
    title: 'Virtual $id',
    url: 'https://animewitcher.com/watch/$id',
    posterUrl: 'https://fixture.invalid/virtual.jpg',
    provider: _native,
    contentType: MultimediaContentType.anime,
    syncData: const {'existing': 'kept'},
  );

  int syncReads = 0;

  @override
  Map<String, String>? get syncData {
    syncReads++;
    return super.syncData;
  }
}

class _ObservedSync extends MapBase<String, String> {
  final _values = <String, String>{'existing': 'kept'};
  int reads = 0;

  @override
  Iterable<String> get keys {
    reads++;
    return _values.keys;
  }

  @override
  String? operator [](Object? key) {
    reads++;
    return _values[key];
  }

  @override
  void operator []=(String key, String value) => _values[key] = value;

  @override
  String? remove(Object? key) => _values.remove(key);

  @override
  void clear() => _values.clear();
}

MultimediaItem _card(String id) => MultimediaItem(
  title: 'Base $id',
  url: 'https://animewitcher.com/watch/$id',
  posterUrl: 'https://fixture.invalid/base-$id.jpg',
  provider: _native,
  contentType: MultimediaContentType.anime,
  episodeBadge: '24',
  tags: const ['أكشن'],
  syncData: const {'existing': 'kept'},
);

MultimediaItem _complete(MultimediaItem card) => card.copyWith(
  description: 'Complete story',
  bannerUrl: 'https://fixture.invalid/complete.jpg',
  catalogType: 'مسلسل',
  year: 2024,
  duration: 23,
  contentRating: '+17',
  tags: const ['أكشن'],
  syncData: const {
    'awState': 'مكتمل',
    'awSeason': 'خريف',
    'awEpisodes': '24',
    'awSource': 'مانجا',
    'awScore': '9.44',
    'awMalScore': '8.48',
    'malId': '17',
  },
);

// Stock has no readiness-only method. The actual stock coordinator still
// calls its original cachedDetailsSeed callback. For explicit parity checks,
// use exactly that old operation rather than patching the stock closure.
bool _ready(AnimeWitcherNativeProvider provider, MultimediaItem item) =>
    _stock
        ? provider.cachedDetailsSeed(item) != null
        : (provider as dynamic).hasCachedDetailsSeed(item) as bool;

String _sha(Object? data) =>
    sha256.convert(utf8.encode(jsonEncode(data))).toString();

List<String> _trace(_Fixture f) {
  // Carousel and Recent are concurrent independent requests. Canonicalize
  // their completion-independent trace while asserting exact batch order.
  final trace = [
    for (final r in f.adapter.requests)
      jsonEncode({
        'method': r.method,
        'uri': r.uri.toString(),
        'data': r.data,
        'accept': r.headers['Accept'],
        'app': r.headers['X-Algolia-Application-Id'],
        'key': r.headers['X-Algolia-API-Key'],
        'auth': r.headers['Authorization'],
      }),
  ]..sort();
  return trace;
}

({int mapped, int copied})? _counts(AnimeWitcherNativeProvider provider) {
  if (!_probe) return null;
  final dynamic p = provider;
  return (
    mapped: p.debugC46ReadinessMappedModels as int,
    copied: p.debugC46ReadinessCopiedModels as int,
  );
}

void _checkSeed(
  MultimediaItem seed,
  MultimediaItem card,
  String id, {
  bool full = false,
}) {
  final level = full ? 'Full' : 'Masked';
  expect(seed.title, '$level $id');
  expect(seed.description, '$level $id & story');
  expect(seed.posterUrl, 'https://fixture.invalid/$level-$id.jpg');
  expect(seed.fullPosterUrl, 'https://fixture.invalid/$level-large-$id.jpg');
  expect(seed.bannerUrl, 'https://fixture.invalid/$level-banner-$id.jpg');
  expect(seed.provider, card.provider);
  expect(seed.url, card.url);
  expect(seed.episodeBadge, card.episodeBadge);
  expect(seed.catalogEpisodeNumber, card.catalogEpisodeNumber);
  expect(seed.publishedAt, card.publishedAt);
  expect(seed.contentType, MultimediaContentType.anime);
  expect(seed.status, ShowStatus.completed);
  expect(seed.year, 2024);
  expect(seed.duration, 23);
  expect(seed.contentRating, '+17');
  expect(seed.tags, ['أكشن', 'دراما']);
  expect(seed.score, 8.48);
  expect(seed.syncData?['awMalScore'], '8.48');
  expect(seed.syncData?['awScore'], '9.44');
  expect(seed.syncData?['malId'], '17');
  expect(seed.syncData?['awStudio'], isNull);
  expect(seed.syncData?['awMalRank'], isNull);
  expect(seed.syncData?['awScoreCount'], isNull);
  expect(seed.episodes, isNull);
}

void main() {
  test('actual native Home readiness checks do not parse and discard seed models',
      () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final p = f.provider;
    final home = await p.getHome();
    expect(home.keys, ['Trending', _latestTitle]);
    expect(home['Trending'], hasLength(1));
    expect(home[_latestTitle], hasLength(6));
    final cards = [...home['Trending']!, ...home[_latestTitle]!];
    expect(cards.map((item) => item.url), [
      'https://animewitcher.com/watch/hero',
      for (var i = 0; i < 6; i++) 'https://animewitcher.com/watch/show-$i',
    ]);
    expect(cards.skip(1).map((item) => item.episodeBadge), [
      for (var i = 0; i < 6; i++) 'حلقة ${i + 1}',
    ]);
    expect(f.adapter.requests, hasLength(4));
    expect(cards.every((item) => !_ready(p, item)), isTrue);

    await p.prefetchDetailsSeeds(cards);
    expect(f.batches.single, [
      '${_prefix}hero',
      for (var i = 0; i < 6; i++) '${_prefix}show-$i',
    ]);
    expect(f.adapter.requests, hasLength(5));
    final oldHero = p.cachedDetailsSeed(cards.first)!;
    _checkSeed(oldHero, cards.first, 'hero');

    // Real full Details route now outranks the warmed masked Hero. A full
    // response must still map/project only seed fields for subsequent opens.
    final full = await p.getDetails(cards.first.url);
    expect(full.title, 'Full hero');
    expect(full.description, 'Full hero & story');
    expect(full.syncData?['awStudio'], 'Secondary studio');
    expect(f.adapter.requests, hasLength(6));

    final priorModels = [
      for (final item in cards) p.cachedDetailsSeed(item)!,
    ];
    for (var i = 0; i < cards.length; i++) {
      _checkSeed(priorModels[i], cards[i],
          i == 0 ? 'hero' : 'show-${i - 1}', full: i == 0);
    }
    final beforeSeeds = priorModels.map((item) => item.toJson()).toList();
    final beforeRequests = _trace(f);
    final container = ProviderContainer(overrides: [
      extensionManagerProvider.overrideWith(() => _Registry(p)),
    ]);
    addTearDown(container.dispose);
    final coordinator = container.read(nativeDetailsWarmupCoordinatorProvider);
    final beforeHtml = p.debugHtmlDecodeCalls;
    final beforeQuality = f.storage.qualityReads;
    final beforeModels = _counts(p);

    // Model the same settled visible cards offered by real Home markers.
    // There is no simulated device-time utilization or changed scheduler.
    for (var round = 0; round < 20; round++) {
      if (round == 10) {
        container.read(accountDataRevisionProvider.notifier).bump();
      }
      for (final card in cards) {
        coordinator.offer(card, isCurrent: () => true);
      }
      await Future<void>.delayed(Duration.zero);
    }
    final html = p.debugHtmlDecodeCalls - beforeHtml;
    final qualityReads = f.storage.qualityReads - beforeQuality;
    expect(html, _stock ? 140 : 0);
    expect(qualityReads, 140);
    final afterModels = _counts(p);
    int? mapped;
    int? copied;
    if (beforeModels != null && afterModels != null) {
      mapped = afterModels.mapped - beforeModels.mapped;
      copied = afterModels.copied - beforeModels.copied;
      expect(mapped, _stock ? 140 : 0);
      expect(copied, _stock ? 140 : 0);
    }
    expect(_trace(f), beforeRequests);
    expect(f.adapter.requests, hasLength(6));

    for (var i = 0; i < cards.length; i++) {
      final reopened = (await p.loadDetailsSeed(cards[i]))!;
      _checkSeed(reopened, cards[i],
          i == 0 ? 'hero' : 'show-${i - 1}', full: i == 0);
      expect(reopened.toJson(), beforeSeeds[i]);
      expect(reopened, isNot(same(priorModels[i])));
    }
    // A returned presentation cannot mutate the stored projected tags or
    // sync map. Real subsequent opens still map under current preferences.
    final first = p.cachedDetailsSeed(cards[1])!;
    first.tags![0] = 'Changed by caller';
    expect(() => first.syncData!['caller'] = 'changed', throwsUnsupportedError);
    expect(p.cachedDetailsSeed(cards[1])!.toJson(), beforeSeeds[1]);
    expect(oldHero.title, 'Masked hero');
    expect(_trace(f), beforeRequests);
    debugPrintSynchronously(
      'ANIME_SEED_READINESS stock=$_stock offers=140 html=$html '
      'mapped=$mapped copied=$copied quality_reads=$qualityReads '
      'requests=${f.adapter.requests.length} '
      'cards_sha=${_sha(cards.map((item) => item.toJson()).toList())} '
      'seed_sha=${_sha(beforeSeeds)} request_sha=${_sha(beforeRequests)}',
    );
  });

  test('readiness respects negative, empty, denied, incomplete and live filter entries',
      () async {
    final f = _Fixture()..denyBatch = true;
    addTearDown(f.dio.close);
    final p = f.provider;
    final retry = _card('retry');
    final gone = _card('gone');
    final empty = _card('empty');
    final adult = _card('adult');
    final complete = _complete(_card('complete'));
    final foreign = complete.copyWith(provider: 'Foreign');
    final unsafe = complete.copyWith(
      url: 'https://animewitcher.com/watch/not%2Fsafe',
    );
    final local = complete.copyWith(provider: 'Local');
    final manga = complete.copyWith(contentType: MultimediaContentType.manga);
    expect(_ready(p, complete), isTrue);
    expect(p.cachedDetailsSeed(complete), same(complete));
    for (final item in [foreign, unsafe, local, manga]) {
      expect(_ready(p, item), isFalse);
    }
    await p.prefetchDetailsSeeds([complete, foreign, unsafe, local, manga]);
    expect(f.batches, isEmpty);

    await p.prefetchDetailsSeeds([retry]);
    expect(_ready(p, retry), isFalse);
    expect(f.batches, hasLength(1));
    f.denyBatch = false;
    f.omitLast = true;
    await p.prefetchDetailsSeeds([retry]);
    expect(_ready(p, retry), isFalse);
    expect(f.batches, hasLength(2));

    f.omitLast = false;
    f.missing.add('gone');
    f.maskedRows['empty'] = {'unrequested': 'discard this field'};
    f.maskedRows['adult'] = _fields('adult', adult: true);
    await p.prefetchDetailsSeeds([retry, gone, empty, adult]);
    expect(f.batches, hasLength(3));
    expect(_ready(p, retry), isTrue);
    expect(_ready(p, gone), isFalse);
    expect(_ready(p, _complete(gone)), isFalse,
        reason: 'Confirmed negative entry wins over complete base card');
    expect(_ready(p, empty), isFalse);
    expect(_ready(p, adult), isTrue);

    f.hideEcchi = true;
    expect(_ready(p, adult), isFalse);
    expect(p.cachedDetailsSeed(adult), isNull);
    expect(_ready(p, retry.copyWith(tags: ['ايتشي'])), isFalse);
    expect(_ready(p, retry), isTrue);
    await p.prefetchDetailsSeeds([adult, gone, retry]);
    expect(f.batches, hasLength(3));
    f.hideEcchi = false;
    expect(_ready(p, adult), isTrue);

    f.maskedRows.remove('empty');
    await p.prefetchDetailsSeeds([gone, empty]);
    expect(f.batches.last, ['${_prefix}empty']);
    expect(f.batches, hasLength(4));
    expect(_ready(p, empty), isTrue);
    expect(_ready(p, gone), isFalse);

    debugPrintSynchronously(
      'ANIME_SEED_READINESS_EDGES stock=$_stock batches=${f.batches.length} '
      'request_sha=${_sha(_trace(f))}',
    );
  });

  test('full source wins over mask even when empty or newly filtered',
      () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final p = f.provider;
    final emptyFull = _card('empty-full');
    final hiddenFull = _card('hidden-full');
    await p.prefetchDetailsSeeds([emptyFull, hiddenFull]);
    expect(_ready(p, emptyFull), isTrue);
    expect(_ready(p, hiddenFull), isTrue);

    // Recognizable Algolia object whose selected seed projection is empty.
    // Do not let a previously masked seed or complete card override it.
    f.fullRows['empty-full'] = {'objectID': 'empty-full'};
    await p.getDetails(emptyFull.url);
    expect(_ready(p, emptyFull), isFalse);
    expect(_ready(p, _complete(emptyFull)), isFalse);
    expect(p.cachedDetailsSeed(emptyFull), isNull);

    f.fullRows['hidden-full'] =
        _fields('hidden-full', full: true, adult: true);
    await p.getDetails(hiddenFull.url);
    expect(_ready(p, hiddenFull), isTrue);
    expect(p.cachedDetailsSeed(hiddenFull)?.title, 'Full hidden-full');
    f.hideEcchi = true;
    expect(_ready(p, hiddenFull), isFalse);
    expect(p.cachedDetailsSeed(hiddenFull), isNull);
    await p.prefetchDetailsSeeds([emptyFull, hiddenFull]);
    expect(f.batches, hasLength(1));

    p.invalidateDetailCaches(emptyFull.url);
    expect(_ready(p, emptyFull), isFalse);
    await p.prefetchDetailsSeeds([emptyFull]);
    expect(f.batches.last, ['${_prefix}empty-full']);
    expect(_ready(p, emptyFull), isTrue);
    expect(p.cachedDetailsSeed(emptyFull)?.title, 'Masked empty-full');
    f.hideEcchi = false;
    expect(_ready(p, hiddenFull), isTrue);
    expect(p.cachedDetailsSeed(hiddenFull)?.title, 'Full hidden-full');
    expect(f.batches, hasLength(2));
    expect(f.adapter.requests, hasLength(5));
    debugPrintSynchronously(
      'ANIME_SEED_READINESS_FULL stock=$_stock batches=${f.batches.length} '
      'request_sha=${_sha(_trace(f))}',
    );
  });

  test('malformed seeds and injected quality errors still skip warmup; custom item/map use original lookup',
      () async {
    final f = _Fixture()..nanDuration.add('bad');
    f.maskedRows['entity'] = {
      ..._fields('entity'),
      'story': 'Potential numeric reference &#x110000;',
    };
    addTearDown(f.dio.close);
    final p = f.provider;
    final bad = _card('bad');
    final good = _card('good');
    final entity = _card('entity');
    await p.prefetchDetailsSeeds([bad, good, entity]);
    expect(() => p.cachedDetailsSeed(bad), throwsUnsupportedError);
    expect(p.cachedDetailsSeed(good), isNotNull);
    // Preserve exact parser result/error and quality-read timing for numeric
    // character references, whether the pinned package rejects or retains it.
    Object outcome(bool Function() check) {
      try {
        return check();
      } catch (error) {
        return error.runtimeType;
      }
    }
    final beforeEntity = f.storage.qualityReads;
    final oldEntity = outcome(() => p.cachedDetailsSeed(entity) != null);
    final entityReads = f.storage.qualityReads - beforeEntity;
    final entityHtml = p.debugHtmlDecodeCalls;
    final candidateEntity = outcome(() => _ready(p, entity));
    expect(candidateEntity, oldEntity);
    expect(f.storage.qualityReads - beforeEntity - entityReads, entityReads);
    expect(p.debugHtmlDecodeCalls - entityHtml, 1);
    final container = ProviderContainer(overrides: [
      extensionManagerProvider.overrideWith(() => _Registry(p)),
    ]);
    addTearDown(container.dispose);
    final coordinator = container.read(nativeDetailsWarmupCoordinatorProvider);

    // Both coordinators catch the unchanged malformed mapping failure and
    // skip the same useless request. Ordinary good seed needs no model.
    final before = f.storage.qualityReads;
    coordinator.offer(bad, isCurrent: () => true);
    coordinator.offer(good, isCurrent: () => true);
    await Future<void>.delayed(Duration.zero);
    expect(f.storage.qualityReads - before, 2);
    expect(f.batches, hasLength(1));
    expect(() => p.cachedDetailsSeed(bad), throwsUnsupportedError);

    // Keep the original live storage preference sampling and error boundary.
    f.storage.failQuality = true;
    final beforeFailure = f.storage.qualityReads;
    coordinator.offer(good, isCurrent: () => true);
    await Future<void>.delayed(Duration.zero);
    expect(f.storage.qualityReads - beforeFailure, 1);
    expect(f.batches, hasLength(1));
    expect(() => p.cachedDetailsSeed(good), throwsStateError);
    f.storage.failQuality = false;

    // Virtual item and custom sync maps retain their observable old mapping
    // path. These are not ordinary native catalogue card inputs.
    final virtual = _VirtualItem('good');
    final observedSync = _ObservedSync();
    final custom = _card('good').copyWith(syncData: observedSync);
    final beforeVirtual = virtual.syncReads;
    expect(_ready(p, virtual), isTrue);
    expect(virtual.syncReads, greaterThan(beforeVirtual));
    expect(_ready(p, custom), isTrue);
    expect(observedSync.reads, greaterThan(0));
    expect(p.cachedDetailsSeed(good)?.title, 'Masked good');
    expect(f.adapter.requests, hasLength(1));
    debugPrintSynchronously(
      'ANIME_SEED_READINESS_ERROR stock=$_stock requests=${f.adapter.requests.length} '
      'request_sha=${_sha(_trace(f))}',
    );
  });

  test('the actual coordinator preserves virtual native seed overrides',
      () async {
    final adapter = FirestoreWireAdapter(
      (r) => fail('Virtual fixture must not use network: ${r.uri}'),
    );
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final p = _Virtual(dio);
    final ready = _card('virtual-ready');
    final cold = _card('virtual-cold');
    expect(_ready(p, ready), isTrue);
    expect(_ready(p, cold), isFalse);
    p.checks = 0;
    final container = ProviderContainer(overrides: [
      extensionManagerProvider.overrideWith(() => _Registry(p)),
    ]);
    addTearDown(container.dispose);
    final coordinator = container.read(nativeDetailsWarmupCoordinatorProvider);
    coordinator.offer(ready, isCurrent: () => true);
    coordinator.offer(cold, isCurrent: () => true);
    await Future<void>.delayed(Duration.zero);
    expect(p.checks, 2);
    expect(p.warmed, [cold.url]);
    expect(adapter.requests, isEmpty);
  });
}
