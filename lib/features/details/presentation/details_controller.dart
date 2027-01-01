import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:collection/collection.dart';
import '../../../core/services/download_v2/download_task_status.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/account/account_providers.dart';
import '../../../core/account/animewitcher_account_config.dart';
import '../../../core/account/animewitcher_account_service.dart';
import '../../../core/account/animewitcher_character_models.dart'
    show animeWitcherExtraTabPreviewSlots;
import '../../../core/account/animewitcher_comment_models.dart'
    show animeWitcherNativeProviderId;
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/item_provider_resolution.dart';
import '../../../core/extensions/providers/animewitcher_native_provider.dart';

import 'package:animewitcher/core/storage/episode_watch_repository.dart';

import '../../library/presentation/history_provider.dart';
import 'playback_launcher.dart';
import '../../library/presentation/downloads_provider.dart';
import '../../../core/providers/anime_data_source_settings_provider.dart';
import '../../../core/providers/episode_sort_provider.dart';
import '../../../core/services/anizip_service.dart';
import '../../../core/services/anilist_franchise_service.dart';
import '../../../core/services/download_v2/download_v2_identity.dart';
import '../../../core/services/download_v2/download_v2_models.dart';
import 'downloaded_file_provider.dart';
import 'details_episode_artwork.dart';
import 'details_item_merge.dart';
import 'details_franchise_works.dart';
import 'details_play_order.dart';
import '../../../core/network/next_airing_timeout.dart';
import '../../../core/utils/app_utils.dart';

part 'details_controller.g.dart';

/// In-memory controller scope; native URLs remain compatible with legacy views.
String detailsControllerKey(MultimediaItem item) => item.url;

/// Download notifications must only refresh cards owned by the same provider.
Set<String> activeVideoDownloadUrlsForItem(
  List<DownloadItem> downloads,
  MultimediaItem details,
) {
  final urls = <String>{};
  final seriesUrl = details.url.trim();
  final owner = details.provider;
  String? ownerScope;
  Map<String?, bool>? otherProviders;
  for (final download in downloads) {
    // Drop terminal or other-title rows before resolving provider aliases.
    // Extension provider scopes compute a digest on each comparison.
    if (download.mediaKind != DownloadMediaKind.videoEpisode ||
        download.status == TaskStatus.complete ||
        download.status == TaskStatus.canceled ||
        download.item.url.trim() != seriesUrl) {
      continue;
    }
    final provider = download.item.provider;
    if (provider != owner) {
      // Keep exact IDs on the allocation-free fast path. Resolve the common
      // aliases and foreign IDs only once per snapshot, without retaining its
      // rows or allowing a malformed catalog to grow an unbounded cache.
      if (otherProviders == null) {
        ownerScope = downloadProviderScopeV2(owner);
        otherProviders = <String?, bool>{};
      }
      var matches = otherProviders[provider];
      if (matches == null) {
        matches = downloadProviderScopeV2(provider) == ownerScope;
        if (otherProviders.length < 4) {
          otherProviders[provider] = matches;
        }
      }
      if (!matches) continue;
    }
    final trackingUrl = download.trackingUrl.trim();
    if (trackingUrl.isNotEmpty) urls.add(trackingUrl);
    final episodeUrl = download.episode?.url.trim() ?? '';
    if (episodeUrl.isNotEmpty) urls.add(episodeUrl);
  }
  return urls;
}

String episodeSelectionKey(Episode episode) =>
    '${episode.season}|${episode.episode}|${episode.dubStatus.name}|${episode.url}';

/// The metadata visible before an absent trailer or Similar list settled
/// empty. Keep just one input pair, never a chain or an episode catalog.
final class EmptyDetailsSection {
  EmptyDetailsSection._(DetailsState source)
    : item = source.item!,
      details = source.details;

  final MultimediaItem item;
  final AsyncValue<MultimediaItem?> details;
}

class DetailsState {
  final AsyncValue<MultimediaItem?> details;
  final AsyncValue<List<Episode>> episodes;

  // The legacy empty snapshot before the optional catalog request is not a
  // result. Cinematic Details can paint the expanded section during that gap.
  final bool episodeCatalogDeferred;
  final AsyncValue<List<Actor>> cast;
  final AsyncValue<List<Trailer>> trailers;
  final AsyncValue<List<MultimediaItem>> related;
  final bool relatedHasMore;
  final AsyncValue<List<MultimediaItem>> recommendations;
  final bool similarHasMore;
  final Map<int, List<Episode>> seasonMap;
  final int selectedSeason;
  final bool isMovie;
  final MultimediaItem? item;
  final bool isLaunching;
  final Episode? targetEpisode;
  final bool isAscending;
  final int selectedRangeIndex;
  final DubStatus selectedDubStatus;
  final Set<String> selectedEpisodeKeys;
  final bool basicDetailsResolved;
  final bool detailsRefreshFailed;
  final bool nextAiringResolved;
  final EmptyDetailsSection? beforeEmptySections;

  EmptyDetailsSection? get _emptySectionSource {
    final current = item;
    if (!basicDetailsResolved ||
        current == null ||
        current.runtimeType != MultimediaItem ||
        !identical(current, details.asData?.value) ||
        (current.episodes?.isNotEmpty ?? false)) {
      return null;
    }
    return beforeEmptySections ?? EmptyDetailsSection._(this);
  }

  const DetailsState({
    this.details = const AsyncLoading(),
    this.episodes = const AsyncLoading(),
    this.episodeCatalogDeferred = false,
    this.cast = const AsyncLoading(),
    this.trailers = const AsyncLoading(),
    this.related = const AsyncLoading(),
    this.relatedHasMore = false,
    this.recommendations = const AsyncLoading(),
    this.similarHasMore = false,
    this.seasonMap = const {},
    this.selectedSeason = 1,
    this.isMovie = false,
    this.item,
    this.isLaunching = false,
    this.targetEpisode,
    this.isAscending = true,
    this.selectedRangeIndex = 0,
    this.selectedDubStatus = DubStatus.none,
    this.selectedEpisodeKeys = const <String>{},
    this.basicDetailsResolved = false,
    this.detailsRefreshFailed = false,
    this.nextAiringResolved = false,
    this.beforeEmptySections,
  });

