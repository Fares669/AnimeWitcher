import 'dart:async';
import 'dart:convert';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart' show animeWitcherNativeProviderId;
import 'package:animewitcher/core/account/firestore_rest_client.dart' show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/shared/widgets/native_details_warmup.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_MANGA_PREVIEW_READINESS_STOCK');
const _prefix = 'projects/animewitcher-1c66d/databases/(default)/documents/manga_list/';

class _Storage extends StorageService {}

String _previewId(int i, {bool longId = false}) =>
    longId ? 'm${i.toString().padLeft(19, '0')}' : 'm$i';

MultimediaItem _card(int i, {bool longId = false}) => MultimediaItem(
  title: 'Base $i',
  url: 'https://animewitcher.com/manga/${_previewId(i, longId: longId)}',
  posterUrl: '',
  bannerUrl: 'https://fixture.invalid/base-banner-$i.webp',
  provider: animeWitcherNativeProviderId,
  contentType: MultimediaContentType.manga,
  year: 2024,
  status: ShowStatus.upcoming,
  score: 7.1,
  syncData: {'mangaId': _previewId(i, longId: longId), 'existing': 'kept'},
);

Map<String, dynamic> _document(int i, {required bool full, bool longId = false}) => {
  'name': '$_prefix${_previewId(i, longId: longId)}',
  'fields': FirestoreValueCodec.encodeFields({
    'name': '${full ? 'Full' : 'Masked'} $i',
    'story': '${full ? 'Full' : 'Masked'} &amp; story $i',
    'type': 'مانهوا',
    'tags': ['دراما', 'أكشن'],
    'poster_uri': 'https://fixture.invalid/${full ? 'full' : 'masked'}-$i.webp',
    'english_title': 'English $i',
    'mal_id': '${1000 + i}',
    'aniList_id': 2000 + i,
    if (full) 'details': {'mal_rank': 12},
    if (full) 'other_names': ['Alternate $i'],
  }),
};

ResponseBody _jsonWire(Object body, {int status = 200}) => ResponseBody.fromString(jsonEncode(body), status,
  headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});

class _Fixture {
  _Fixture({
    this.denyBatch = false,
    this.holdFull = false,
    this.longIds = false,
  }) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(dio, SettingsRepository(_Storage()));
  }
  final bool denyBatch;
  final bool holdFull;
  final bool longIds;
  final fullStarted = Completer<void>();
  final releaseFull = Completer<void>();
  final batches = <List<String>>[];
  final fullReads = <int>[];
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;

  Future<ResponseBody> _respond(RequestOptions request) async {
    expect(request.uri.host, 'firestore.googleapis.com');
    expect(request.headers['Accept'], 'application/json');
    expect(request.headers['Authorization'], isNull);
    if (request.uri.path.endsWith(':batchGet')) {
      expect(request.method, 'POST');
      expect(request.responseType, ResponseType.plain);
      final payload = request.data as Map<String, dynamic>;
      final docs = (payload['documents'] as List<dynamic>).cast<String>();
      batches.add(docs);
      final mask = (payload['mask'] as Map<String, dynamic>)['fieldPaths'] as List<dynamic>;
      expect(mask, containsAll(['name', 'story', 'tags', 'poster.large', 'mal_id']));
      expect(mask, isNot(contains('other_names')));
      expect(docs.length, inInclusiveRange(1, 12));
      if (denyBatch) {
        return _jsonWire({'error': {'code': 403, 'status': 'PERMISSION_DENIED'}}, status: 403);
      }
      return firestoreNdjson([
        for (final doc in docs.reversed)
          {'found': _document(int.parse(doc.split('/').last.substring(1)),
            full: false, longId: longIds)},
        {'readTime': '2026-01-01T00:00:00Z'},
      ]);
    }
    expect(request.method, 'GET');
    expect(request.uri.path, contains('/manga_list/m'));
    final i = int.parse(request.uri.pathSegments.last.substring(1));
    fullReads.add(i);
    if (holdFull && i == 0) {
      fullStarted.complete();
      await releaseFull.future;
    }
    return _jsonWire(_document(i, full: true, longId: longIds));
  }
}

class _Registry extends ExtensionManager {
  _Registry(this.provider);
  final AnimeWitcherNativeProvider provider;
  @override
  List<AnimeWitcherProvider> build() => [provider];
}

class _VirtualPreview extends AnimeWitcherNativeProvider {
  _VirtualPreview(Dio dio) : super(dio, SettingsRepository(_Storage()));
  int checks = 0;
  @override
  MultimediaItem? cachedMangaPreview(MultimediaItem item) {
    checks++;
    return item.url.endsWith('/m0') ? item : null;
  }
}

