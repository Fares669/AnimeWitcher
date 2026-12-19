import 'dart:async';

import 'package:flutter/material.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/domain/stream_source_preferences.dart';
import '../../../core/providers/device_info_provider.dart';
import '../../../core/router/app_router.dart';
import '../../../core/services/external_player_service.dart';
import '../../../core/extensions/item_provider_resolution.dart';
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/provider_stream_exception.dart';
import '../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../core/extensions/providers/witanime_provider.dart';
import '../../player/presentation/episode_navigation.dart';
import '../../settings/presentation/player_settings_provider.dart';
import '../../settings/presentation/general_settings_provider.dart';

import 'package:collection/collection.dart';

import 'details_controller.dart';
import 'source_picker.dart';
import 'downloaded_file_provider.dart';
import '../../../shared/widgets/loading_dialog.dart';
import '../../../core/utils/app_utils.dart';
import '../../../core/utils/episode_label.dart';
import '../../../core/utils/localized_text.dart';
import '../../../core/utils/resume_episode.dart';

import 'package:animewitcher/l10n/generated/app_localizations.dart';

import '../../../core/services/notification_service.dart';
import '../../library/presentation/history_provider.dart';
import '../../library/presentation/download_playback_catalog.dart';
import '../../library/presentation/downloads_provider.dart';

part 'playback_launcher.g.dart';

@Riverpod(keepAlive: true)
PlaybackLauncher playbackLauncher(Ref ref) {
  return PlaybackLauncher(ref);
}

class _PlaybackLaunch {
  _PlaybackLaunch(this.context, this.origin, {this.canContinue});

  final BuildContext context;
  final Object origin;
  final bool Function()? canContinue;

  bool get ownsIntent => canContinue?.call() ?? true;

  bool get isCurrent =>
      context.mounted &&
      (origin is! ModalRoute || (origin as ModalRoute).isCurrent) &&
      ownsIntent;

  Future<T> wait<T>(Future<T> Function() action) =>
      action().timeout(const Duration(seconds: 10));

  Future<void> push(PlayerRoute route) async {
    if (!isCurrent) {
      return;
    }
    await route.push<void>(context);
  }
}

class PlaybackLauncher {
  final Ref _ref;
  static final _pendingOrigins = Expando<_PlaybackLaunch>();
  // The drawer, Next and Previous on one player route share the most recent
  // source choice. File lookups may finish after another click or route pop.
  final _inPlayerSourceIntents = Expando<Object>();

  PlaybackLauncher(this._ref);

  Future<void> _guardLaunch(
    BuildContext context,
    Future<void> Function(_PlaybackLaunch launch) action, {
    bool Function()? canContinue,
  }) async {
    if (!context.mounted) return;
    final origin =
        ModalRoute.of(context) ?? Navigator.of(context, rootNavigator: true);
    final launch = _PlaybackLaunch(context, origin, canContinue: canContinue);
    if (!launch.isCurrent || _pendingOrigins[origin]?.ownsIntent == true) {
      return;
    }
    // Cards on a page share one slot. A departed pane must not hold that
    // slot while its local file lookup is still outstanding.
    _pendingOrigins[origin] = launch;
    try {
      await action(launch);
    } on TimeoutException {
      if (launch.isCurrent) {
        _ref
            .read(notificationServiceProvider)
            .showError(
              appText(
                context,
                english: 'Could not start playback. Try again.',
                arabic: 'تعذر بدء التشغيل الآن. حاول مرة أخرى.',
              ),
            );
      }
    } finally {
      if (identical(_pendingOrigins[origin], launch)) {
        _pendingOrigins[origin] = null;
      }
    }
  }

  Episode? _canonicalEpisode(
    MultimediaItem item,
    Episode? episode,
    String progressUrl,
  ) {
    final episodes = item.episodes;
    if (episodes == null || episodes.isEmpty) return episode;

    final exact = episodes.firstWhereOrNull(
      (value) => samePlaybackEpisode(value, episode),
    );
    return exact ??
        matchResumeEpisode(
          episodes,
          resumeEpisodeUrl: progressUrl,
          resumeEpisodeNumber: episode?.episode,
          resumeSeason: episode?.season,
        ) ??
        episode;
  }