  DetailsState copyWith({
    AsyncValue<MultimediaItem?>? details,
    AsyncValue<List<Episode>>? episodes,
    bool? episodeCatalogDeferred,
    AsyncValue<List<Actor>>? cast,
    AsyncValue<List<Trailer>>? trailers,
    AsyncValue<List<MultimediaItem>>? related,
    bool? relatedHasMore,
    AsyncValue<List<MultimediaItem>>? recommendations,
    bool? similarHasMore,
    Map<int, List<Episode>>? seasonMap,
    int? selectedSeason,
    bool? isMovie,
    MultimediaItem? item,
    bool? isLaunching,
    Episode? targetEpisode,
    bool? isAscending,
    int? selectedRangeIndex,
    DubStatus? selectedDubStatus,
    Set<String>? selectedEpisodeKeys,
    bool? basicDetailsResolved,
    bool? detailsRefreshFailed,
    bool? nextAiringResolved,
    EmptyDetailsSection? beforeEmptySections,
  }) {
    return DetailsState(
      details: details ?? this.details,
      episodes: episodes ?? this.episodes,
      episodeCatalogDeferred:
          episodeCatalogDeferred ?? this.episodeCatalogDeferred,
      cast: cast ?? this.cast,
      trailers: trailers ?? this.trailers,
      related: related ?? this.related,
      relatedHasMore: relatedHasMore ?? this.relatedHasMore,
      recommendations: recommendations ?? this.recommendations,
      similarHasMore: similarHasMore ?? this.similarHasMore,
      seasonMap: seasonMap ?? this.seasonMap,
      selectedSeason: selectedSeason ?? this.selectedSeason,
      isMovie: isMovie ?? this.isMovie,
      item: item ?? this.item,
      isLaunching: isLaunching ?? this.isLaunching,
      targetEpisode: targetEpisode ?? this.targetEpisode,
      isAscending: isAscending ?? this.isAscending,
      selectedRangeIndex: selectedRangeIndex ?? this.selectedRangeIndex,
      selectedDubStatus: selectedDubStatus ?? this.selectedDubStatus,
      selectedEpisodeKeys: selectedEpisodeKeys ?? this.selectedEpisodeKeys,
      basicDetailsResolved: basicDetailsResolved ?? this.basicDetailsResolved,
      detailsRefreshFailed: detailsRefreshFailed ?? this.detailsRefreshFailed,
      nextAiringResolved: nextAiringResolved ?? this.nextAiringResolved,
      // Any new snapshot clears this exception by default, including metadata
      // changes that MultimediaItem.== would ignore.
      beforeEmptySections: details == null && item == null
          ? this.beforeEmptySections
          : beforeEmptySections,
    );
  }

  /// Historical full-metadata readiness signal. Details itself now renders
  /// immediately and must not use this as a navigation or hero paint gate.
  bool get isShellReady => basicDetailsResolved;
}

@riverpod
class DetailsController extends _$DetailsController {
  Future<void>? _episodesLoadFuture;
  AnimeWitcherProvider? _lastEpisodesProvider;
  String? _lastEpisodesUrl;
  String? _linkedEpisodeUrl;
  bool _episodesRequested = false;
  bool _episodesFetched = false;
  bool _loadStarted = false;
  bool _castLoadStarted = false;
  bool _relatedLoadStarted = false;
  bool _recommendationsLoadStarted = false;
  int _loadGeneration = 0;
  int _catalogFilterGeneration = 0;
  bool? _hidesEcchiAtLoad;
  ({Map<int, List<Episode>> catalog, Set<String> keys})? _completeSelection;
  List<Episode>? _lastPlaybackInput;
  List<Episode>? _canonicalPlaybackRows;
  ({String url, Episode? episode})? _linkedPlayback;

  @override
  DetailsState build(String itemUrl) {
    List<DownloadItem>? lastDownloads;
    (String?, String)? lastDownloadScope;
    Set<String>? lastActiveDownloadUrls;
    ref.listen(downloadsProvider, (prev, next) {
      final details = state.details.asData?.value;
      if (details == null) {
        lastDownloads = null;
        lastDownloadScope = null;
        lastActiveDownloadUrls = null;
        return;
      }

      final scope = (details.provider, details.url);
      final before = prev?.value ?? const <DownloadItem>[];
      final after = next.value ?? const <DownloadItem>[];
      // Downloads publishes a fresh snapshot whenever rows change. The
      // previous value was already projected on the last notification.
      final previousSet =
          identical(lastDownloads, before) && lastDownloadScope == scope
          ? lastActiveDownloadUrls!
          : activeVideoDownloadUrlsForItem(before, details);
      final currentSet = identical(before, after)
          ? previousSet
          : activeVideoDownloadUrlsForItem(after, details);
      lastDownloads = after;
      lastDownloadScope = scope;
      lastActiveDownloadUrls = currentSet;
      final finishingUrls = previousSet.difference(currentSet);

      if (finishingUrls.isNotEmpty) {
        if (kDebugMode) {
          debugPrint(
            '[DetailsController] Re-checking status immediately after download finished: $finishingUrls',
          );
        }

        if (finishingUrls.contains(details.url)) {
          ref.read(downloadedFilesProvider.notifier).checkFile(details);
        }

        final episodes =
            state.episodes.asData?.value ??
            details.episodes ??
            const <Episode>[];
        for (final ep in episodes) {
          if (finishingUrls.contains(ep.url)) {
            ref
                .read(downloadedFilesProvider.notifier)
                .checkFile(details, episode: ep);
          }
        }
      }
    });

    ref.listen<int>(accountDataRevisionProvider, (previous, next) {
      if (previous == next) return;
      unawaited(_reloadFilteredCatalogLists());
    });

    ref.listen(watchHistoryProvider, (_, _) => _refreshPlaybackTarget());
    ref.listen(
      episodeWatchRevisionProvider,
      (_, _) => _refreshPlaybackTarget(),
    );

    ref.listen(episodeSortAscendingProvider, (_, ascending) {
      if (state.isAscending != ascending) {
        state = state.copyWith(isAscending: ascending);
      }
    });
    final savedAscending = ref.read(episodeSortAscendingProvider);

    return DetailsState(isAscending: savedAscending);
  }

  void setSeason(int season) {
    if (state.seasonMap.containsKey(season)) {
      state = state.copyWith(selectedSeason: season, selectedRangeIndex: 0);
    }
  }

  void toggleSort() {
    final nextAscending = !state.isAscending;
    state = state.copyWith(isAscending: nextAscending);

    ref.read(episodeSortAscendingProvider.notifier).setAscending(nextAscending);
  }

  void toggleEpisodeSelection(Episode episode) {
    _completeSelection = null;
    final next = Set<String>.from(state.selectedEpisodeKeys);
    final key = episodeSelectionKey(episode);

    if (!next.add(key)) {
      next.remove(key);
    }

    state = state.copyWith(selectedEpisodeKeys: next);
  }

