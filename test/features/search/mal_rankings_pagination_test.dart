import 'dart:convert';
import 'dart:typed_data';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/network/dio_client_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/search/data/mal_rankings.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Storage extends StorageService {
  final values = <String, String>{};

  @override
  String? getString(String key) => values[key];

  @override
  Future<void> setString(String key, String? value) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

class _Catalogue extends AnimeWitcherNativeProvider {
  _Catalogue(this.available) : super(Dio(), SettingsRepository(_Storage()));

  final Set<int> available;
  final requestedIds = <List<int>>[];

  @override
  Future<List<MultimediaItem>> getAnimesByMalIds(List<int> malIds) async {
    requestedIds.add(malIds);
    return <MultimediaItem>[
      for (final id in malIds)
        if (available.contains(id))
          MultimediaItem(
            title: 'Anime $id',
            url: 'https://animewitcher.com/watch/$id',
            posterUrl: '',
          ),
    ];
  }
}

class _RankReadCountingItem extends MultimediaItem {
  _RankReadCountingItem(this.id)
    : super(
        title: 'Anime $id',
        url: 'https://fixture.invalid/watch/$id',
        posterUrl: '',
      );

  final int id;
  int urlReads = 0;

  @override
  String get url {
    urlReads++;
    return super.url;
  }
}

class _CountedTopTenCatalogue extends _Catalogue {
  _CountedTopTenCatalogue() : super({for (var i = 1; i <= 20; i++) i});

  final nextPage = [for (var i = 11; i <= 20; i++) _RankReadCountingItem(i)];

  @override
  Future<List<MultimediaItem>> getAnimesByMalIds(List<int> malIds) async {
    if (malIds.first == 11) return nextPage;
    return super.getAnimesByMalIds(malIds);
  }
}

class _Alternate extends AnimeWitcherProvider {
  @override String get packageName => 'alternate';
  @override String get name => 'Alternate';
  @override String get mainUrl => 'https://example.test';
  @override String get version => '1';
  @override List<String> get languages => ['ar'];
  @override Set<ProviderType> get supportedTypes => {ProviderType.anime};
  @override Future<List<MultimediaItem>> search(String query, {CancelToken? cancelToken}) async => [];
  @override Future<Map<String, List<MultimediaItem>>> getHome() async => {};
  @override Future<MultimediaItem> getDetails(String url) => throw UnimplementedError();
  @override Future<List<StreamResult>> loadStreams(String url) async => [];
}

class _Manager extends ExtensionManager {
  _Manager(this.native, this.alternate);
  final AnimeWitcherProvider native;
  final AnimeWitcherProvider alternate;
  @override List<AnimeWitcherProvider> build() => [native, alternate];
}

class _RankingsAdapter implements HttpClientAdapter {
  _RankingsAdapter(this.respond, {this.statusCode});

  final Map<String, dynamic> Function(RequestOptions) respond;
  final int Function()? statusCode;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return ResponseBody.fromString(
      jsonEncode(respond(options)),
      statusCode?.call() ?? 200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Map<String, dynamic> _rankingPage(List<int> ids, {required bool hasMore}) => {
  'data': {
    'Page': {
      'pageInfo': {'hasNextPage': hasMore},
      'media': [
        for (final id in ids) {'idMal': id},
      ],
    },
  },
};

const _keptTopKey = 'mal_ranking_anilist_10_page_top';

String _keptTop(String title, {String poster = ''}) => jsonEncode({
  'items': [
    MultimediaItem(
      title: title,
      url: 'https://animewitcher.com/watch/11',
      posterUrl: poster,
    ).toJson(),
  ],
  'nextOffset': 20,
  'hasMore': false,
});

void main() {
  test(
    'search top ten does not inspect the suffix after filling its tenth spot',
    () async {
      final catalog = _CountedTopTenCatalogue();
      final adapter = _RankingsAdapter((options) {
        final page = (options.data as Map)['variables']['page'] as int;
        return _rankingPage(
          page == 1
              ? [for (var i = 1; i <= 9; i++) i]
              : [for (var i = 11; i <= 20; i++) i],
          hasMore: true,
        );
      });
      final dio = Dio()..httpClientAdapter = adapter;
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(_Storage()),
          activeProviderProvider.overrideWithValue(catalog),
          dioClientProvider.overrideWithValue(dio),
        ],
      );
      addTearDown(dio.close);
      addTearDown(container.dispose);
      final items = await container.read(malTopTenProvider.future);
      expect(items.map((item) => item.title), [
        for (var i = 1; i <= 9; i++) 'Anime $i',
        'Anime 11',
      ]);
      expect(adapter.requests, hasLength(2));
      final reads = catalog.nextPage.fold(
        0,
        (total, item) => total + item.urlReads,
      );
      // ignore: avoid_print
      print('NAV0692 supplemental_rank_url_reads=$reads');
      expect(reads, 1);
    },
  );

  test('native ranking is hidden when another anime provider is active', () async {
    final native = _Catalogue({1});
    final alternate = _Alternate();
    final adapter = _RankingsAdapter((_) => _rankingPage([1], hasMore: false));
    final container = ProviderContainer(overrides: [
      extensionManagerProvider.overrideWith(() => _Manager(native, alternate)),
      activeProviderProvider.overrideWithValue(alternate),
      storageServiceProvider.overrideWithValue(_Storage()),
      dioClientProvider.overrideWithValue(Dio()..httpClientAdapter = adapter),
    ]);
    addTearDown(container.dispose);
    final page = await container.read(homeMalRankingPageProvider(MalRanking.top).future);
    expect(page.items, isEmpty);
    expect(adapter.requests, isEmpty);
    expect(native.requestedIds, isEmpty);
  });

  test(
    'an empty first ten discovers rank eleven and keeps its source cursor',
    () async {
      final adapter = _RankingsAdapter((options) {
        final page = (options.data as Map)['variables']['page'] as int;
        return _rankingPage([
          for (var i = (page - 1) * 10 + 1; i <= page * 10; i++) i,
        ], hasMore: page < 3);
      });
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(_Storage()),
          activeProviderProvider.overrideWithValue(_Catalogue({11, 21})),
          dioClientProvider.overrideWithValue(
            Dio()..httpClientAdapter = adapter,
          ),
        ],
      );
      addTearDown(container.dispose);
      final seed = await container.read(
        homeMalRankingPageProvider(MalRanking.top).future,
      );
      expect(seed.items.single.title, 'Anime 11');
      expect(seed.nextOffset, 20);
      expect(seed.hasMore, isTrue);
      final next = await container.read(malRankingLoaderProvider)(
        MalRanking.top,
        seed.nextOffset,
      );
      expect(next.items.single.title, 'Anime 21');
      expect(next.nextOffset, 30);
      expect(next.hasMore, isFalse);
      expect(
        adapter.requests.map(
          (request) => (request.data as Map)['variables']['page'],
        ),
        [1, 2, 3],
      );
    },
  );

  test(
    'empty Home discovery is bounded and preserves access to further pages',
    () async {
      final adapter = _RankingsAdapter((_) => _rankingPage([1], hasMore: true));
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(_Storage()),
          activeProviderProvider.overrideWithValue(_Catalogue({})),
          dioClientProvider.overrideWithValue(
            Dio()..httpClientAdapter = adapter,
          ),
        ],
      );
      addTearDown(container.dispose);
      final seed = await container.read(
        homeMalRankingPageProvider(MalRanking.top).future,
      );
      expect(seed.items, isEmpty);
      expect(seed.nextOffset, 30);
      expect(seed.hasMore, isTrue);
      expect(adapter.requests, hasLength(3));
    },
  );

  test(
    'offline cached seed retains its sparse-page cursor and exhaustion',
    () async {
      final storage = _Storage();
      storage.values['mal_ranking_anilist_10_page_top'] = jsonEncode({
        'items': [
          MultimediaItem(
            title: 'Kept rank eleven',
            url: 'https://animewitcher.com/watch/11',
            posterUrl: '',
          ).toJson(),
        ],
        'nextOffset': 20,
        'hasMore': false,
      });
      final adapter = _RankingsAdapter((_) => throw StateError('offline'));
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          activeProviderProvider.overrideWithValue(_Catalogue({})),
          dioClientProvider.overrideWithValue(
            Dio()..httpClientAdapter = adapter,
          ),
        ],
      );
      addTearDown(container.dispose);
      final seed = await container.read(
        homeMalRankingPageProvider(MalRanking.top).future,
      );
      expect(seed.items.single.title, 'Kept rank eleven');
      expect(seed.nextOffset, 20);
      expect(seed.hasMore, isFalse);
    },
  );

  test(
    'ranking fallback uses the request-start snapshot and artwork policy',
    () async {
      final oldReachability = malArtworkUnreachable.value;
      addTearDown(() => malArtworkUnreachable.value = oldReachability);
      for (final blockedAtStart in [false, true]) {
        malArtworkUnreachable.value = blockedAtStart;
        final storage = _Storage();
        storage.values[_keptTopKey] = _keptTop(
          'Original cached title',
          poster: 'https://cdn.myanimelist.net/images/anime/test.jpg',
        );
        final adapter = _RankingsAdapter((_) {
          // A refresh or host probe may publish a new snapshot while the old
          // request is in flight. Its fallback keeps the original generation.
          storage.values[_keptTopKey] = _keptTop('New concurrent cached title');
          malArtworkUnreachable.value = !blockedAtStart;
          throw StateError('offline');
        });
        final container = ProviderContainer(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            activeProviderProvider.overrideWithValue(_Catalogue({})),
            dioClientProvider.overrideWithValue(
              Dio()..httpClientAdapter = adapter,
            ),
          ],
        );
        addTearDown(container.dispose);
        final page = await container.read(
          homeMalRankingPageProvider(MalRanking.top).future,
        );
        expect(
          page.items.map((item) => item.title),
          blockedAtStart ? <String>[] : ['Original cached title'],
        );
        expect(page.nextOffset, blockedAtStart ? 0 : 20);
        expect(page.hasMore, isFalse);
      }
    },
  );

  test(
    'unauthorized ranking falls back, retains previous title, then refreshes',
    () async {
      final storage = _Storage();
      storage.values[_keptTopKey] = _keptTop('Kept during retry');
      var status = 401;
      final adapter = _RankingsAdapter(
        (_) => _rankingPage([1], hasMore: true),
        statusCode: () => status,
      );
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          activeProviderProvider.overrideWithValue(_Catalogue({1})),
          dioClientProvider.overrideWithValue(
            Dio()..httpClientAdapter = adapter,
          ),
        ],
      );
      addTearDown(container.dispose);
      final provider = homeMalRankingPageProvider(MalRanking.top);
      final subscription = container.listen(provider, (_, _) {});
      addTearDown(subscription.close);
      final kept = await container.read(provider.future);
      expect(kept.items.single.title, 'Kept during retry');
      expect(kept.nextOffset, 20);
      expect(kept.hasMore, isFalse);

      status = 200;
      final refreshing = container.refresh(provider.future);
      expect(container.read(provider).value, same(kept));
      final fresh = await refreshing;
      expect(fresh.items.single.title, 'Anime 1');
      expect(fresh.nextOffset, 10);
      expect(fresh.hasMore, isTrue);
      expect(adapter.requests, hasLength(2));
      expect(storage.values[_keptTopKey], contains('Anime 1'));
    },
  );

  test(
    'legacy 25-entry snapshots cannot seed the new ten-entry cursor',
    () async {
      final storage = _Storage();
      storage.values['mal_ranking_top'] = jsonEncode({
        'items': [
          for (var i = 1; i <= 25; i++)
            MultimediaItem(
              title: 'Old $i',
              url: 'https://animewitcher.com/watch/old-$i',
              posterUrl: '',
            ).toJson(),
        ],
      });
      final adapter = _RankingsAdapter(
        (_) => _rankingPage([for (var i = 1; i <= 10; i++) i], hasMore: true),
      );
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          activeProviderProvider.overrideWithValue(
            _Catalogue({for (var i = 1; i <= 10; i++) i}),
          ),
          dioClientProvider.overrideWithValue(
            Dio()..httpClientAdapter = adapter,
          ),
        ],
      );
      addTearDown(container.dispose);
      final first = await container.read(
        malRankingProvider(MalRanking.top).future,
      );
      expect(first.map((item) => item.title), [
        for (var i = 1; i <= 10; i++) 'Anime $i',
      ]);
      expect(adapter.requests, hasLength(1));
      expect(storage.values['mal_ranking_anilist_10_page_top'], isNotNull);
    },
  );

  test(
    'a fresh first page replaces kept ranking titles before pagination',
    () async {
      final storage = _Storage();
      storage.values['mal_ranking_anilist_10_page_top'] = jsonEncode({
        'items': [
          for (var i = 1; i <= 5; i++)
            MultimediaItem(
              title: 'Kept $i',
              url: 'https://animewitcher.com/watch/$i',
              posterUrl: '',
            ).toJson(),
        ],
        'nextOffset': 10,
        'hasMore': true,
      });
      final adapter = _RankingsAdapter((options) {
        final page = (options.data as Map)['variables']['page'] as int;
        return _rankingPage([
          for (var i = (page - 1) * 10 + 1; i <= page * 10; i++) i,
        ], hasMore: page == 1);
      });
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          activeProviderProvider.overrideWithValue(
            _Catalogue({for (var i = 1; i <= 20; i++) i}),
          ),
          dioClientProvider.overrideWithValue(
            Dio()..httpClientAdapter = adapter,
          ),
        ],
      );
      addTearDown(container.dispose);
      final seed = await container.read(
        malRankingProvider(MalRanking.top).future,
      );
      final next = await container.read(malRankingLoaderProvider)(
        MalRanking.top,
        10,
      );
      expect(seed.map((item) => item.title), [
        for (var i = 1; i <= 10; i++) 'Anime $i',
      ]);
      expect(next.items.map((item) => item.title), [
        for (var i = 11; i <= 20; i++) 'Anime $i',
      ]);
      expect(next.nextOffset, 20);
      expect(next.hasMore, isFalse);
      expect(
        adapter.requests.map(
          (request) => (request.data as Map)['variables']['page'],
        ),
        [1, 2],
      );
    },
  );

  test(
    'ranking requests use ten real upstream entries and the next page',
    () async {
      final adapter = _RankingsAdapter((options) {
        final variables = (options.data as Map?)?['variables'] as Map?;
        final page = variables?['page'] as int? ?? 1;
        return _rankingPage([
          for (var id = (page - 1) * 10 + 1; id <= page * 10; id++) id,
        ], hasMore: page == 1);
      });
      final catalogue = _Catalogue({for (var id = 1; id <= 20; id++) id});
      final container = ProviderContainer(
        overrides: [
          activeProviderProvider.overrideWithValue(catalogue),
          dioClientProvider.overrideWithValue(
            Dio()..httpClientAdapter = adapter,
          ),
        ],
      );
      addTearDown(container.dispose);
      final load = container.read(malRankingLoaderProvider);

      final first = await load(MalRanking.top, 0);
      final next = await load(MalRanking.top, first.nextOffset);

      expect(first.items.length, 10);
      expect(first.nextOffset, 10);
      expect(first.hasMore, isTrue);
      expect(next.items.map((item) => item.title), [
        for (var id = 11; id <= 20; id++) 'Anime $id',
      ]);
      expect(next.nextOffset, 20);
      expect(next.hasMore, isFalse);
      expect(adapter.requests, hasLength(2));
      expect(
        adapter.requests.every(
          (request) => request.uri.host == 'graphql.anilist.co',
        ),
        isTrue,
      );
      expect(
        [
          for (final request in adapter.requests)
            (request.data as Map)['variables']['page'],
        ],
        [1, 2],
      );
      expect(
        [
          for (final request in adapter.requests)
            (request.data as Map)['variables']['perPage'],
        ],
        [10, 10],
      );
    },
  );

  test(
    'sparse catalogue matches still advance the real upstream cursor',
    () async {
      final adapter = _RankingsAdapter((options) {
        final variables = (options.data as Map?)?['variables'] as Map?;
        final page = variables?['page'] as int? ?? 1;
        return _rankingPage(
          page == 1 ? [1, 2, 3] : [11, 12],
          hasMore: page == 1,
        );
      });
      final catalogue = _Catalogue({2, 12});
      final container = ProviderContainer(
        overrides: [
          activeProviderProvider.overrideWithValue(catalogue),
          dioClientProvider.overrideWithValue(
            Dio()..httpClientAdapter = adapter,
          ),
        ],
      );
      addTearDown(container.dispose);
      final load = container.read(malRankingLoaderProvider);

      final first = await load(MalRanking.airing, 0);
      final next = await load(MalRanking.airing, first.nextOffset);
      expect(first.items.single.title, 'Anime 2');
      expect(first.nextOffset, 10);
      expect(next.items.single.title, 'Anime 12');
      expect(next.nextOffset, 20);
      expect(next.hasMore, isFalse);
    },
  );

  test('an empty mapped page keeps upstream hasNextPage', () async {
    final adapter = _RankingsAdapter(
      (_) => _rankingPage([1, 2], hasMore: true),
    );
    final container = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(_Catalogue({})),
        dioClientProvider.overrideWithValue(Dio()..httpClientAdapter = adapter),
      ],
    );
    addTearDown(container.dispose);
    final page = await container.read(malRankingLoaderProvider)(
      MalRanking.popular,
      10,
    );
    expect(page.items, isEmpty);
    expect(page.nextOffset, 20);
    expect(page.hasMore, isTrue);
  });

  test('GraphQL errors and malformed pages remain retryable errors', () async {
    for (final body in <Map<String, dynamic>>[
      {
        'errors': [
          {'message': 'Rate limited'},
        ],
      },
      {
        'data': {'Page': null},
      },
    ]) {
      final adapter = _RankingsAdapter((_) => body);
      await expectLater(
        fetchMalRanking(Dio()..httpClientAdapter = adapter, MalRanking.top, 2),
        throwsStateError,
      );
    }
  });

  test(
    'ranking categories retain their AniList ordering and filters',
    () async {
      final adapter = _RankingsAdapter(
        (_) => _rankingPage([1], hasMore: false),
      );
      final dio = Dio()..httpClientAdapter = adapter;
      for (final ranking in MalRanking.values) {
        await fetchMalRanking(dio, ranking, 1);
      }
      final variables = [
        for (final request in adapter.requests)
          (request.data as Map)['variables'] as Map,
      ];
      expect(variables.map((entry) => entry['sort']), [
        ['TRENDING_DESC'],
        ['SCORE_DESC'],
        ['POPULARITY_DESC'],
        ['SCORE_DESC'],
      ]);
      expect(variables[0]['status'], 'RELEASING');
      expect(variables[3]['format'], 'MOVIE');
    },
  );
}
