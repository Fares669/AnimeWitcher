import 'dart:async';
import 'dart:convert';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/providers/anime_data_source_settings_provider.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/providers/episode_sort_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

final class _Storage extends MemoryStorageService {
  @override
  int getEpisodePosition(
    String epUrl, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;

  @override
  int getEpisodeDuration(
    String epUrl, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;
}

final class _Provider extends AnimeWitcherProvider {
  _Provider([this.packageName = 'test.anime', this.inlineEpisodes]);

  final List<Episode>? inlineEpisodes;
  int detailsCalls = 0;
  int episodeCalls = 0;

  @override
  final String packageName;

  @override
  String get name => 'Test Anime';

  @override
  String get mainUrl => 'https://example.test';

  @override
  String get version => '1';

  @override
  List<String> get languages => const <String>['ar'];

  @override
  Set<ProviderType> get supportedTypes => const <ProviderType>{
    ProviderType.anime,
  };

  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async => const <MultimediaItem>[];

  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async =>
      const <String, List<MultimediaItem>>{};

  @override
  Future<MultimediaItem> getDetails(String url) async {
    detailsCalls++;
    return MultimediaItem(
      title: 'Lazy Anime',
      url: url,
      posterUrl: '',
      contentType: MultimediaContentType.anime,
      provider: packageName,
      episodes: inlineEpisodes,
    );
  }

  @override
  Future<List<Episode>> getEpisodes(String url) async {
    episodeCalls++;
    return <Episode>[
      Episode(name: 'Episode 1', url: 'episode://1', season: 1, episode: 1),
      Episode(name: 'Episode 2', url: 'episode://2', season: 1, episode: 2),
    ];
  }

  @override
  Future<List<StreamResult>> loadStreams(String url) async =>
      const <StreamResult>[];
}

final class _Manager extends ExtensionManager {
  _Manager(this.provider);
  final AnimeWitcherProvider provider;

  @override
  List<AnimeWitcherProvider> build() => <AnimeWitcherProvider>[provider];
}

final class _AscendingSort extends EpisodeSortAscendingNotifier {
  @override
  bool build() => true;

  @override
  void setAscending(bool value) => state = value;
}

final class _EmptyDownloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => const <DownloadItem>[];
}

final class _EmptyHistory extends WatchHistory {
  @override
  List<HistoryItem> build() => const <HistoryItem>[];
}

final class _PageSessionStorage extends SecureTokenStorage {
  _PageSessionStorage(super.storage);

  final session = AnimeWitcherSession(
    uid: 'viewer',
    idToken: 'fixture-token',
    refreshToken: 'fixture-refresh',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
    signInMethod: AnimeWitcherSignInMethod.email,
    email: 'viewer@example.com',
    providerIds: const ['password'],
  );

  @override
  Future<String?> read(String key) async => switch (key) {
    'animewitcher_account_session_v1' => jsonEncode(session.toJson()),
    'animewitcher_account_profile_v1' => jsonEncode(
      const AnimeWitcherProfile(
        documentId: 'profile',
        uid: 'viewer',
        signInMethod: AnimeWitcherSignInMethod.email,
        email: 'viewer@example.com',
        userName: 'Viewer',
        providerIds: ['password'],
      ).toJson(),
    ),
    _ => null,
  };
}

final class _EnabledEpisodeImages extends AnimeDataSourceSettingsNotifier {
  @override
  AnimeDataSourceSettings build() => const AnimeDataSourceSettings();
}

final class _WatchReconciliation extends EpisodeWatchRepository {
  _WatchReconciliation(_Storage storage, AnimeWitcherAccountService account)
    : super(storage, HistoryRepository(storage, account), account, () {});

  var reconciliations = 0;
  bool firstWatched = false;

  @override
  bool isWatched(String mainUrl, Episode episode) =>
      firstWatched && episode.episode == 1;