  void selectAllEpisodes() {
    final catalog = state.seasonMap;
    final allEpisodeKeys = catalog.values
        .expand((episodes) => episodes)
        .map(episodeSelectionKey)
        .toSet();

    if (allEpisodeKeys.isEmpty) return;

    _completeSelection = (catalog: catalog, keys: allEpisodeKeys);
    state = state.copyWith(selectedEpisodeKeys: allEpisodeKeys);
  }

  /// Materialize the user's chosen rows in the catalog's original order.
  List<Episode> selectedEpisodes() {
    final catalog = state.seasonMap;
    final keys = state.selectedEpisodeKeys;
    if (keys.isEmpty) return const <Episode>[];
    final rows = catalog.values.expand((episodes) => episodes);
    final complete = _completeSelection;
    if (complete != null &&
        identical(complete.catalog, catalog) &&
        identical(complete.keys, keys)) {
      return rows.toList(growable: false);
    }
    return rows
        .where((episode) => keys.contains(episodeSelectionKey(episode)))
        .toList(growable: false);
  }

  void clearEpisodeSelection() {
    _completeSelection = null;
    if (state.selectedEpisodeKeys.isEmpty) {
      return;
    }

    state = state.copyWith(selectedEpisodeKeys: const <String>{});
  }

  Future<void> setSelectedEpisodesWatched(String mainUrl, bool watched) async {
    if (state.selectedEpisodeKeys.isEmpty) {
      return;
    }

    final selection = selectedEpisodes();

    if (selection.isEmpty) {
      clearEpisodeSelection();
      return;
    }

    final contextItem = state.item;
    final watchRepo = ref.read(episodeWatchRepositoryProvider);
    if (contextItem == null) {
      await watchRepo.setManyWatched(mainUrl, selection, watched);
      await ref.read(continueWatchingProvider.notifier).remove(mainUrl);
    } else {
      await setEpisodesWatchedFor(watchRepo, contextItem, selection, watched);
      await ref
          .read(continueWatchingProvider.notifier)
          .removeForItem(contextItem);
    }

    if (!ref.mounted) {
      return;
    }

    clearEpisodeSelection();

    // The local batch changed watch flags, not the episode catalog.
    _refreshPlaybackTarget();
  }

  void setDubStatus(DubStatus status) {
    state = state.copyWith(selectedDubStatus: status, selectedRangeIndex: 0);
  }

  void setLaunching(bool value) {
    if (state.isLaunching != value) {
      state = state.copyWith(isLaunching: value);
    }
  }

  AnimeLibraryRead? prepareAnimePageRead(MultimediaItem item) {
    if (_loadStarted || item.provider == 'Local' || item.provider == 'Remote') {
      return null;
    }
    final provider = ref.read(itemSourceProvider(item.provider));
    if (provider is! AnimeWitcherNativeProvider ||
        !provider.acceptsDetailsBatch(
          AnimeWitcherAccountConfig.projectId,
          item.url,
        )) {
      return null;
    }
    final request = ref
        .read(animeWitcherAccountServiceProvider)
        .startAnimePageRead(item.url);
    if (request == null) return null;
    provider.prepareDetailsBatch(item.url, request.catalog);
    return (category: request.category, membership: request.membership);
  }

  Future<void> loadDetails(MultimediaItem item, {bool autoPlay = false}) async {
    if (_loadStarted) return;
    _loadStarted = true;
    final generation = ++_loadGeneration;

    state = state.copyWith(
      details: const AsyncLoading(),
      episodes: const AsyncData(<Episode>[]),
      episodeCatalogDeferred: true,
      cast: const AsyncLoading(),
      trailers: const AsyncLoading(),
      related: const AsyncLoading(),
      recommendations: const AsyncLoading(),
      basicDetailsResolved: false,
      detailsRefreshFailed: false,
      nextAiringResolved: false,
      item: item,
      isMovie:
          item.contentType == MultimediaContentType.movie ||
          item.contentType == MultimediaContentType.livestream,
    );

    try {
      if (item.provider == 'Local' || item.provider == 'Remote') {
        var itemToUse = item;
        if (itemToUse.episodes == null || itemToUse.episodes!.isEmpty) {
          itemToUse = itemToUse.copyWith(
            episodes: [
              Episode(
                name: itemToUse.title,
                url: itemToUse.url,
                posterUrl: itemToUse.posterUrl,
              ),
            ],
          );
        }

        final sorted =
            _processEpisodes(itemToUse.episodes, itemToUse, isInitial: true) ??
            const <Episode>[];
        final rendered = itemToUse.copyWith(episodes: sorted);
        state = state.copyWith(
          details: AsyncData(rendered),
          episodes: AsyncData(sorted),
          episodeCatalogDeferred: false,
          cast: AsyncData(rendered.cast ?? const <Actor>[]),
          trailers: AsyncData(rendered.trailers ?? const <Trailer>[]),
          related: AsyncData(rendered.related ?? const <MultimediaItem>[]),
          recommendations: AsyncData(
            rendered.recommendations ?? const <MultimediaItem>[],
          ),
          basicDetailsResolved: true,
          nextAiringResolved: true,
          item: rendered,
        );
        return;
      }

      final provider = ref.read(itemSourceProvider(item.provider));
      if (provider == null) {
        throw Exception('لم يتم العثور على مزود التشغيل.');
      }

      _lastEpisodesProvider = provider;
      _lastEpisodesUrl = item.url;
      _hidesEcchiAtLoad = _nativeCatalogFilter(provider);
      if (!provider.supportsIndependentDetailSections) {
        state = state.copyWith(nextAiringResolved: true);
      }

      unawaited(_loadBasicDetails(provider, item, generation));
      if (provider is AnimeWitcherNativeProvider) {
        // If the user opened the card mid-prefetch, accept the already
        // running metadata read opportunistically. It never starts another
        // request and cannot hold up or overwrite authoritative details.
        try {
          final pendingSeed = provider.pendingDetailsSeed(item);
          if (pendingSeed != null) {
            unawaited(_applyPendingSeed(pendingSeed, item, generation));
          }
        } catch (_) {
          // The authoritative request is already running independently.
        }
      }
      // The collapsed Episodes section owns the first catalog request for
      // series and movies alike. Explicit autoplay is already playback intent,
      // so it remains the only eager path.
      if (autoPlay) {
        unawaited(loadEpisodesOnDemand());
      }

      if (provider.supportsIndependentDetailSections) {
        unawaited(
          _loadTrailersInBackground(provider, item.url, item, generation),
        );
        unawaited(
          _loadNextAiringInBackground(provider, item.url, item, generation),
        );
      }
    } catch (error, stackTrace) {
      if (!ref.mounted || generation != _loadGeneration) return;
      final asyncError = AsyncError<MultimediaItem?>(error, stackTrace);
      state = state.copyWith(
        details: asyncError,
        episodes: AsyncError<List<Episode>>(error, stackTrace),
        episodeCatalogDeferred: false,
        cast: AsyncError<List<Actor>>(error, stackTrace),
        trailers: AsyncError<List<Trailer>>(error, stackTrace),
        related: AsyncError<List<MultimediaItem>>(error, stackTrace),
        recommendations: AsyncError<List<MultimediaItem>>(error, stackTrace),
        basicDetailsResolved: true,
        nextAiringResolved: true,
      );
    }
  }