  Future<StreamResult?> _chooseSource(
    BuildContext context,
    AnimeWitcherProvider provider,
    String episodeDataUrl, {
    Episode? episode,
    Future<List<StreamResult>> Function()? loadSources,
  }) async {
    if (!context.mounted) return null;
    // Each chooser owns a fresh request; a dismissed picker's result cannot
    // replace the next picker's list.
    final future = loadSources != null
        ? loadSources()
        : provider.loadStreamSources(episodeDataUrl);
    final preferences = _ref.read(generalSettingsProvider);
    if (preferences.autoSelectStreamSource) {
      var canceled = false;
      var dialogDismissed = false;
      unawaited(
        LoadingDialog.show(
          context,
          message: AppLocalizations.of(context)!.loading,
          onCancel: () {
            canceled = true;
            dialogDismissed = true;
          },
        ),
      );

      void dismissLoading() {
        if (dialogDismissed || !context.mounted) return;
        Navigator.of(context, rootNavigator: true).pop();
        dialogDismissed = true;
      }

      try {
        final sources = await future;
        if (canceled || !context.mounted) return null;
        final selected = await resolvePreferredStreamSource(
          sources,
          qualityPriority: preferences.streamQualityPriority,
          serverPriority: preferences.streamServerPriority,
          resolveCandidate: (candidate) async {
            if (canceled || !context.mounted) return const [];
            return provider.loadStreams(candidate.url);
          },
          tryNextOnError: (error) =>
              error is! ProviderRateLimitException || error.canTryNextSource,
        );
        if (canceled || !context.mounted) return null;
        dismissLoading();
        if (selected == null) {
          _ref
              .read(notificationServiceProvider)
              .showError(
                appText(
                  context,
                  english: 'No playback sources found.',
                  arabic: 'لم يتم العثور على مصادر تشغيل.',
                ),
              );
        }
        return selected;
      } catch (error) {
        dismissLoading();
        if (context.mounted && !canceled) {
          _ref
              .read(notificationServiceProvider)
              .showError(
                AppLocalizations.of(context)!
                    .usingInternalPlayerError(error.toString()),
              );
        }
        return null;
      }
    }
    return showStreamSourcePicker(
      context,
      const <StreamResult>[],
      sourcesFuture: future,
      forDownload: false,
      episodeLabel: episodePickerTitle(episode, context: context),
    );
  }

  /// Builds a catalog episode from continue-watching storage so the picker
  /// title and playback progress use the known anime + episode without
  /// waiting on the details page.
  Episode episodeFromContinueWatching(HistoryItem history) {
    return Episode(
      name: history.episodeTitle ?? '',
      url: history.lastEpisodeUrl?.trim() ?? '',
      isResumeHint: true,
      season: history.season ?? 0,
      episode: history.episode ?? 0,
      posterUrl: history.episodePosterUrl,
      serverName: history.episodeServerName ?? '',
      serverNumber: history.episodeServerNumber,
    );
  }

  /// Opens Continue Watching directly on Home. A completed download is looked
  /// up by the canonical episode tracking URL first, so it bypasses the server
  /// picker and fills the offline episode list from the Downloads catalogue.
  /// Online entries still use normal source selection and need the live card.
  /// An owning shelf can outlive a recycled card for a verified local file.
  Future<void> playFromContinueWatching(
    BuildContext context,
    HistoryItem history, {
    BuildContext? ownerContext,
    bool Function()? canContinue,
  }) {
    var needsCard = history.lastEpisodeUrl?.trim().isNotEmpty != true;
    return _guardLaunch(
      ownerContext ?? context,
      (launch) => _playFromContinueWatching(
        context,
        history,
        launch,
        onArchiveMiss: () => needsCard = true,
      ),
      canContinue: ownerContext == null
          ? canContinue
          : () =>
                (canContinue?.call() ?? true) && (!needsCard || context.mounted),
    );
  }