void _checkPreview(MultimediaItem actual, MultimediaItem base, int i, {
  required bool full,
  bool longId = false,
}) {
  expect(actual.title, '${full ? 'Full' : 'Masked'} $i');
  expect(actual.description, '${full ? 'Full' : 'Masked'} & story $i');
  expect(actual.posterUrl, 'https://fixture.invalid/${full ? 'full' : 'masked'}-$i.webp');
  expect(actual.url, base.url);
  expect(actual.provider, base.provider);
  expect(actual.bannerUrl, base.bannerUrl);
  expect(actual.year, base.year);
  expect(actual.status, base.status);
  expect(actual.score, base.score);
  expect(actual.tags, ['دراما', 'أكشن']);
  expect(actual.syncData, {
    'mangaId': _previewId(i, longId: longId), 'existing': 'kept', 'malId': '${1000 + i}',
    'anilistId': '${2000 + i}', 'englishTitle': 'English $i',
  });
  expect(actual.episodes, isNull);
}

void main() {
  test('ordinary native manga preview IDs retain exact cold warm and open behavior', () async {
    final f = _Fixture(longIds: true);
    addTearDown(f.dio.close);
    final provider = f.provider;
    final cards = List.generate(12, (i) => _card(i, longId: true));
    final nativeKeys = [for (var i = 0; i < cards.length; i++)
      'manga:${_previewId(i, longId: true)}'];
    expect(cards.map(nativeDetailsWarmupId), nativeKeys);
    expect(cards.every((card) => !provider.hasCachedMangaPreview(card)), isTrue);
    final foreign = cards.first.copyWith(provider: 'other');
    final conflicting = cards.first.copyWith(syncData: {'mangaId': 'other'});
    final query = cards.first.copyWith(url: '${cards.first.url}?from=fixture');
    for (final rejected in [foreign, conflicting, query]) {
      expect(nativeDetailsWarmupId(rejected), isNull);
      expect(provider.hasCachedMangaPreview(rejected), isFalse);
      expect(provider.cachedMangaPreview(rejected), isNull);
    }
    debugPrintSynchronously('C49_MANGA_ID_UTF8_COLD_BEGIN');
    await provider.prefetchMangaPreviewSeeds(cards);
    debugPrintSynchronously('C49_MANGA_ID_UTF8_COLD_END');
    expect(f.batches, [[for (var i = 0; i < cards.length; i++)
      '$_prefix${_previewId(i, longId: true)}']]);
    expect(f.adapter.requests, hasLength(1));
    expect(provider.debugMangaPreviewProjections, 0);
    expect(cards.every(provider.hasCachedMangaPreview), isTrue);
    final first = provider.cachedMangaPreview(cards.first)!;
    _checkPreview(first, cards.first, 0, full: false, longId: true);
    final canonical = await provider.getMangaDetails(cards.first.url);
    expect(canonical.syncData?['awMalRank'], '12');
    expect(f.fullReads, [0]);
    expect(f.adapter.requests, hasLength(2));

    final container = ProviderContainer(overrides: [
      extensionManagerProvider.overrideWith(() => _Registry(provider)),
    ]);
    addTearDown(container.dispose);
    final coordinator = container.read(nativeDetailsWarmupCoordinatorProvider);
    final before = provider.debugMangaPreviewProjections;
    debugPrintSynchronously('C49_MANGA_ID_UTF8_WARM_BEGIN');
    for (var round = 0; round < 40; round++) {
      if (round == 20) container.read(accountDataRevisionProvider.notifier).bump();
      for (final item in cards) {
        coordinator.offer(item, isCurrent: () => true);
      }
      // Drain the actual pending viewport offers. Cached readiness and the
      // direct warm path must both remain network- and projection-free.
      await Future<void>.delayed(Duration.zero);
      await provider.prefetchMangaPreviewSeeds(cards);
    }
    debugPrintSynchronously('C49_MANGA_ID_UTF8_WARM_END');
    expect(provider.debugMangaPreviewProjections, before);
    expect(f.adapter.requests, hasLength(2));

    final opened = <Map<String, dynamic>>[];
    debugPrintSynchronously('C49_MANGA_ID_UTF8_OPEN_BEGIN');
    for (var i = 0; i < cards.length; i++) {
      final result = (await provider.loadMangaPreview(cards[i]))!;
      _checkPreview(result, cards[i], i, full: i == 0, longId: true);
      opened.add(result.toJson());
    }
    debugPrintSynchronously('C49_MANGA_ID_UTF8_OPEN_END');
    expect(provider.debugMangaPreviewProjections - before, 12);
    expect(f.adapter.requests, hasLength(2));
    expect(first.title, 'Masked 0');
    expect(await provider.loadMangaPreview(conflicting), isNull);
    expect(await provider.loadMangaPreview(foreign), isNull);
    expect(await provider.loadMangaPreview(query), isNull);
    expect(f.adapter.requests, hasLength(2));
    final wire = jsonEncode({
      'nativeKeys': nativeKeys,
      'batches': f.batches,
      'fullReads': f.fullReads,
      'opened': opened,
    });
    debugPrintSynchronously(
      'C49_MANGA_ID_UTF8_WIRE cards=${cards.length} rounds=40 '
      'requests=${f.adapter.requests.length} warmProjections=0 openProjections=12 '
      'sha=${sha256.convert(utf8.encode(wire))}',
    );
  });

  test('real manga viewport readiness and prefetch avoid discarded masked/full model projections', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final p = f.provider;
    final cards = List.generate(12, _card);
    final complete = _card(99).copyWith(description: 'Complete base', posterUrl: 'https://fixture.invalid/complete.webp', tags: const ['Drama']);
    final foreign = complete.copyWith(provider: 'other');
    final invalid = complete.copyWith(url: 'https://animewitcher.com/manga/unsafe%2Fid');
    expect(cards.every((item) => !p.hasCachedMangaPreview(item)), isTrue);
    expect(p.hasCachedMangaPreview(complete), isTrue);
    expect(p.hasCachedMangaPreview(foreign), isFalse);
    expect(p.hasCachedMangaPreview(invalid), isFalse);
    await p.prefetchMangaPreviewSeeds([...cards, complete, foreign, invalid]);
    expect(f.batches.single, [for (var i = 0; i < 12; i++) '${_prefix}m$i']);
    expect(p.debugMangaPreviewProjections, 0);
    final masked = p.cachedMangaPreview(cards.first)!;
    _checkPreview(masked, cards.first, 0, full: false);
    final canonical = await p.getMangaDetails(cards.first.url);
    expect(canonical.syncData?['awMalRank'], '12');
    expect(f.fullReads, [0]);
    final beforeFull = p.cachedMangaPreview(cards.first)!;
    _checkPreview(beforeFull, cards.first, 0, full: true);
    expect(p.debugMangaPreviewProjections, 2);
    final container = ProviderContainer(overrides: [extensionManagerProvider.overrideWith(() => _Registry(p))]);
    addTearDown(container.dispose);
    final coordinator = container.read(nativeDetailsWarmupCoordinatorProvider);
    final before = p.debugMangaPreviewProjections;
    for (var round = 0; round < 10; round++) {
      if (round == 5) container.read(accountDataRevisionProvider.notifier).bump();
      for (final item in [...cards, complete, foreign, invalid]) {
        coordinator.offer(item, isCurrent: () => true);
      }
      await Future<void>.delayed(Duration.zero);
      await p.prefetchMangaPreviewSeeds([...cards, complete, foreign, invalid]);
    }
    final work = p.debugMangaPreviewProjections - before;
    expect(work, _stock ? 240 : 0);
    expect(f.adapter.requests, hasLength(2));
    final actual = <Map<String, dynamic>>[];
    for (var i = 0; i < cards.length; i++) {
      final result = (await p.loadMangaPreview(cards[i]))!;
      _checkPreview(result, cards[i], i, full: i == 0);
      actual.add(result.toJson());
    }
    expect(p.debugMangaPreviewProjections - before - work, 12);
    expect(f.adapter.requests, hasLength(2));
    expect(masked.title, 'Masked 0');
    expect(await p.loadMangaPreview(complete), same(complete));
    expect(await p.loadMangaPreview(foreign), isNull);
    debugPrintSynchronously('MANGA_PREVIEW_READINESS stock=$_stock warm_checks=240 projections=$work requests=${f.adapter.requests.length} json_sha=${sha256.convert(utf8.encode(jsonEncode(actual)))}');
  });

  test('pending full read is not ready; only the other exact ID is warmed', () async {
    final f = _Fixture(holdFull: true);
    addTearDown(f.dio.close);
    final p = f.provider;
    final first = _card(0);
    final second = _card(1);
    final pending = p.getMangaDetails(first.url);
    await f.fullStarted.future.timeout(const Duration(seconds: 5));
    try {
      expect(p.hasCachedMangaPreview(first), isFalse);
      await p.prefetchMangaPreviewSeeds([first, second]);
      expect(f.batches.single, ['${_prefix}m1']);
      expect(p.hasCachedMangaPreview(second), isTrue);
      expect(p.hasCachedMangaPreview(first), isFalse);
    } finally {
      f.releaseFull.complete();
    }
    await pending;
    expect(p.hasCachedMangaPreview(first), isTrue);
    _checkPreview((await p.loadMangaPreview(first))!, first, 0, full: true);
    expect(f.adapter.requests, hasLength(2));
  });

  test('denied batch keeps existing backoff and canonical on-open fallback', () async {
    final f = _Fixture(denyBatch: true);
    addTearDown(f.dio.close);
    final first = _card(0);
    await f.provider.prefetchMangaPreviewSeeds([first]);
    expect(f.provider.hasCachedMangaPreview(first), isFalse);
    await f.provider.prefetchMangaPreviewSeeds([first]);
    expect(f.adapter.requests, hasLength(1));
    _checkPreview((await f.provider.loadMangaPreview(first))!, first, 0, full: true);
    expect(f.provider.hasCachedMangaPreview(first), isTrue);
    expect(f.adapter.requests, hasLength(2));
  });

  test('new readiness API preserves a subclass virtual cached preview override', () {
    final dio = Dio()..httpClientAdapter = FirestoreWireAdapter((_) => throw StateError('unexpected request'));
    addTearDown(dio.close);
    final p = _VirtualPreview(dio);
    expect(p.hasCachedMangaPreview(_card(0)), isTrue);
    expect(p.hasCachedMangaPreview(_card(1)), isFalse);
    expect(p.checks, 2);
    expect(p.debugMangaPreviewProjections, 0);
  });
}