  Future<void> _applyPendingSeed(
    Future<MultimediaItem?> pendingSeed,
    MultimediaItem initialItem,
    int generation,
  ) async {
    try {
      final seed = await pendingSeed;
      if (seed == null ||
          !ref.mounted ||
          generation != _loadGeneration ||
          state.basicDetailsResolved ||
          !state.details.isLoading ||
          seed.url != initialItem.url ||
          seed.provider != initialItem.provider) {
        return;
      }
      final current = state.item ?? initialItem;
      final merged = mergeDetailsItem(
        fallback: current,
        incoming: seed,
        episodes: state.episodes.asData?.value ?? current.episodes,
      ).copyWith(
        cast: current.cast,
        trailers: current.trailers,
        related: current.related,
        recommendations: current.recommendations,
        nextAiring: current.nextAiring,
      );
      state = state.copyWith(
        item: merged,
        isMovie:
            merged.contentType == MultimediaContentType.movie ||
            merged.contentType == MultimediaContentType.livestream,
      );
    } catch (_) {
      // Prefetch failure belongs to neither page error nor playback. The full
      // details request independently completes or exposes its own retry.
    }
  }

  /// Reloads details, episodes, and already-visible sections from the server.
  /// Keeps the current page on screen so pull-to-refresh matches Home / lists.
  Future<void> refreshDetails() async {
    final item = state.item;
    if (item == null) return;
    if (item.provider == 'Local' || item.provider == 'Remote') return;

    final provider =
        _lastEpisodesProvider ?? ref.read(itemSourceProvider(item.provider));
    if (provider == null) return;

    if (state.detailsRefreshFailed) {
      state = state.copyWith(detailsRefreshFailed: false);
    }
    provider.prepareForNetworkRetry();
    provider.invalidateDetailCaches(item.url);

    final reloadEpisodes = _episodesRequested;
    _episodesLoadFuture = null;
    _episodesFetched = false;

    final reloadCast = state.cast.hasValue;
    final reloadRelated = _relatedLoadStarted || state.related.hasValue;
    final reloadRecommendations =
        _recommendationsLoadStarted || state.recommendations.hasValue;
    _castLoadStarted = reloadCast;
    _relatedLoadStarted = reloadRelated;
    _recommendationsLoadStarted = reloadRecommendations;

    final generation = ++_loadGeneration;
    _loadStarted = true;
    _lastEpisodesProvider = provider;
    _lastEpisodesUrl = item.url;
    _hidesEcchiAtLoad = _nativeCatalogFilter(provider);

    final tasks = <Future<void>>[
      _loadBasicDetails(provider, item, generation),
      if (reloadEpisodes) loadEpisodesOnDemand(forceReload: true),
    ];
    if (provider.supportsIndependentDetailSections) {
      tasks.add(
        _loadTrailersInBackground(provider, item.url, item, generation),
      );
      tasks.add(
        _loadNextAiringInBackground(provider, item.url, item, generation),
      );
      if (reloadCast) {
        tasks.add(_loadCastInBackground(provider, item.url, item, generation));
      }
      if (reloadRelated) {
        tasks.add(
          _loadRelatedInBackground(provider, item.url, item, generation),
        );
      }
      if (reloadRecommendations) {
        tasks.add(
          _loadRecommendationsInBackground(
            provider,
            item.url,
            item,
            generation,
          ),
        );
      }
    }

    await Future.wait(tasks);
  }

  Future<void> _loadBasicDetails(
    AnimeWitcherProvider provider,
    MultimediaItem initialItem,
    int generation,
  ) async {
    try {
      final fetchedItem = await provider.getDetails(initialItem.url);
      if (!ref.mounted || generation != _loadGeneration) return;

      final withProvider = fetchedItem.copyWith(
        provider: provider.packageName,
        tmdbId: fetchedItem.tmdbId ?? initialItem.tmdbId,
        imdbId: fetchedItem.imdbId ?? initialItem.imdbId,
      );
      final current = state.item ?? initialItem;
      final currentEpisodes = state.episodes.asData?.value ?? current.episodes;
      final completeDetails = mergeDetailsItem(
        fallback: current,
        incoming: withProvider,
        episodes: currentEpisodes,
      );
      final independent = provider.supportsIndependentDetailSections;
      final currentCast = state.cast.asData?.value ?? current.cast;
      final currentTrailers = state.trailers.asData?.value ?? current.trailers;
      final nativeFranchise =
          provider is AnimeWitcherNativeProvider &&
          provider.packageName == animeWitcherNativeProviderId;
      final currentRelated = nativeFranchise
          ? current.related
          : (state.related.asData?.value ?? current.related);
      final currentRecommendations =
          state.recommendations.asData?.value ?? current.recommendations;
      final currentNextAiring = current.nextAiring;

      final rendered = completeDetails.copyWith(
        episodes: currentEpisodes,
        cast: independent ? currentCast : (withProvider.cast ?? currentCast),
        trailers: independent
            ? currentTrailers
            : (withProvider.trailers ?? currentTrailers),
        related: independent
            ? currentRelated
            : (withProvider.related ?? currentRelated),
        recommendations: independent
            ? currentRecommendations
            : (withProvider.recommendations ?? currentRecommendations),
        nextAiring: independent
            ? currentNextAiring
            : (withProvider.nextAiring ?? currentNextAiring),
      );

      if (currentEpisodes == null || currentEpisodes.isEmpty) {
        _processEpisodes(null, rendered, isInitial: true);
      }

      state = state.copyWith(
        details: AsyncData(rendered),
        basicDetailsResolved: true,
        detailsRefreshFailed: false,
        item: rendered,
        cast: independent ? null : AsyncData(rendered.cast ?? const <Actor>[]),
        trailers: independent
            ? null
            : AsyncData(rendered.trailers ?? const <Trailer>[]),
        related: independent
            ? null
            : AsyncData(rendered.related ?? const <MultimediaItem>[]),
        recommendations: independent
            ? null
            : AsyncData(rendered.recommendations ?? const <MultimediaItem>[]),
      );

      final inlineEpisodes = fetchedItem.episodes ?? const <Episode>[];
      final hasInlineEpisodesForSingleFetchProvider =
          !provider.supportsIndependentDetailSections &&
          inlineEpisodes.isNotEmpty;
      if ((_episodesRequested || hasInlineEpisodesForSingleFetchProvider) &&
          inlineEpisodes.isNotEmpty &&
          (state.episodes.asData?.value.isEmpty ?? true)) {
        if (hasInlineEpisodesForSingleFetchProvider) {
          _episodesFetched = true;
        }
        _applyEpisodes(
          provider,
          initialItem.url,
          rendered,
          inlineEpisodes,
          generation,
        );
      }
    } catch (error, stackTrace) {
      if (!ref.mounted || generation != _loadGeneration) return;
      // A pull-to-refresh failure is not a replacement for the details the
      // user can already read. Keep the snapshot and offer a retry in place.
      if (state.details.hasValue && state.basicDetailsResolved) {
        state = state.copyWith(detailsRefreshFailed: true);
        return;
      }
      state = state.copyWith(
        details: AsyncError<MultimediaItem?>(error, stackTrace),
        basicDetailsResolved: true,
        cast: provider.supportsIndependentDetailSections
            ? null
            : AsyncError<List<Actor>>(error, stackTrace),
        trailers: provider.supportsIndependentDetailSections
            ? null
            : AsyncError<List<Trailer>>(error, stackTrace),
        related: provider.supportsIndependentDetailSections
            ? null
            : AsyncError<List<MultimediaItem>>(error, stackTrace),
        recommendations: provider.supportsIndependentDetailSections
            ? null
            : AsyncError<List<MultimediaItem>>(error, stackTrace),
      );
    }
  }