  Future<void> _playFromContinueWatching(
    BuildContext context,
    HistoryItem history,
    _PlaybackLaunch launch, {
    required VoidCallback onArchiveMiss,
  }) async {
    final item = history.item;
    final savedUrl = history.lastEpisodeUrl?.trim() ?? '';
    final hint = episodeFromContinueWatching(history);
    final hintEpisode =
        resolvePlaybackHint(item.episodes ?? const [], hint) ?? hint;

    if (savedUrl.isNotEmpty) {
      final localFile = await launch.wait(
        () => _ref
            .read(downloadedFilesProvider.notifier)
            .resolveFileForTrackingUrl(
              savedUrl,
              item: item,
              episode: hintEpisode,
            ),
      );
      if (localFile == null) onArchiveMiss();
      if (!launch.isCurrent) return;

      await _play(
        localFile == null ? context : launch.context,
        localFile?.path ?? savedUrl,
        baseItem: item,
        episode: hintEpisode,
        launch: launch,
        includeDownloadedEpisodes: true,
        missedResumeDownloadKey: localFile == null ? savedUrl : null,
      );
      return;
    }

    final provider = _ref.read(itemSourceProvider(item.provider));
    if (provider == null) {
      _ref
          .read(notificationServiceProvider)
          .showError(
            appText(
              context,
              english: 'Playback provider not found.',
              arabic: 'لم يتم العثور على مزود التشغيل.',
            ),
          );
      return;
    }

    Episode? resolvedEpisode =
        hintEpisode.episode > 0 || (hintEpisode.serverName.trim().isNotEmpty)
        ? hintEpisode
        : null;
    if (provider is! AnimeWitcherNativeProvider) {
      final episodes = await launch.wait(() => provider.getEpisodes(item.url));
      if (!context.mounted || !launch.isCurrent) return;
      final episode =
          matchResumeEpisode(
            episodes,
            resumeEpisodeNumber: history.episode,
            resumeSeason: history.season,
          ) ??
          ((history.episode ?? 0) <= 0 ? episodes.firstOrNull : null);
      if (episode == null) {
        _ref
            .read(notificationServiceProvider)
            .showError(
              appText(
                context,
                english: 'The saved episode could not be found.',
                arabic: 'لم يتم العثور على الحلقة المحفوظة.',
              ),
            );
        return;
      }
      await _play(
        context,
        episode.url,
        baseItem: item,
        episode: episode,
        launch: launch,
        includeDownloadedEpisodes: true,
      );
      return;
    }
    var resolvedUrl = '';
    var resolvedEpisodes = const <Episode>[];
    final selected = await _chooseSource(
      context,
      provider,
      item.url,
      episode: hintEpisode,
      loadSources: () async {
        resolvedEpisodes = await provider.getEpisodes(item.url);
        resolvedEpisode = matchResumeEpisode(
          resolvedEpisodes,
          resumeEpisodeUrl: history.lastEpisodeUrl,
          resumeEpisodeNumber: history.episode,
          resumeSeason: history.season,
        );
        if (resolvedEpisode == null &&
            resolvedEpisodes.isNotEmpty &&
            (history.episode == null || history.episode! <= 0)) {
          resolvedEpisode = resolvedEpisodes.first;
        }
        resolvedUrl = resolvedEpisode?.url.trim() ?? '';
        if (resolvedUrl.isEmpty) return const <StreamResult>[];
        return provider.loadStreamSources(resolvedUrl);
      },
    );
    if (selected == null || !context.mounted) return;
    if (resolvedUrl.isEmpty) return;

    final detailedItem = resolvedEpisodes.isEmpty
        ? null
        : item.copyWith(
            episodes: resolvedEpisodes,
            provider: item.provider ?? provider.packageName,
          );

    await _play(
      context,
      resolvedUrl,
      baseItem: item,
      detailedItem: detailedItem,
      episode: resolvedEpisode,
      preselectedSource: selected,
      launch: launch,
      includeDownloadedEpisodes: true,
    );
  }

  Future<List<DownloadItem>> _resumeDownloadCatalogue() async {
    try {
      // The first Downloads snapshot is populated from durable local records,
      // not from network recovery. A broken or stalled catalogue should not
      // block a video whose local file is already known to be playable.
      return await _ref
          .read(downloadsProvider.future)
          .timeout(
            const Duration(seconds: 2),
            onTimeout: () => const <DownloadItem>[],
          );
    } catch (_) {
      debugPrint('Unable to load the offline episode catalogue.');
      return const <DownloadItem>[];
    }
  }