  @override
  Future<void> reconcileWithCloud(
    String mainUrl,
    Iterable<Episode> episodes,
  ) async {
    reconciliations++;
  }
}

Future<void> _flush() async {
  for (var i = 0; i < 6; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final scenario in [
    'canonical',
    'missing canonical category',
    'legacy favorite',
    'rejected',
  ]) {
    test('native details and membership page request ($scenario)', () async {
      final missingCategory = scenario == 'missing canonical category';
      final legacyFavorite = scenario == 'legacy favorite';
      final rejected = scenario == 'rejected';
      final storage = _Storage();
      final requests = <RequestOptions>[];
      final favoriteReply = Completer<void>();
      final favoriteStarted = Completer<RequestOptions>();
      final firestoreDio = Dio();
      firestoreDio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) async {
            requests.add(request);
            if (request.path.endsWith(':batchGet')) {
              if (rejected) {
                handler.reject(
                  DioException.badResponse(
                    statusCode: 403,
                    requestOptions: request,
                    response: Response<dynamic>(
                      requestOptions: request,
                      statusCode: 403,
                      data: {
                        'error': {
                          'status': 'PERMISSION_DENIED',
                          'message': 'Denied',
                        },
                      },
                    ),
                  ),
                );
                return;
              }
              final payload = request.data as Map<String, dynamic>;
              final names = (payload['documents'] as List).cast<String>();
              handler.resolve(
                Response<dynamic>(
                  requestOptions: request,
                  statusCode: 200,
                  data: [
                    {
                      'found': {
                        'name': names[0],
                        'fields': {
                          'name': {'stringValue': 'Server title'},
                        },
                      },
                    },
                    if (missingCategory)
                      {'missing': names[1]}
                    else
                      {
                        'found': {
                          'name': names[1],
                          'fields': {
                            'type': {'stringValue': 'completed'},
                          },
                        },
                      },
                    if (legacyFavorite)
                      {'missing': names[2]}
                    else
                      {
                        'found': {
                          'name': names[2],
                          'fields': {
                            'anime_doc_id': {'stringValue': 'show'},
                          },
                        },
                      },
                  ].reversed.map(jsonEncode).join('\n'),
                ),
              );
            } else if (rejected && request.method == 'GET') {
              handler.resolve(
                Response<dynamic>(
                  requestOptions: request,
                  statusCode: 200,
                  data: {
                    'name': request.path.split('/v1/').last,
                    'fields': {
                      'type': {'stringValue': 'completed'},
                    },
                  },
                ),
              );
            } else {
              if (!legacyFavorite || !request.path.endsWith(':runQuery')) {
                handler.reject(
                  DioException(
                    requestOptions: request,
                    error: StateError('Unexpected membership lookup'),
                  ),
                );
                return;
              }
              favoriteStarted.complete(request);
              await favoriteReply.future;
              handler.resolve(
                Response<dynamic>(
                  requestOptions: request,
                  statusCode: 200,
                  data: [
                    {
                      'document': {
                        'name': 'projects/animewitcher-1c66d/databases/(default)/documents/users/profile/fav_anime/legacy',
                        'fields': {
                          'anime_doc_id': {'stringValue': 'anime_list/show'},
                        },
                      },
                    },
                  ],
                ),
              );
            }
          },
        ),
      );
      final catalogRequests = <RequestOptions>[];
      final catalogDio = Dio();
      catalogDio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            catalogRequests.add(request);
            handler.resolve(
              Response<dynamic>(
                requestOptions: request,
                statusCode: 200,
                data: request.path.endsWith('/anime_list/show')
                    ? {
                        'fields': {
                          'name': {'stringValue': 'Server title'},
                        },
                      }
                    : <String, dynamic>{},
              ),
            );
          },
        ),
      );
      final provider = AnimeWitcherNativeProvider(
        catalogDio,
        SettingsRepository(storage),
      );
      final account = AnimeWitcherAccountService(
        storage: storage,
        secureStorage: _PageSessionStorage(storage),
        firestore: FirestoreRestClient(dio: firestoreDio),
      );
      await account.restoreCachedSession();
      final container = ProviderContainer(
        overrides: [
          extensionManagerProvider.overrideWith(() => _Manager(provider)),
          activeProviderProvider.overrideWithValue(provider),
          animeWitcherAccountServiceProvider.overrideWithValue(account),
          episodeSortAscendingProvider.overrideWith(() => _AscendingSort()),
          storageServiceProvider.overrideWithValue(storage),
          downloadsProvider.overrideWith(() => _EmptyDownloads()),
          watchHistoryProvider.overrideWith(() => _EmptyHistory()),
        ],
      );
      addTearDown(container.dispose);
      const url = 'https://animewitcher.com/watch/show';
      final item = MultimediaItem(
        title: 'Initial title',
        url: url,
        posterUrl: '',
        contentType: MultimediaContentType.anime,
        provider: provider.packageName,
      );
      final details = detailsControllerProvider(url);
      final rendered = Completer<DetailsState>();
      final subscription = container.listen(details, (_, next) {
        if (next.basicDetailsResolved && !rendered.isCompleted) {
          rendered.complete(next);
        }
      });
      addTearDown(subscription.close);
      final controller = container.read(details.notifier);
      final read = controller.prepareAnimePageRead(item);
      expect(read, isNotNull);
      final membership = read!.membership;
      await controller.loadDetails(item);
      final state = await rendered.future.timeout(const Duration(seconds: 2));
      expect(
        state.details.value?.title,
        'Server title',
        reason: '${state.details}',
      );
      final expectedCategory = missingCategory
          ? null
          : LibraryCategory.completed;
      try {
        expect(await read.category.timeout(const Duration(seconds: 2)), (
          category: expectedCategory,
        ));
        if (legacyFavorite) {
          final queryRequest = await favoriteStarted.future.timeout(
            const Duration(seconds: 2),
          );
          var membershipResolved = false;
          unawaited(membership.then((_) => membershipResolved = true));
          await _flush();
          expect(
            membershipResolved,
            isFalse,
            reason: 'Category is available while the favorite query is held.',
          );
          expect(queryRequest.path, endsWith('/users/profile:runQuery'));
          final query = (queryRequest.data as Map)['structuredQuery'] as Map;
          expect(query['from'], [
            {'collectionId': 'fav_anime'},
          ]);
          final filter = (query['where'] as Map)['fieldFilter'] as Map;
          expect(filter['field'], {'fieldPath': 'anime_doc_id'});
        } else {
          await membership.timeout(const Duration(seconds: 2));
        }
      } finally {
        favoriteReply.complete();
      }
      if (rejected) {
        expect(
          catalogRequests.any((r) => r.path.endsWith('/anime_list/show')),
          isTrue,
        );
        expect(requests.map((r) => r.method), ['POST', 'GET', 'GET']);
      } else {
        expect(catalogRequests.map((r) => r.path), [
          endsWith('/anime_list/show/details/anime_trailer'),
        ]);
        expect(requests.map((r) => r.method), everyElement('POST'));
      }
      expect(requests.first.path, endsWith('/documents:batchGet'));
      expect(requests.first.headers['Authorization'], 'Bearer fixture-token');
      final paths = (requests.first.data as Map)['documents'] as List;
      expect(paths, [
        endsWith('/anime_list/show'),
        endsWith('/users/profile/user_anime/show'),
        endsWith('/users/profile/fav_anime/show'),
      ]);
      expect(requests, hasLength(rejected ? 3 : (legacyFavorite ? 2 : 1)));
      expect(await membership.timeout(const Duration(seconds: 2)), (
        category: expectedCategory,
        favorite: true,
      ));
    });
  }

  test('unchanged episode artwork does not republish the catalog', () async {
    final provider = _Provider();
    final storage = _Storage();
    final account = AnimeWitcherAccountService(
      storage: storage,
      secureStorage: SecureTokenStorage(storage),
    );
    final watch = _WatchReconciliation(storage, account);
    final container = ProviderContainer(
      overrides: [
        extensionManagerProvider.overrideWith(() => _Manager(provider)),
        activeProviderProvider.overrideWithValue(provider),
        episodeSortAscendingProvider.overrideWith(_AscendingSort.new),
        animeDataSourceSettingsProvider.overrideWith(_EnabledEpisodeImages.new),
        storageServiceProvider.overrideWithValue(storage),
        downloadsProvider.overrideWith(_EmptyDownloads.new),
        watchHistoryProvider.overrideWith(_EmptyHistory.new),
        episodeWatchRepositoryProvider.overrideWithValue(watch),
      ],
    );
    addTearDown(container.dispose);
    final item = MultimediaItem(
      title: 'No artwork change',
      url: 'https://example.test/unchanged/episodes',
      posterUrl: '',
      provider: provider.packageName,
      contentType: MultimediaContentType.anime,
    );
    final details = detailsControllerProvider(item.url);
    var publications = 0;
    addTearDown(
      container.listen(details, (previous, next) {
        if (next.episodes.asData?.value.isNotEmpty == true &&
            !identical(previous?.item, next.item)) {
          publications++;
        }
      }).close,
    );
    final controller = container.read(details.notifier);
    await controller.loadDetails(item);
    await _flush();
    await controller.loadEpisodesOnDemand();
    await _flush();
    const baseline = bool.fromEnvironment('AW_ANIZIP_PUBLISH_BASELINE');
    debugPrint(
      'METRIC anizip_catalog_publications=$publications reconciliations=${watch.reconciliations}',
    );
    expect(publications, baseline ? 2 : 1);
    expect(
      watch.reconciliations,
      2,
      reason: 'Observe existing cloud watch refresh',
    );
    expect(container.read(details).episodes.asData!.value, hasLength(2));
    expect(container.read(details).targetEpisode?.url, 'episode://1');

    watch.firstWatched = true;
    container.read(episodeWatchRevisionProvider.notifier).bump();
    expect(container.read(details).targetEpisode?.url, 'episode://2');
  });

  test('Details watch ticks preserve catalog rows and update playback target', () async {
    final storage = _Storage();
    final account = AnimeWitcherAccountService(
      storage: storage,
      secureStorage: SecureTokenStorage(storage),
    );
    final repository = _WatchReconciliation(storage, account);
    final container = ProviderContainer(
      overrides: [
        episodeSortAscendingProvider.overrideWith(_AscendingSort.new),
        storageServiceProvider.overrideWithValue(storage),
        downloadsProvider.overrideWith(_EmptyDownloads.new),
        watchHistoryProvider.overrideWith(_EmptyHistory.new),
        episodeWatchRepositoryProvider.overrideWithValue(repository),
      ],
    );
    addTearDown(container.dispose);

    final item = MultimediaItem(
      title: 'Season normalization, watch and playback',
      url: 'https://example.test/actual-watch-ticks',
      posterUrl: '',
      provider: 'Local',
      contentType: MultimediaContentType.anime,
      episodes: [
        for (var i = 1; i <= 1600; i++)
          Episode(name: 'Episode $i', url: 'episode://$i', episode: i, season: 2),
      ],
    );
    final provider = detailsControllerProvider(item.url);
    addTearDown(container.listen(provider, (_, _) {}).close);
    await container.read(provider.notifier).loadDetails(item);
    final original = container.read(provider).seasonMap[1]!;
    expect(original.where((e) => e.season != 1), isEmpty);

    var replacements = 0;
    for (var tick = 0; tick < 8; tick++) {
      repository.firstWatched = tick.isEven;
      container.read(episodeWatchRevisionProvider.notifier).bump();
      final next = container.read(provider);
      if (!identical(next.seasonMap[1], original)) replacements++;
      expect(next.targetEpisode?.episode, tick.isEven ? 2 : 1);
      expect(next.seasonMap[1]!.length, original.length);
    }
    debugPrint('DETAILS0174 normalized episode snapshots replaced=$replacements');
    const baseline = bool.fromEnvironment('AW_CYCLE0174_STOCK');
    expect(replacements, baseline ? 8 : 0);
  });

  test('movie details also defer episodes until explicitly opened', () async {
    final provider = _Provider();
    final container = ProviderContainer(
      overrides: [
        extensionManagerProvider.overrideWith(() => _Manager(provider)),
        activeProviderProvider.overrideWithValue(provider),
        episodeSortAscendingProvider.overrideWith(() => _AscendingSort()),
        storageServiceProvider.overrideWithValue(_Storage()),
        downloadsProvider.overrideWith(() => _EmptyDownloads()),
        watchHistoryProvider.overrideWith(() => _EmptyHistory()),
      ],
    );
    addTearDown(container.dispose);

    const url = 'https://example.test/movie/lazy';
    final item = MultimediaItem(
      title: 'Lazy Movie',
      url: url,
      posterUrl: '',
      contentType: MultimediaContentType.movie,
      provider: provider.packageName,
    );
    final subscription = container.listen<DetailsState>(
      detailsControllerProvider(url),
      (_, _) {},
      fireImmediately: true,
    );
    addTearDown(subscription.close);
    final controller = container.read(detailsControllerProvider(url).notifier);

    await controller.loadDetails(item);
    await _flush();

    expect(provider.detailsCalls, 1);
    expect(provider.episodeCalls, 0);

    await controller.loadEpisodesOnDemand();
    expect(provider.episodeCalls, 1);
  });

  test(
    'anime details does not request episodes until explicitly opened',
    () async {
      final provider = _Provider();
      final container = ProviderContainer(
        overrides: [
          extensionManagerProvider.overrideWith(() => _Manager(provider)),
          activeProviderProvider.overrideWithValue(provider),
          episodeSortAscendingProvider.overrideWith(() => _AscendingSort()),
          storageServiceProvider.overrideWithValue(_Storage()),
          downloadsProvider.overrideWith(() => _EmptyDownloads()),
          watchHistoryProvider.overrideWith(() => _EmptyHistory()),
        ],
      );
      addTearDown(container.dispose);

      const url = 'https://example.test/anime/lazy';
      final item = MultimediaItem(
        title: 'Lazy Anime',
        url: url,
        posterUrl: '',
        contentType: MultimediaContentType.anime,
        provider: provider.packageName,
      );
      // This family is auto-disposed when nobody listens. Keep the tested
      // controller alive while exercising the two explicit load calls.
      final subscription = container.listen<DetailsState>(
        detailsControllerProvider(url),
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(subscription.close);
      final controller = container.read(
        detailsControllerProvider(url).notifier,
      );

      await controller.loadDetails(item);
      await _flush();

      expect(provider.detailsCalls, 1);
      expect(provider.episodeCalls, 0);

      await controller.loadEpisodesOnDemand();
      expect(provider.episodeCalls, 1);

      await controller.loadEpisodesOnDemand();
      expect(provider.episodeCalls, 1);
    },
  );

  test(
    'details and episodes use the item source instead of the active catalog',
    () async {
      final active = _Provider('test.current');
      final source = _Provider();
      final container = ProviderContainer(
        overrides: [
          extensionManagerProvider.overrideWith(() => _Manager(source)),
          activeProviderProvider.overrideWithValue(active),
          episodeSortAscendingProvider.overrideWith(() => _AscendingSort()),
          storageServiceProvider.overrideWithValue(_Storage()),
          downloadsProvider.overrideWith(() => _EmptyDownloads()),
          watchHistoryProvider.overrideWith(() => _EmptyHistory()),
        ],
      );
      addTearDown(container.dispose);

      final item = MultimediaItem(
        title: 'Saved Anime',
        url: 'https://example.test/anime/saved',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
        provider: source.packageName,
      );
      final details = detailsControllerProvider(item.url);
      addTearDown(container.listen(details, (_, _) {}).close);
      final controller = container.read(details.notifier);

      await controller.loadDetails(item);
      await _flush();
      await controller.loadLinkedEpisode('episode://2');

      expect(source.detailsCalls, 1);
      expect(source.episodeCalls, 1);
      expect(container.read(details).episodes.hasError, isFalse);
      expect(container.read(details).targetEpisode?.url, 'episode://2');
      expect(active.detailsCalls, 0);
      expect(active.episodeCalls, 0);

      final unavailable = item.copyWith(
        url: 'https://example.test/anime/unavailable',
        provider: 'test.unavailable',
      );
      final unavailableDetails = detailsControllerProvider(unavailable.url);
      addTearDown(container.listen(unavailableDetails, (_, _) {}).close);
      final unavailableController = container.read(unavailableDetails.notifier);
      await unavailableController.loadDetails(unavailable);
      await unavailableController.refreshDetails();
      expect(container.read(unavailableDetails).details.hasError, isTrue);
      expect(active.detailsCalls, 0);
      expect(source.detailsCalls, 1);
    },
  );

  test('inline episodes on single-fetch providers populate immediately without a second fetch', () async {
    final provider = _Provider('anime3rb', [
      Episode(
        name: 'Episode 1',
        url: 'https://anime3rb.com/episode/naruto/1',
        season: 1,
        episode: 1,
      ),
    ]);
    final container = ProviderContainer(
      overrides: [
        extensionManagerProvider.overrideWith(() => _Manager(provider)),
        activeProviderProvider.overrideWithValue(provider),
        episodeSortAscendingProvider.overrideWith(() => _AscendingSort()),
        storageServiceProvider.overrideWithValue(_Storage()),
        downloadsProvider.overrideWith(() => _EmptyDownloads()),
        watchHistoryProvider.overrideWith(() => _EmptyHistory()),
      ],
    );
    addTearDown(container.dispose);

    const url = 'https://anime3rb.com/titles/naruto';
    final item = MultimediaItem(
      title: 'Naruto',
      url: url,
      posterUrl: '',
      contentType: MultimediaContentType.anime,
      provider: provider.packageName,
    );
    final details = detailsControllerProvider(url);
    addTearDown(container.listen(details, (_, _) {}).close);
    final controller = container.read(details.notifier);

    await controller.loadDetails(item);
    await _flush();

    expect(provider.detailsCalls, 1);
    expect(provider.episodeCalls, 0);
    expect(container.read(details).episodes.asData?.value, hasLength(1));

    await controller.loadEpisodesOnDemand();
    expect(provider.episodeCalls, 0);
  });
}