  void _applyEpisodes(
    AnimeWitcherProvider provider,
    String url,
    MultimediaItem contextItem,
    List<Episode> fetchedEpisodes,
    int generation,
  ) {
    if (!ref.mounted || generation != _loadGeneration) return;
    final current = state.item ?? contextItem;
    final sorted =
        _processEpisodes(fetchedEpisodes, current, isInitial: true) ??
        const <Episode>[];
    final merged = mergeDetailsItem(
      fallback: contextItem,
      incoming: current,
      episodes: sorted,
    );
    state = state.copyWith(
      details: state.details.hasValue ? AsyncData(merged) : null,
      episodes: AsyncData(sorted),
      episodeCatalogDeferred: false,
      item: merged,
    );
    unawaited(
      reconcileEpisodeWatchFor(
        ref.read(episodeWatchRepositoryProvider),
        current,
        sorted,
      ).catchError((Object error) {
        if (kDebugMode) {
          debugPrint('[DetailsController] Watched-state sync deferred: $error');
        }
      }),
    );
    unawaited(
      _loadEpisodeMetadataInBackground(provider, url, merged, generation),
    );
    unawaited(_enrichEpisodesWithAniZip(merged, generation));
  }

  Future<void> _loadEpisodesInBackground(
    AnimeWitcherProvider provider,
    String url,
    MultimediaItem contextItem,
    int generation,
  ) async {
    try {
      final fetchedEpisodes = await provider.getEpisodes(url);
      if (!ref.mounted || generation != _loadGeneration) return;
      _episodesFetched = true;
      _applyEpisodes(provider, url, contextItem, fetchedEpisodes, generation);
    } catch (error, stackTrace) {
      if (!ref.mounted || generation != _loadGeneration) return;
      if (state.episodes.asData?.value.isNotEmpty == true) return;
      state = state.copyWith(
        episodes: AsyncError<List<Episode>>(error, stackTrace),
        seasonMap: const {},
        selectedEpisodeKeys: const <String>{},
      );
    } finally {
      if (generation == _loadGeneration) {
        _episodesLoadFuture = null;
      }
    }
  }

  Future<void> loadCastIfNeeded() async {
    if (_castLoadStarted || state.cast.hasValue) return;
    final provider = _lastEpisodesProvider;
    final url = _lastEpisodesUrl;
    final currentItem = state.item;
    if (provider == null ||
        url == null ||
        currentItem == null ||
        !provider.supportsIndependentDetailSections) {
      return;
    }
    _castLoadStarted = true;
    state = state.copyWith(cast: const AsyncLoading());
    await _loadCastInBackground(provider, url, currentItem, _loadGeneration);
  }

  Future<void> loadRelatedIfNeeded() async {
    if (_relatedLoadStarted || state.related.hasValue) return;
    final provider = _lastEpisodesProvider;
    final url = _lastEpisodesUrl;
    final currentItem = state.item;
    if (provider == null ||
        url == null ||
        currentItem == null ||
        !provider.supportsIndependentDetailSections) {
      return;
    }
    _relatedLoadStarted = true;
    state = state.copyWith(
      related: const AsyncLoading(),
      relatedHasMore: false,
    );
    await _loadRelatedInBackground(provider, url, currentItem, _loadGeneration);
  }

  Future<void> loadRecommendationsIfNeeded() async {
    if (_recommendationsLoadStarted || state.recommendations.hasValue) return;
    final provider = _lastEpisodesProvider;
    final url = _lastEpisodesUrl;
    final currentItem = state.item;
    if (provider == null ||
        url == null ||
        currentItem == null ||
        !provider.supportsIndependentDetailSections) {
      return;
    }
    _recommendationsLoadStarted = true;
    state = state.copyWith(
      recommendations: const AsyncLoading(),
      similarHasMore: false,
    );
    await _loadRecommendationsInBackground(
      provider,
      url,
      currentItem,
      _loadGeneration,
    );
  }

  bool? _nativeCatalogFilter(AnimeWitcherProvider provider) =>
      provider is AnimeWitcherNativeProvider
      ? provider.hidesEcchiInDiscovery
      : null;

  bool _isCurrentCatalogLoad(int generation, int filterGeneration) =>
      ref.mounted &&
      generation == _loadGeneration &&
      filterGeneration == _catalogFilterGeneration;