  /// Reuses the same source discovery + picker shown before initial playback.
  /// Downloaded episodes bypass the picker because they are already playable.
  Future<StreamResult?> chooseSourceForItem(
    BuildContext context,
    MultimediaItem item,
    String episodeDataUrl, {
    Episode? episode,
  }) async {
    if (!context.mounted) return null;
    final origin =
        ModalRoute.of(context) ?? Navigator.of(context, rootNavigator: true);
    final launch = _PlaybackLaunch(context, origin);
    if (!launch.isCurrent) return null;
    final intent = Object();
    _inPlayerSourceIntents[origin] = intent;
    bool ownsSelection() =>
        launch.isCurrent && identical(_inPlayerSourceIntents[origin], intent);
    final localFile = await _ref
        .read(downloadedFilesProvider.notifier)
        .resolveEpisodeFileForPlayback(item, episode: episode);
    if (!context.mounted || !ownsSelection()) return null;

    if (localFile != null) {
      return SavedEpisodePlaybackSource(AppUtils.normalizeUrl(localFile.path));
    }

    final provider = _ref.read(itemSourceProvider(item.provider));
    if (provider == null) {
      _ref
          .read(notificationServiceProvider)
          .showError(
            appText(
              context,
              english: 'Playback provider not found.',
              arabic: 'لم يتم العثور على مزود التشغيل.',
            ),
          );
      return null;
    }

    final selected = await _chooseSource(
      context,
      provider,
      episodeDataUrl,
      episode: episode,
    );
    return ownsSelection() ? selected : null;
  }

  Future<StreamResult?> _resolveSelectedSource(
    BuildContext context,
    AnimeWitcherProvider provider,
    StreamResult source,
  ) async {
    if (!source.requiresResolution) return source;

    bool isCanceled = false;
    bool dialogDismissed = false;
    unawaited(
      LoadingDialog.show(
        context,
        message: AppLocalizations.of(context)!.resolving,
        onCancel: () {
          isCanceled = true;
          dialogDismissed = true;
        },
      ),
    );
    try {
      final streams = await provider.loadStreams(source.url);
      if (isCanceled || !context.mounted) return null;
      if (!dialogDismissed) {
        Navigator.of(context).pop();
        dialogDismissed = true;
      }
      if (streams.isEmpty) {
        _ref
            .read(notificationServiceProvider)
            .showError(
              appText(
                context,
                english: 'Could not get a playable link from this source.',
                arabic: 'تعذر استخراج رابط صالح من هذا المصدر.',
              ),
            );
        return null;
      }
      return streams.first;
    } catch (e) {
      if (context.mounted && !isCanceled && !dialogDismissed) {
        Navigator.of(context).pop();
      }
      if (context.mounted && !isCanceled) {
        _ref
            .read(notificationServiceProvider)
            .showError(
              AppLocalizations.of(context)!
                  .usingInternalPlayerError(e.toString()),
            );
      }
      return null;
    }
  }

  void _recordEpisodeOpened(MultimediaItem item, Episode? episode) {
    if (episode == null) return;
    _saveEpisodeOpened(item, episode).ignore();
  }

  Future<void> _saveEpisodeOpened(MultimediaItem item, Episode episode) async {
    await _ref
        .read(watchHistoryProvider.notifier)
        .recordOpened(
          item,
          lastEpisodeUrl: episode.url,
          season: episode.season,
          episode: episode.episode,
          episodeTitle: episodeTitleForStorage(
            episode: episode.episode,
            title: episode.name,
            isFinal: episode.isFinal,
            serverName: episode.serverName,
          ),
          episodeServerName: episode.serverName,
          episodeServerNumber: episode.serverNumber,
          episodePosterUrl: episode.posterUrl,
        );
  }

  Future<void> play(
    BuildContext context,
    String url, {
    required MultimediaItem baseItem,
    MultimediaItem? detailedItem,
    Episode? episode,
    StreamResult? preselectedSource,
    Future<String?> Function()? resolveUrl,
    Future<void> Function()? onMissingFile,
  }) => _guardLaunch(
    context,
    (launch) => _resolveAndPlay(
      launch,
      url,
      baseItem: baseItem,
      detailedItem: detailedItem,
      episode: episode,
      preselectedSource: preselectedSource,
      resolveUrl: resolveUrl,
      onMissingFile: onMissingFile,
    ),
  );