  Future<void> _reloadFilteredCatalogLists() async {
    final provider = _lastEpisodesProvider;
    final url = _lastEpisodesUrl;
    final currentItem = state.item;
    if (provider == null ||
        url == null ||
        currentItem == null ||
        !provider.supportsIndependentDetailSections) {
      return;
    }
    final filter = _nativeCatalogFilter(provider);
    final reloadRelated = _relatedLoadStarted || state.related.hasValue;
    final reloadRecommendations =
        _recommendationsLoadStarted || state.recommendations.hasValue;
    if (filter != null) {
      // These native lists resolve from the public catalogue. Routine account
      // sync (watch history, library, profile restoration) does not change them.
      if (filter == _hidesEcchiAtLoad) return;
      _hidesEcchiAtLoad = filter;
      ++_catalogFilterGeneration;
      // Do not leave the less restrictive results on screen during the fetch.
      if (filter && (reloadRelated || reloadRecommendations)) {
        state = state.copyWith(
          related: reloadRelated ? const AsyncLoading() : null,
          relatedHasMore: reloadRelated ? false : null,
          recommendations: reloadRecommendations ? const AsyncLoading() : null,
          similarHasMore: reloadRecommendations ? false : null,
        );
      }
    }

    final generation = _loadGeneration;
    await Future.wait(<Future<void>>[
      if (reloadRelated)
        _loadRelatedInBackground(provider, url, currentItem, generation),
      if (reloadRecommendations)
        _loadRecommendationsInBackground(
          provider,
          url,
          currentItem,
          generation,
        ),
    ]);
  }

  Future<void> _loadCastInBackground(
    AnimeWitcherProvider provider,
    String url,
    MultimediaItem contextItem,
    int generation,
  ) async {
    try {
      final value = await provider.getCast(url);
      if (!ref.mounted || generation != _loadGeneration) return;
      final updated = (state.item ?? contextItem).copyWith(cast: value);
      state = state.copyWith(
        cast: AsyncData(value),
        details: state.details.hasValue ? AsyncData(updated) : null,
        item: updated,
      );
    } catch (error, stackTrace) {
      if (!ref.mounted || generation != _loadGeneration) return;
      _castLoadStarted = false;
      if (state.cast.hasValue) return;
      state = state.copyWith(cast: AsyncError<List<Actor>>(error, stackTrace));
    }
  }

  Future<void> _loadTrailersInBackground(
    AnimeWitcherProvider provider,
    String url,
    MultimediaItem contextItem,
    int generation,
  ) async {
    try {
      final value = await provider.getTrailers(url);
      if (!ref.mounted || generation != _loadGeneration) return;
      final current = state.item ?? contextItem;
      final updated = current.copyWith(trailers: value);
      state = state.copyWith(
        trailers: AsyncData(value),
        beforeEmptySections:
            value.isEmpty && (current.trailers?.isEmpty ?? true)
            ? state._emptySectionSource
            : null,
        details: state.details.hasValue ? AsyncData(updated) : null,
        item: updated,
      );
    } catch (error, stackTrace) {
      if (!ref.mounted || generation != _loadGeneration) return;
      if (state.trailers.hasValue) return;
      state = state.copyWith(
        trailers: AsyncError<List<Trailer>>(error, stackTrace),
      );
    }
  }

  Future<void> _loadRelatedInBackground(
    AnimeWitcherProvider provider,
    String url,
    MultimediaItem contextItem,
    int generation,
  ) async {
    final filterGeneration = _catalogFilterGeneration;
    try {
      bool isCurrent() => _isCurrentCatalogLoad(generation, filterGeneration);
      if (provider is AnimeWitcherNativeProvider &&
          provider.packageName == animeWitcherNativeProviderId) {
        final native = await provider.getNativeFranchiseWorks(url);
        if (!isCurrent()) return;
        final works =
            native ??
            await resolveAniListFranchiseWorks(
              catalog: provider,
              current: state.item ?? contextItem,
              aniList: ref.read(aniListFranchiseServiceProvider),
              isCurrent: isCurrent,
            );
        if (!isCurrent()) return;
        // Keep a full ordered display snapshot outside the playback item.
        // The More page reuses it without a second network request.
        state = state.copyWith(
          related: AsyncData(works.length > 1 ? works : const []),
          relatedHasMore: works.length > animeWitcherExtraTabPreviewSlots,
        );
        return;
      }
      final page = await provider.getRelatedPage(url, includeAll: true);
      if (!isCurrent()) return;
      final value = page.items;
      final updated = (state.item ?? contextItem).copyWith(related: value);
      state = state.copyWith(
        related: AsyncData(value),
        relatedHasMore: page.hasMore,
        details: state.details.hasValue ? AsyncData(updated) : null,
        item: updated,
      );
    } catch (error, stackTrace) {
      if (!_isCurrentCatalogLoad(generation, filterGeneration)) return;
      _relatedLoadStarted = false;
      if (state.related.hasValue) return;
      state = state.copyWith(
        related: AsyncError<List<MultimediaItem>>(error, stackTrace),
        relatedHasMore: false,
      );
    }
  }

  Future<void> _loadNextAiringInBackground(
    AnimeWitcherProvider provider,
    String url,
    MultimediaItem contextItem,
    int generation,
  ) async {
    try {
      final value = await awaitWithTimeout(provider.getNextAiring(url));
      if (!ref.mounted || generation != _loadGeneration || value == null) {
        return;
      }
      if (value.unixTime <= 0) {
        return;
      }

      final current = state.item ?? contextItem;
      if (current.url != contextItem.url) return;
      final updated = current.copyWith(nextAiring: value);
      state = state.copyWith(
        details: state.details.hasValue ? AsyncData(updated) : null,
        item: updated,
      );
    } catch (error) {
      if (kDebugMode) {
        debugPrint('Next-airing loading failed: $error');
      }
    } finally {
      if (ref.mounted && generation == _loadGeneration) {
        state = state.copyWith(nextAiringResolved: true);
      }
    }
  }

  Future<void> _loadRecommendationsInBackground(
    AnimeWitcherProvider provider,
    String url,
    MultimediaItem contextItem,
    int generation,
  ) async {
    final filterGeneration = _catalogFilterGeneration;
    try {
      final page = await provider.getRecommendationsPage(url);
      if (!_isCurrentCatalogLoad(generation, filterGeneration)) return;
      final value = page.items;
      final current = state.item ?? contextItem;
      final updated = current.copyWith(recommendations: value);
      state = state.copyWith(
        recommendations: AsyncData(value),
        beforeEmptySections:
            value.isEmpty && (current.recommendations?.isEmpty ?? true)
            ? state._emptySectionSource
            : null,
        similarHasMore: page.hasMore,
        details: state.details.hasValue ? AsyncData(updated) : null,
        item: updated,
      );
    } catch (error, stackTrace) {
      if (!_isCurrentCatalogLoad(generation, filterGeneration)) return;
      _recommendationsLoadStarted = false;
      if (state.recommendations.hasValue) return;
      state = state.copyWith(
        recommendations: AsyncError<List<MultimediaItem>>(error, stackTrace),
        similarHasMore: false,
      );
    }
  }

  Future<void> _enrichEpisodesWithAniZip(
    MultimediaItem contextItem,
    int generation,
  ) async {
    // The episode-images setting owns every AniZip artwork path, including this
    // one; without the check the stills came back even with the switch off.
    if (!ref.read(animeDataSourceSettingsProvider).episodeImagesFromAniZip) {
      return;
    }
    try {
      final currentEpisodes =
          state.episodes.asData?.value ??
          state.item?.episodes ??
          contextItem.episodes ??
          const <Episode>[];
      if (currentEpisodes.isEmpty) return;

      final enriched = await AniZipService().enrichEpisodes(
        contextItem,
        currentEpisodes,
      );
      if (enriched == null || enriched.isEmpty) return;
      if (!ref.mounted || generation != _loadGeneration) return;

      final currentItem = state.item;
      if (currentItem == null || currentItem.url != contextItem.url) return;

      // AniZip returns the input list when artwork and season are unchanged.
      // Keep late no-ops from rebuilding Details or replacing newer artwork.
      if (!identical(enriched, currentEpisodes)) {
        final latestEpisodes =
            state.episodes.asData?.value ??
            currentItem.episodes ??
            currentEpisodes;
        final artwork = identical(latestEpisodes, currentEpisodes)
            ? enriched
            : retainLatestAniZipEpisodeTitles(enriched, latestEpisodes);
        final merged = currentItem.copyWith(episodes: artwork);
        state = state.copyWith(
          details: state.details.hasValue ? AsyncData(merged) : null,
          episodes: AsyncData(artwork),
          item: merged,
        );
        _processEpisodes(artwork, merged, isInitial: false);
      }

      unawaited(
        reconcileEpisodeWatchFor(
          ref.read(episodeWatchRepositoryProvider),
          contextItem,
          enriched,
        ).catchError((Object error) {
          if (kDebugMode) {
            debugPrint(
              '[DetailsController] AniZip watch sync deferred: $error',
            );
          }
        }),
      );
    } catch (error) {
      if (kDebugMode)
        debugPrint('[DetailsController] AniZip enrichment skipped: $error');
    }
  }

  Future<void> _loadEpisodeMetadataInBackground(
    AnimeWitcherProvider provider,
    String url,
    MultimediaItem contextItem,
    int generation,
  ) async {
    try {
      final metadata = await provider.getEpisodeMetadata(url);
      if (!ref.mounted || generation != _loadGeneration || metadata.isEmpty) {
        return;
      }

      final currentItem = state.item;
      if (currentItem == null || currentItem.url != contextItem.url) return;

      final currentEpisodes =
          state.episodes.asData?.value ??
          currentItem.episodes ??
          const <Episode>[];
      if (currentEpisodes.isEmpty) return;

      final enriched = mergeDetailsEpisodeArtwork(currentEpisodes, metadata);
      if (enriched == null || !ref.mounted) return;

      final canPreserveSelectedSeason = enriched.any(
        (episode) => episode.season == state.selectedSeason,
      );
      final processed =
          _processEpisodes(
            enriched,
            currentItem,
            isInitial: !canPreserveSelectedSeason,
          ) ??
          enriched;
      final updatedItem = mergeDetailsItem(
        fallback: contextItem,
        incoming: currentItem,
        episodes: processed,
      );
      state = state.copyWith(
        details: state.details.hasValue ? AsyncData(updatedItem) : null,
        episodes: AsyncData(processed),
        item: updatedItem,
      );
    } catch (error) {
      if (kDebugMode) {
        debugPrint('Episode metadata enrichment failed: $error');
      }
    }
  }

  Future<void> loadLinkedEpisode(String url) async {
    _linkedEpisodeUrl = url;
    await loadEpisodesOnDemand();
    if (!ref.mounted) return;
    final episodes = state.episodes.value;
    if (episodes == null) return;
    final target = _linkedEpisodeFor(episodes, url);
    if (target != null && !identical(target, state.targetEpisode)) {
      state = state.copyWith(targetEpisode: target);
    }
  }

  Episode? _linkedEpisodeFor(List<Episode> rows, String url) {
    // When playback is looking at the same strictly ordered published
    // snapshot, both paths mean "the first row with this exact URL".
    final canReuse = identical(rows, _canonicalPlaybackRows);
    final previous = _linkedPlayback;
    if (canReuse && previous != null && previous.url == url) {
      return previous.episode;
    }
    final target = rows.firstWhereOrNull((episode) => episode.url == url);
    if (canReuse && _linkedEpisodeUrl == url) {
      _linkedPlayback = (url: url, episode: target);
    }
    return target;
  }

  Future<void> loadEpisodesOnDemand({bool forceReload = false}) async {
    _episodesRequested = true;
    if (_episodesLoadFuture != null) {
      if (state.episodes.isLoading) await _episodesLoadFuture;
      return;
    }
    // Never refetch a list that already came back. Re-running the fetch
    // republished the provider's pre-AniZip episodes, which made the cards
    // flash the anime banner before the episode stills came back.
    if (!forceReload && _episodesFetched) return;

    final provider = _lastEpisodesProvider;
    final url = _lastEpisodesUrl;
    final currentItem = state.item;
    if (provider == null || url == null || currentItem == null) return;

    final keepExistingEpisodes =
        forceReload && (state.episodes.asData?.value.isNotEmpty ?? false);
    if (!keepExistingEpisodes) {
      state = state.copyWith(
        episodes: const AsyncLoading(),
        episodeCatalogDeferred: false,
      );
    }
    final generation = _loadGeneration;
    _episodesLoadFuture = _loadEpisodesInBackground(
      provider,
      url,
      currentItem,
      generation,
    );
    await _episodesLoadFuture;
  }

  Future<void> retryEpisodes() {
    _lastEpisodesProvider?.prepareForNetworkRetry();
    return loadEpisodesOnDemand(forceReload: true);
  }

  Episode _choosePlaybackTarget(
    List<Episode> orderedEpisodes,
    MultimediaItem item,
  ) {
    final repository = ref.read(episodeWatchRepositoryProvider);
    var linkedUrl = _linkedEpisodeUrl;
    if (linkedUrl != null &&
        identical(orderedEpisodes, _canonicalPlaybackRows)) {
      final found = _linkedEpisodeFor(orderedEpisodes, linkedUrl);
      if (found != null) return found;
      // The deep link is absent from this stable snapshot, but the normal
      // watched-state choice must still be recalculated on each revision.
      linkedUrl = null;
    }
    return detailsPlaybackTarget(
      orderedEpisodes,
      linkedUrl: linkedUrl,
      isWatched: (episode) => episodeIsWatchedFor(repository, item, episode),
    );
  }