  /// Prepares the local catalogue only for the accepted launch, synchronously
  /// while the route owns the slot and before starting the file lookup.
  /// [canContinue] can additionally retire a visit within a retained route.
  Future<void> playDownloaded(
    BuildContext context,
    String url, {
    required MultimediaItem Function() prepareBaseItem,
    required Future<String?> Function() resolveUrl,
    Episode? episode,
    Future<void> Function()? onMissingFile,
    bool Function()? canContinue,
  }) => _guardLaunch(
    context,
    (launch) => _resolveAndPlay(
      launch,
      url,
      baseItem: prepareBaseItem(),
      episode: episode,
      resolveUrl: resolveUrl,
      onMissingFile: onMissingFile,
    ),
    canContinue: canContinue,
  );

  Future<void> _resolveAndPlay(
    _PlaybackLaunch launch,
    String url, {
    required MultimediaItem baseItem,
    MultimediaItem? detailedItem,
    Episode? episode,
    StreamResult? preselectedSource,
    Future<String?> Function()? resolveUrl,
    Future<void> Function()? onMissingFile,
  }) async {
    final context = launch.context;
    final resolvedUrl = resolveUrl == null
        ? url
        : await launch.wait(resolveUrl);
    if (!context.mounted || !launch.isCurrent) return;
    if (resolvedUrl == null) {
      await onMissingFile?.call();
      return;
    }
    await _play(
      context,
      resolvedUrl,
      baseItem: baseItem,
      detailedItem: detailedItem,
      episode: episode,
      preselectedSource: preselectedSource,
      launch: launch,
    );
  }