  void _refreshPlaybackTarget() {
    final details = state.details.asData?.value;
    if (details == null) return;
    final episodes = state.episodes.asData?.value ?? details.episodes;
    final normalized = state.seasonMap[1];
    if (state.isMovie ||
        details.contentType == MultimediaContentType.movie ||
        details.contentType == MultimediaContentType.livestream ||
        normalized == null ||
        normalized.isEmpty ||
        !identical(episodes, _lastPlaybackInput)) {
      _processEpisodes(episodes, details);
      return;
    }

    // A watch/history tick doesn't replace the catalog. Keep the published
    // normalized rows and recompute only the history-dependent next target.
    final target = _choosePlaybackTarget(
      identical(normalized, _canonicalPlaybackRows)
          ? normalized
          : detailsPlaybackOrder(normalized),
      details,
    );
    if (!identical(target, state.targetEpisode) || state.selectedSeason != 1) {
      state = state.copyWith(targetEpisode: target, selectedSeason: 1);
    }
  }

  List<Episode>? _processEpisodes(
    List<Episode>? episodes,
    MultimediaItem contextItem, {
    bool isInitial = false,
  }) {
    _completeSelection = null;
    _linkedPlayback = null;
    if (episodes == null || episodes.isEmpty) {
      _lastPlaybackInput = null;
      _canonicalPlaybackRows = null;
      state = state.copyWith(
        isMovie:
            contextItem.contentType == MultimediaContentType.movie ||
            contextItem.contentType == MultimediaContentType.livestream,
        seasonMap: {},
      );
      return episodes;
    }

    final isMovie =
        contextItem.contentType == MultimediaContentType.movie ||
        contextItem.contentType == MultimediaContentType.livestream;

    // Episode count must not decide the page layout. A one-episode anime/OVA/
    // special is still episodic content and should keep the same Details /
    // Episodes UI as every other anime. Reclassifying it as a movie only after
    // the episodes request finishes caused the mobile page to visibly switch
    // layouts for a fraction of a second while loading.

    if (isMovie) {
      _lastPlaybackInput = null;
      _canonicalPlaybackRows = null;
      state = state.copyWith(
        isMovie: true,
        seasonMap: {1: episodes},
        selectedSeason: 1,
        selectedDubStatus: DubStatus.none,
      );
      return episodes;
    }

    // AnimeWitcher intentionally models every anime as a single season. Some
    // upstream sources (and AniZip) expose real-world season numbers, but
    // those numbers are not compatible with the episode catalog we receive.
    // Normalize at the controller boundary so display, playback, downloads,
    // watch history, and selection all use the same Season 1 identity.
    final normalizedEpisodes = episodes
        .map((episode) {
          if (episode.season == 1) return episode;
          return episode.copyWith(season: 1);
        })
        .toList(growable: false);

    // Publish the detached normalized snapshot to both readers. Retaining
    // the raw input after a canonical load would keep a second list of the
    // same episode references alive for the lifetime of Details.
    final Map<int, List<Episode>> seasonMap = {1: normalizedEpisodes};
    final result = normalizedEpisodes;
    // Some enrichment paths publish their input before processing; the
    // regular load publishes the returned snapshot instead.
    final orderedEpisodes = detailsPlaybackOrder(normalizedEpisodes);
    _lastPlaybackInput = identical(episodes, state.episodes.asData?.value)
        ? episodes
        : result;
    // The strictly ordered fast path returns the published rows themselves.
    // Avoid revalidating their order without retaining another sorted list.
    _canonicalPlaybackRows = identical(orderedEpisodes, normalizedEpisodes)
        ? normalizedEpisodes
        : null;
    final targetEpisode = _choosePlaybackTarget(orderedEpisodes, contextItem);

    final selectedDubStatus = isInitial
        ? detailsInitialDubStatus(normalizedEpisodes)
        : state.selectedDubStatus;

    state = state.copyWith(
      isMovie: false,
      seasonMap: seasonMap,
      selectedSeason: 1,
      targetEpisode: targetEpisode,
      selectedDubStatus: selectedDubStatus,
    );
    return result;
  }

  Future<bool> _canPlayDownloadedWithoutCatalog({
    required MultimediaItem details,
    Episode? specificEpisode,
    String? overrideUrl,
  }) async {
    if (overrideUrl != null && AppUtils.isLocalFile(overrideUrl)) {
      return true;
    }
    final episode = specificEpisode ?? state.targetEpisode;
    final file = await ref
        .read(downloadedFilesProvider.notifier)
        .resolveFile(details, episode: episode);
    return file != null;
  }

  Future<void> handlePlayPress(
    BuildContext context,
    MultimediaItem details, {
    Episode? specificEpisode,
    String? overrideUrl,
  }) async {
    if (specificEpisode != null && overrideUrl == null) {
      // A known episode can resolve its saved file before optional catalog IO.
      await ref
          .read(playbackLauncherProvider)
          .play(
            context,
            specificEpisode.url,
            baseItem: state.details.asData?.value ?? details,
            episode: specificEpisode,
          );
      return;
    }
    final playLocalWithoutCatalog = await _canPlayDownloadedWithoutCatalog(
      details: details,
      specificEpisode: specificEpisode,
      overrideUrl: overrideUrl,
    );
    if (!ref.mounted) return;

    // Downloaded files are already playable. Do not wait for the episode
    // catalog (or next-airing) round trip while the device is offline.
    if (!playLocalWithoutCatalog) {
      if (!_episodesRequested) {
        await loadEpisodesOnDemand();
        if (!ref.mounted) return;
      } else if (state.episodes.isLoading && _episodesLoadFuture != null) {
        await _episodesLoadFuture;
        if (!ref.mounted) return;
      }
    }

    details = state.details.asData?.value ?? details;

    if (overrideUrl != null) {
      await ref
          .read(playbackLauncherProvider)
          .play(context, overrideUrl, baseItem: details);
      return;
    }

    if (state.isMovie) {
      await ref
          .read(playbackLauncherProvider)
          .play(context, details.episodes!.first.url, baseItem: details);
      return;
    }

    if (state.targetEpisode != null) {
      await ref
          .read(playbackLauncherProvider)
          .play(context, state.targetEpisode!.url, baseItem: details);
      return;
    }

    final firstSeason = state.seasonMap.keys.toList()..sort();
    if (firstSeason.isNotEmpty) {
      final ep = state.seasonMap[firstSeason.first]?.first;
      if (ep != null) {
        await ref
            .read(playbackLauncherProvider)
            .play(context, ep.url, baseItem: details);
      }
    }
  }
}