  Future<void> _play(
    BuildContext context,
    String url, {
    required MultimediaItem baseItem,
    MultimediaItem? detailedItem,
    Episode? episode,
    StreamResult? preselectedSource,
    required _PlaybackLaunch launch,
    bool includeDownloadedEpisodes = false,
    String? missedResumeDownloadKey,
  }) async {
    final item = detailedItem ?? baseItem;
    final isWitanimeItem = item.provider == WitanimeProvider.id;
    final preferredPlayer = isWitanimeItem
        ? null
        : (await launch.wait(() => _ref.read(playerSettingsProvider.future)))
              .preferredPlayer;
    if (!context.mounted || !launch.isCurrent) return;

    final resolvedEpisode =
        episode ?? item.episodes?.firstWhereOrNull((e) => e.url == url);
    final resolvedEpisodeUrl = resolvedEpisode?.url.trim() ?? '';
    final canonicalProgressUrl = resolvedEpisodeUrl.isNotEmpty
        ? resolvedEpisodeUrl
        : url;
    // The resume preflight already checked this unit for this exact work and
    // provider. Reuse its miss only within this launch, never for a new key.
    final repeatsResumeMiss =
        missedResumeDownloadKey != null &&
        identical(item, baseItem) &&
        missedResumeDownloadKey ==
            (resolvedEpisode == null ? item.url.trim() : resolvedEpisodeUrl);
    String? downloadedPath;
    if (!AppUtils.isLocalFile(url) && !repeatsResumeMiss) {
      downloadedPath = (await launch.wait(
        () => _ref
            .read(downloadedFilesProvider.notifier)
            .resolveFile(item, episode: resolvedEpisode),
      ))?.path;
      if (!context.mounted || !launch.isCurrent) return;
    }

    final localOrEpisodeUrl = AppUtils.resolvePlayableUrl(
      requestedUrl: url,
      downloadedPath: downloadedPath,
    );

    final isLocal = AppUtils.isLocalFile(localOrEpisodeUrl);
    var catalogueItem = item;
    var currentEpisode = resolvedEpisode;
    if (isLocal && includeDownloadedEpisodes) {
      final downloads = await _resumeDownloadCatalogue();
      if (!context.mounted || !launch.isCurrent) return;

      bool matchesResumeEpisode(Episode candidate) {
        if (candidate.isResumeHint ||
            candidate.url.trim() != canonicalProgressUrl) {
          return false;
        }
        final anchor = resolvedEpisode;
        if (anchor == null) return true;
        if (!anchor.isResumeHint) {
          return samePlaybackEpisode(candidate, anchor);
        }
        // A provisional bookmark can still use legacy archive metadata with
        // season 0 (unseasoned or unspecified), but not a different known season.
        return (anchor.season <= 0 ||
                candidate.season == 0 ||
                candidate.season == anchor.season) &&
            (anchor.episode <= 0 || candidate.episode == anchor.episode) &&
            (anchor.dubStatus == DubStatus.none ||
                candidate.dubStatus == anchor.dubStatus);
      }

      final selected = savedDownloadForResume(
        item,
        canonicalProgressUrl,
        downloads,
      );
      final downloadedItem = selected?.item ?? item;
      var selectedEpisode = selected?.episode;
      // Keep the work projection, but don't borrow episode metadata from
      // another season or edition that shares its tracking URL.
      if (selected != null &&
          (selectedEpisode == null ||
              !matchesResumeEpisode(selectedEpisode))) {
        selectedEpisode = savedDownloadForResume(
          item,
          canonicalProgressUrl,
          downloads,
          matchesEpisode: matchesResumeEpisode,
        )?.episode;
      }
      currentEpisode =
          selectedEpisode ??
          downloadedItem.episodes?.firstWhereOrNull(matchesResumeEpisode) ??
          item.episodes?.firstWhereOrNull(matchesResumeEpisode) ??
          resolvedEpisode;
      catalogueItem = savedDownloadPlaybackItem(
        downloadedItem,
        downloads,
        current: currentEpisode,
      );
    }

    // A provider or artwork request must never gate an already saved video.
    final savedEpisodes = <Episode>[...?catalogueItem.episodes];
    final episodeToAdd = currentEpisode;
    if (episodeToAdd != null &&
        !savedEpisodes.any(
          (value) => samePlaybackEpisode(value, episodeToAdd),
        )) {
      savedEpisodes.add(episodeToAdd);
    }
    final playerItem = savedEpisodes.isEmpty
        ? catalogueItem
        : catalogueItem.copyWith(episodes: savedEpisodes);
    final playerEpisode = _canonicalEpisode(
      playerItem,
      currentEpisode,
      canonicalProgressUrl,
    );

    // Downloaded files are already playable and do not need a source list.
    if (isLocal) {
      if (!context.mounted || !launch.isCurrent) return;
      _recordEpisodeOpened(playerItem, playerEpisode);
      if (!context.mounted || !launch.isCurrent) return;
      if (preferredPlayer != null) {
        final stream = StreamResult(url: localOrEpisodeUrl, source: 'محلي');
        await _launchStream(
          context,
          stream,
          playerItem,
          localOrEpisodeUrl,
          preferredPlayer,
          episode: playerEpisode,
          progressUrl: canonicalProgressUrl,
          launch: launch,
        );
      } else {
        await launch.push(
          PlayerRoute(
            $extra: PlayerRouteExtra(
              item: playerItem,
              videoUrl: localOrEpisodeUrl,
              progressUrl: canonicalProgressUrl,
              episode: playerEpisode,
            ),
          ),
        );
      }
      return;
    }

    final provider = _ref.read(itemSourceProvider(playerItem.provider));
    if (isWitanimeItem) {
      final work = WitanimeProvider.parseCatalogLink(playerItem.url)?.work;
      final entry = WitanimeProvider.parseCatalogLink(canonicalProgressUrl);
      if (entry?.watch == null || work != entry?.work) {
        _ref
            .read(notificationServiceProvider)
            .showError(
              appText(
                context,
                english: 'Could not find the playback page on Witanime.',
                arabic: 'تعذر تحديد صفحة المشاهدة على Witanime.',
              ),
            );
        return;
      }
    }
    if (provider == null) {
      _ref
          .read(notificationServiceProvider)
          .showError(
            appText(
              context,
              english: 'Playback provider not found.',
              arabic: 'لم يتم العثور على مزود التشغيل.',
            ),
          );
      return;
    }

    // On the internal episode page a stalled automatic lookup must not
    // trap the viewer behind a modal. Let the player own it so Settings can
    // replace the pending server without popping the route or changing prefs.
    if (preferredPlayer == null &&
        preselectedSource == null &&
        playerEpisode != null &&
        playerItem.provider != 'Local' &&
        playerItem.provider != 'Remote' &&
        (playerItem.contentType == MultimediaContentType.anime ||
            playerItem.contentType == MultimediaContentType.series) &&
        _ref.read(generalSettingsProvider).autoSelectStreamSource &&
        _ref.read(deviceProfileProvider).asData?.value.isTv == false) {
      _recordEpisodeOpened(playerItem, playerEpisode);
      if (!context.mounted || !launch.isCurrent) return;
      await launch.push(
        PlayerRoute(
          $extra: PlayerRouteExtra(
            item: playerItem,
            videoUrl: localOrEpisodeUrl,
            progressUrl: canonicalProgressUrl,
            episode: playerEpisode,
            autoSelectEpisodeSource: true,
          ),
        ),
      );
      return;
    }

    // Use the same quality/server picker for internal playback and downloads.
    // The selected source is carried into the player so it is not silently
    // replaced by saved-source or automatic quality preferences.
    // Continue-watching on home may already have shown that picker.
    final selected =
        preselectedSource ??
        await _chooseSource(
          context,
          provider,
          localOrEpisodeUrl,
          episode: resolvedEpisode,
        );
    if (selected == null || !context.mounted || !launch.isCurrent) return;

    if (preferredPlayer == null) {
      final sourceResolution = selected.requiresResolution
          ? provider.loadStreams(selected.url)
          : null;
      // The route can subscribe on the next frame, after the request starts.
      sourceResolution?.ignore();
      _recordEpisodeOpened(playerItem, playerEpisode);
      if (!context.mounted || !launch.isCurrent) return;
      await launch.push(
        PlayerRoute(
          $extra: PlayerRouteExtra(
            item: playerItem,
            videoUrl: localOrEpisodeUrl,
            progressUrl: canonicalProgressUrl,
            episode: playerEpisode,
            selectedSource: selected,
            sourceResolution: sourceResolution,
          ),
        ),
      );
      return;
    }

    // External players still need a concrete resolved stream before launch.
    if (baseItem.url.isNotEmpty) {
      _ref
          .read(detailsControllerProvider(baseItem.url).notifier)
          .setLaunching(true);
    }
    try {
      final resolved = await _resolveSelectedSource(
        context,
        provider,
        selected,
      );
      if (resolved == null || !context.mounted || !launch.isCurrent) return;
      _recordEpisodeOpened(playerItem, playerEpisode);
      if (!context.mounted || !launch.isCurrent) return;
      await _launchStream(
        context,
        resolved,
        playerItem,
        selected.url,
        preferredPlayer,
        episode: playerEpisode,
        progressUrl: canonicalProgressUrl,
        launch: launch,
      );
    } finally {
      if (baseItem.url.isNotEmpty) {
        _ref
            .read(detailsControllerProvider(baseItem.url).notifier)
            .setLaunching(false);
      }
    }
  }

  Future<void> _launchStream(
    BuildContext context,
    StreamResult stream,
    MultimediaItem item,
    String fallbackVideoUrl,
    String playerId, {
    Episode? episode,
    String? progressUrl,
    required _PlaybackLaunch launch,
  }) async {
    final success = await ExternalPlayerService.instance.launch(
      stream.url,
      headers: stream.headers,
      playerId: playerId,
      title: item.title,
    );

    if (!success && context.mounted && launch.isCurrent) {
      final playerName =
          ExternalPlayerService.instance.getPlayerById(playerId)?.displayName ??
          playerId;
      _ref
          .read(notificationServiceProvider)
          .showError(
            AppLocalizations.of(context)!.playerNotDetected(playerName),
          );
      await launch.push(
        PlayerRoute(
          $extra: PlayerRouteExtra(
            item: item,
            videoUrl: fallbackVideoUrl,
            progressUrl: progressUrl,
            episode: episode,
          ),
        ),
      );
    }
  }
}
