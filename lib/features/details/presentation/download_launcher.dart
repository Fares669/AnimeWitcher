import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:animewitcher/core/utils/episode_label.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/domain/stream_source_preferences.dart';
import '../../../core/account/animewitcher_comment_models.dart'
    show animeWitcherNativeProviderId;
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/item_provider_resolution.dart';
import '../../../core/extensions/provider_stream_exception.dart';
import '../../../core/network/dio_client_provider.dart';
import '../../../core/router/app_router.dart';
import '../../../core/services/download_parallel.dart';
import '../../../core/services/download_url_refresh.dart';
import '../../../core/services/download_v2/download_file_planner_v2.dart';
import '../../../core/services/download_v2/download_manager_v2.dart';
import '../../../core/services/download_v2/download_source_resolver_v2.dart';
import '../../../core/services/download_v2/download_v2_identity.dart';
import '../../../core/services/download_v2/download_v2_models.dart';
import '../../../core/services/download_v2/download_v2_provider.dart';
import '../../../core/services/download_v2/logical_download_store_v2.dart';
import '../../../core/storage/settings_repository.dart';
import '../../../core/storage/storage_service.dart';
import '../../../shared/widgets/loading_dialog.dart';
import '../../../shared/widgets/custom_widgets.dart';
import '../../../shared/widgets/loading_indicator.dart';
import '../../settings/presentation/general_settings_provider.dart';

import 'package:animewitcher/l10n/generated/app_localizations.dart';

import 'package:animewitcher/core/utils/localized_text.dart';
import 'package:animewitcher/core/services/notification_service.dart';

import 'download_start_preflight_v2.dart';
import 'source_picker.dart';
import 'widgets/batch_download_confirmation.dart';
part 'download_launcher.g.dart';

typedef _PreparedBatchDownload = ({
  StreamResult stream,
  DownloadSourceMetadataV2 metadata,
  int checkedAtMillis,
});

List<Episode> _orderedBatchEpisodes(List<Episode> episodes) {
  for (var i = 1; i < episodes.length; i++) {
    final previous = episodes[i - 1];
    final current = episodes[i];
    final season = previous.season.compareTo(current.season);
    if (season < 0 || (season == 0 && previous.episode < current.episode)) {
      continue;
    }
    // Even numeric ties use the prior sort: its URL selection and ordering
    // are observable when variants point to the same download.
    return List<Episode>.of(episodes)..sort((a, b) {
      final season = a.season.compareTo(b.season);
      return season != 0 ? season : a.episode.compareTo(b.episode);
    });
  }
  return episodes;
}

@Riverpod(keepAlive: true)
DownloadLauncher downloadLauncher(Ref ref) {
  return DownloadLauncher(ref);
}

@visibleForTesting
String downloadFilenameV2({
  required String extension,
  required String? serverFilename,
  required MultimediaItem item,
  required Episode? episode,
  required String? quality,
  required bool forceEpisodeFilename,
}) {
  if (serverFilename != null && !forceEpisodeFilename) return serverFilename;
  if (episode != null &&
      (forceEpisodeFilename ||
          usesEpisodeDownloadFileName(
            episode: episode.episode,
            title: episode.name,
            serverName: episode.serverName,
          ))) {
    final episodeLabel = formatEpisodeDownloadFileName(
      episode: episode.episode,
      title: episode.name,
      quality: quality,
      isFinal: episode.isFinal,
      serverName: episode.serverName,
    );
    return '$episodeLabel$extension';
  }
  if (serverFilename != null) return serverFilename;
  final sanitizedTitle = sanitizeDownloadFileName(item.title);
  return '${sanitizedTitle.isEmpty ? 'video' : sanitizedTitle}$extension';
}

@visibleForTesting
Set<String> existingBatchEpisodeKeysForProviderV2(
  Iterable<LogicalDownloadRecordV2> records, {
  required String mediaId,
  required String providerId,
}) => _existingBatchEpisodeKeys(
  records,
  mediaId: mediaId,
  providerId: providerId,
);

Set<String> _existingBatchEpisodeKeys(
  Iterable<LogicalDownloadRecordV2> records, {
  required String mediaId,
  required String providerId,
  bool titleFiltered = false,
}) {
  final providerScope = downloadProviderScopeV2(providerId);
  final title = mediaId.trim();
  return <String>{
    for (final record in records)
      if ((titleFiltered ||
              (record.mediaKind == DownloadMediaKind.videoEpisode &&
                  record.mediaId.trim() == title)) &&
          _batchRecordBelongsToProvider(record, providerScope) &&
          (record.completedAtMillis != null ||
              record.intent == DownloadUserIntent.active ||
              record.intent == DownloadUserIntent.paused))
        record.unitKey.trim(),
  };
}

@visibleForTesting
String downloadMediaIdForItemV2(MultimediaItem item) {
  final imdbId = item.imdbId?.trim();
  return item.tmdbId?.toString() ??
      (imdbId?.isNotEmpty == true ? imdbId! : item.url.trim());
}

bool _batchRecordBelongsToProvider(
  LogicalDownloadRecordV2 record,
  String? providerScope,
) {
  final recordedId = record.sourceDescriptor['providerId']?.toString().trim();
  if (recordedId == null || recordedId.isEmpty) {
    return true;
  }
  return downloadProviderScopeV2(recordedId) == providerScope;
}

bool _downloadOriginIsCurrent(BuildContext context) =>
    context.mounted && ModalRoute.of(context)?.isCurrent != false;

/// Own a temporary loader instead of popping whatever happens to be on top
/// when a server or file check finishes.
final class _DownloadStage {
  _DownloadStage._(this.navigator, this.route);

  final NavigatorState navigator;
  final DialogRoute<void> route;

  static _DownloadStage show(BuildContext context, WidgetBuilder builder) {
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<void>(
      context: context,
      builder: builder,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierColor:
          DialogTheme.of(context).barrierColor ??
          Theme.of(context).dialogTheme.barrierColor ??
          Colors.black54,
      barrierDismissible: false,
    );
    unawaited(navigator.push(route));
    return _DownloadStage._(navigator, route);
  }

  /// False means another destination owns focus or the stage was cancelled.
  bool dismiss() {
    if (!navigator.mounted || !route.isActive) return false;
    final wasCurrent = route.isCurrent;
    if (wasCurrent) {
      navigator.pop();
    } else {
      navigator.removeRoute(route);
    }
    return wasCurrent;
  }
}

class DownloadLauncher {
  final Ref _ref;
  final Set<String> _launchingItems = <String>{};
  final Set<String> _reservedDestinations = <String>{};
  bool _batchInFlight = false;

  DownloadLauncher(this._ref);

  Future<void> launchBatch(
    BuildContext context,
    MultimediaItem item,
    List<Episode> selectedEpisodes,
  ) async {
    if (_batchInFlight || selectedEpisodes.isEmpty) return;
    _batchInFlight = true;
    final keys = <String>[];
    try {
      final store = _ref.read(logicalDownloadStoreV2Provider);
      final List<LogicalDownloadRecordV2> records;
      String? precheckMediaId;
      var titleFiltered = false;
      if (store is LogicalDownloadBatchTitleReaderV2) {
        precheckMediaId = downloadMediaIdForItemV2(item);
        final inventory = await (store as LogicalDownloadBatchTitleReaderV2)
            .batchTitleVideos(precheckMediaId);
        records = inventory.records;
        titleFiltered = inventory.titleFiltered;
      } else {
        records = await store.all();
      }
      if (!context.mounted) return;
      final provider = _ref.read(itemSourceProvider(item.provider));
      if (provider == null) {
        _ref
            .read(notificationServiceProvider)
            .showError(
              appText(
                context,
                english: 'No active playback provider',
                arabic: 'لا يوجد مزود تشغيل نشط',
              ),
            );
        return;
      }
      final mediaId = precheckMediaId ?? downloadMediaIdForItemV2(item);
      final existingEpisodeKeys = _existingBatchEpisodeKeys(
        records,
        mediaId: mediaId,
        providerId: provider.packageName,
        titleFiltered: titleFiltered,
      );
      final ordered = _orderedBatchEpisodes(selectedEpisodes);
      final episodes = <Episode>[];
      for (final episode in ordered) {
        final episodeKey = episode.url.trim();
        if (episodeKey.isEmpty || existingEpisodeKeys.contains(episodeKey)) {
          continue;
        }
        final key = '${provider.packageName}|$mediaId|$episodeKey';
        if (_launchingItems.add(key)) {
          keys.add(key);
          episodes.add(episode);
        }
      }
      if (episodes.isEmpty) return;
      await _launchBatch(context, item, episodes, provider);
    } finally {
      _launchingItems.removeAll(keys);
      _batchInFlight = false;
    }
  }

  Future<void> _launchBatch(
    BuildContext context,
    MultimediaItem item,
    List<Episode> episodes,
    AnimeWitcherProvider provider,
  ) async {
    final l10n = AppLocalizations.of(context)!;
    final notifications = _ref.read(notificationServiceProvider);
    final isEnglish = appUsesEnglish(context);
    final origin = ModalRoute.of(context);
    final originAnimation = origin?.animation;
    final coverageAnimation = origin?.secondaryAnimation;
    var scanningSources = false;
    var retired = false;
    String? sourceProgressId;
    Timer? sourceProgressBackstop;
    var completed = 0;
    bool ownsOrigin() =>
        !retired && context.mounted && (origin?.isCurrent ?? true);
    String sourceProgressMessage() => isEnglish
        ? 'Checking servers: $completed/${episodes.length}'
        : 'جاري فحص السيرفرات: $completed/${episodes.length}';

    void hideSourceProgress() {
      sourceProgressBackstop?.cancel();
      sourceProgressBackstop = null;
      final id = sourceProgressId;
      sourceProgressId = null;
      if (id != null) notifications.dismissToast(id);
    }

    void stopSourceProgress() {
      scanningSources = false;
      hideSourceProgress();
    }

    void showSourceProgress() {
      scanningSources = true;
      sourceProgressId = notifications.showProgress(sourceProgressMessage());
      // Retain the former SnackBar's display limit without timing out requests.
      sourceProgressBackstop = Timer(
        const Duration(minutes: 2),
        hideSourceProgress,
      );
    }

    void onOriginTransition(AnimationStatus _) {
      if (!scanningSources || retired || ownsOrigin()) return;
      retired = true;
      // The Navigator can announce transitions during a frame.
      scheduleMicrotask(stopSourceProgress);
    }

    originAnimation?.addStatusListener(onOriginTransition);
    coverageAnimation?.addStatusListener(onOriginTransition);
    try {
      if (!ownsOrigin()) return;
      showSourceProgress();
      final allSources = List<List<StreamResult>?>.filled(
        episodes.length,
        null,
      );

      Future<List<int>?> scan(List<int> indexes) async {
        final failed = <int>[];
        // Request each group together, without opening unlimited network calls.
        for (var start = 0; start < indexes.length; start += 4) {
          if (!ownsOrigin()) return null;
          final chunk = indexes.skip(start).take(4).toList();
          final results = await Future.wait(
            chunk.map((index) async {
              try {
                final sources = await provider.loadDownloadStreamSources(
                  episodes[index].url,
                );
                if (sources.where((s) => s.url.trim().isNotEmpty).isEmpty) {
                  throw StateError('No servers for episode');
                }
                allSources[index] = sources;
                completed++;
                final id = sourceProgressId;
                if (id != null && ownsOrigin()) {
                  notifications.updateProgress(
                    id,
                    message: sourceProgressMessage(),
                  );
                }
                return (index: index, error: null as Object?);
              } catch (error) {
                return (index: index, error: error as Object?);
              }
            }),
          );
          if (!ownsOrigin()) return null;
          for (final result in results) {
            if (result.error != null) failed.add(result.index);
          }
        }
        return failed;
      }

      var pending = List<int>.generate(episodes.length, (index) => index);
      while (pending.isNotEmpty) {
        final failed = await scan(pending);
        if (failed == null) return;
        if (failed.isEmpty) break;
        if (!context.mounted || !ownsOrigin()) return;
        stopSourceProgress();
        final retry = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(
              appText(
                dialogContext,
                english: 'Could not check some episodes',
                arabic: 'تعذر فحص بعض الحلقات',
              ),
            ),
            content: Text(
              appText(
                dialogContext,
                english:
                    'Could not load sources for ${failed.length} of ${episodes.length} episodes.',
                arabic:
                    'تعذر جلب مصادر ${failed.length} من ${episodes.length} حلقة.',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text(l10n.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(AppLocalizations.of(dialogContext)!.retry),
              ),
            ],
          ),
        );
        if (retry != true || !context.mounted || !ownsOrigin()) return;
        pending = failed;
        showSourceProgress();
      }
      if (!context.mounted || !ownsOrigin()) return;
      stopSourceProgress();
      final serverLists = <List<StreamResult>>[
        for (final sources in allSources) sources!,
      ];
      final common = commonBatchStreamSources(serverLists);
      if (common.isEmpty) {
        notifications.showError(
          appText(
            context,
            english: 'The selected episodes do not share a server and quality.',
            arabic: 'لا توجد جودة وسيرفر مشتركان بين كل الحلقات المحددة',
          ),
        );
        return;
      }

      final preferences = _ref.read(generalSettingsProvider);
      final orderedCommon = orderStreamSourcesByPreference(
        common,
        qualityPriority: preferences.streamQualityPriority,
        serverPriority: preferences.streamServerPriority,
      );
      final selected = await showStreamSourcePicker(
        context,
        orderedCommon,
        forDownload: true,
      );
      if (selected == null || !context.mounted) return;
      final wantedSource = batchStreamSourceKey(selected);
      final dio = _ref.read(dioClientProvider);
      final multipleSeasons = episodes.any(
        (episode) => episode.season != episodes.first.season,
      );
      String episodeLabel(Episode episode) {
        final label =
            episodePickerTitle(episode, context: context) ??
            appText(
              context,
              english: 'Episode ${episode.episode}',
              arabic: 'الحلقة ${episode.episode}',
            );
        if (!multipleSeasons) return label;
        return appText(
          context,
          english: 'Season ${episode.season} · $label',
          arabic: 'الموسم ${episode.season} · $label',
        );
      }

      final batchProbes = <DownloadSourceProbeAttemptV2>{};
      var confirmationClosed = false;
      void closeBatchProbes() {
        if (confirmationClosed) return;
        confirmationClosed = true;
        for (final probe in batchProbes) {
          probe.cancel();
        }
        batchProbes.clear();
      }

      final confirmed = await showBatchDownloadConfirmation<_PreparedBatchDownload>(
        context,
        summary: appText(
          context,
          english:
              'Download ${episodes.length} ${episodes.length == 1 ? 'episode' : 'episodes'} in order\nServer: ${selected.source} · Quality: ${sourceQualityDisplayLabel(context, streamSourceQualityLabel(selected))}',
          arabic:
              'تنزيل ${episodes.length} حلقة بالترتيب التصاعدي\nالسيرفر: ${selected.source} — الجودة: ${selected.quality}',
        ),
        episodeLabels: episodes.map(episodeLabel).toList(growable: false),
        urlOf: (prepared) => prepared.stream.url,
        onClosed: closeBatchProbes,
        resolve: (index, isOpen) async {
          final candidates = serverLists[index]
              .where((source) => batchStreamSourceKey(source) == wantedSource)
              .toList();
          final resolved = await resolveBatchStreamSources(
            candidates,
            resolveCandidate: (candidate) => isOpen()
                ? provider
                      .loadDownloadStreams(candidate.url)
                      .timeout(
                        const Duration(seconds: 20),
                        onTimeout: () => const <StreamResult>[],
                      )
                : Future.value(const <StreamResult>[]),
          );
          if (confirmationClosed || !isOpen()) return null;
          final prioritized = orderStreamSourcesByPreference(
            resolved
                .where(
                  (source) =>
                      wantedSource.$2 == 'متعدد' ||
                      streamQualityPreferenceKey(source.quality)
                              .toLowerCase() ==
                          wantedSource.$2,
                )
                .toList(),
            qualityPriority: preferences.streamQualityPriority,
            serverPriority: preferences.streamServerPriority,
          );
          for (final option in prioritized) {
            if (confirmationClosed || !isOpen()) return null;
            final url = option.url.trim();
            final uri = Uri.tryParse(url);
            if (uri == null ||
                (uri.scheme != 'https' && uri.scheme != 'http') ||
                uri.host.isEmpty) {
              continue;
            }
            final attempt = DownloadSourceProbeAttemptV2(
              dio,
              url,
              headers: option.headers,
              canContinue: () => !confirmationClosed && isOpen(),
            );
            batchProbes.add(attempt);
            final DownloadSourceMetadataV2? probe;
            try {
              probe = await attempt.result;
            } finally {
              batchProbes.remove(attempt);
            }
            if (confirmationClosed || !isOpen()) return null;
            if (probe != null && _isDownloadable(probe, provider.packageName)) {
              return (
                stream: option.copyWith(url: url),
                metadata: probe,
                checkedAtMillis: DateTime.now().millisecondsSinceEpoch,
              );
            }
          }
          return null;
        },
      ).whenComplete(closeBatchProbes);
      if (confirmed == null || !context.mounted) return;

      var queued = 0;
      var failed = 0;
      for (var i = 0; i < episodes.length; i++) {
        final episode = episodes[i];
        final prepared = confirmed[i];
        if (prepared == null) {
          failed++;
          continue;
        }
        try {
          final stream = prepared.stream;
          await _startDownload(
            stream,
            item,
            episode.url,
            metadata: prepared.metadata,
            providerId: provider.packageName,
            episode: episode,
            preparedVideoSource: PreparedVideoDownloadSourceV2(
              source: ResolvedDownloadSourceV2(
                url: stream.url,
                headers: Map<String, String>.unmodifiable(
                  stream.headers ?? const <String, String>{},
                ),
                expectedBytes: prepared.metadata.size,
              ),
              checkedAtMillis: prepared.checkedAtMillis,
            ),
          );
          queued++;
        } catch (_) {
          failed++;
          if (kDebugMode) {
            debugPrint(
              'Could not enqueue batch download episode ${episode.episode}',
            );
          }
        }
      }
      if (!context.mounted) return;
      if (failed == 0) {
        notifications.showSuccess(
          appText(
            context,
            english:
                'Added $queued ${queued == 1 ? 'episode' : 'episodes'} to downloads.',
            arabic: 'تمت إضافة $queued حلقة إلى التنزيلات',
          ),
        );
      } else {
        notifications.showError(
          appText(
            context,
            english:
                'Added $queued ${queued == 1 ? 'episode' : 'episodes'}. Could not add $failed.',
            arabic: 'تمت إضافة $queued حلقة، وتعذر إضافة $failed',
          ),
        );
      }
    } catch (error) {
      notifications.showError(_friendlyErrorMessage(l10n, error));
    } finally {
      originAnimation?.removeStatusListener(onOriginTransition);
      coverageAnimation?.removeStatusListener(onOriginTransition);
      stopSourceProgress();
    }
  }

  Future<void> launch(
    BuildContext context,
    MultimediaItem item, {
    String? episodeUrl,
    Episode? episode,
  }) async {
    final resolveUrl = episodeUrl ?? episode?.url ?? item.url;
    if (resolveUrl.isEmpty) return;
    final key =
        '${item.provider ?? ''}|${downloadMediaIdForItemV2(item)}|${resolveUrl.trim()}';
    if (!_launchingItems.add(key)) return;
    try {
      await _launch(context, item, episodeUrl: episodeUrl, episode: episode);
    } finally {
      _launchingItems.remove(key);
    }
  }

  Future<void> _launch(
    BuildContext context,
    MultimediaItem item, {
    String? episodeUrl,
    Episode? episode,
  }) async {
    // Deliberate opens for different episodes remain independent even if a
    // sibling picker is visible; only reject late follow-up from a covered one.
    if (!context.mounted) return;
    final l10n = AppLocalizations.of(context)!;
    final resolveUrl = episodeUrl ?? episode?.url ?? item.url;
    if (resolveUrl.isEmpty) return;
    final resolvedEpisode =
        episode ?? item.episodes?.firstWhereOrNull((e) => e.url == resolveUrl);

    final provider = _ref.read(itemSourceProvider(item.provider));
    if (provider == null) {
      _ref
          .read(notificationServiceProvider)
          .showError(
            l10n.errorPrefix(
              appText(
                context,
                english: 'No active playback provider',
                arabic: 'لا يوجد مزود تشغيل نشط',
              ),
            ),
          );
      return;
    }
    bool isCanceled = false;
    _DownloadStage? loadingStage;

    try {
      final sourceFuture = provider.loadDownloadStreamSources(resolveUrl);
      final preferences = _ref.read(generalSettingsProvider);
      var alternatives = const <StreamResult>[];
      final StreamResult? selected;
      if (preferences.autoSelectStreamSource) {
        final sources = await sourceFuture;
        if (!_downloadOriginIsCurrent(context)) return;
        selected = await resolvePreferredStreamSource(
          sources,
          qualityPriority: preferences.streamQualityPriority,
          serverPriority: preferences.streamServerPriority,
          resolveCandidate: (candidate) async {
            final resolved = await provider.loadDownloadStreams(candidate.url);
            if (provider.packageName != animeWitcherNativeProviderId &&
                resolved.length > 1) {
              alternatives = resolved.sublist(1);
            }
            return resolved;
          },
          tryNextOnError: (error) =>
              error is! ProviderRateLimitException || error.canTryNextSource,
        );
        if (selected == null) {
          throw Exception(
            appText(
              context,
              english: 'No playback sources found.',
              arabic: 'لم يتم العثور على مصادر تشغيل.',
            ),
          );
        }
      } else {
        selected = await showStreamSourcePicker(
          context,
          const <StreamResult>[],
          sourcesFuture: sourceFuture,
          forDownload: true,
          episodeLabel: episodePickerTitle(resolvedEpisode, context: context),
        );
      }
      if (selected == null || !_downloadOriginIsCurrent(context)) return;
      var streams = [selected, ...alternatives];
      if (selected.requiresResolution) {
        loadingStage = _DownloadStage.show(
          context,
          (_) => LoadingDialog(
            message: l10n.loading,
            onCancel: () => isCanceled = true,
          ),
        );
        final resolved = await provider.loadDownloadStreams(selected.url);
        final wasCurrent = loadingStage.dismiss();
        loadingStage = null;
        if (isCanceled || !wasCurrent || !_downloadOriginIsCurrent(context)) {
          return;
        }
        if (resolved.isEmpty) {
          throw Exception(
            appText(
              context,
              english: 'Could not get a playable link from this source.',
              arabic: 'تعذر استخراج رابط صالح من هذا المصدر.',
            ),
          );
        }
        streams = [
          for (final stream in resolved)
            stream.refreshUrl?.trim().isNotEmpty == true
                ? stream
                : stream.copyWith(refreshUrl: selected.url),
        ];
      }
      if (!_downloadOriginIsCurrent(context)) return;

      await _verifyAndDownload(
        context,
        streams,
        item,
        resolveUrl,
        providerId: provider.packageName,
        episode: resolvedEpisode,
      );
    } catch (e) {
      final wasCurrent = loadingStage?.dismiss() ?? true;
      if (isCanceled || !wasCurrent || !_downloadOriginIsCurrent(context)) {
        return;
      }
      _ref
          .read(notificationServiceProvider)
          .showError(_friendlyErrorMessage(l10n, e));
    }
  }

  String _friendlyErrorMessage(AppLocalizations l10n, Object error) {
    var text = error.toString().trim();
    if (text.startsWith('Exception: ')) {
      text = text.substring('Exception: '.length).trim();
    }
    if (text.startsWith('Error: ')) {
      text = text.substring('Error: '.length).trim();
    }
    return text.isEmpty ? l10n.errorPrefix(error.toString()) : text;
  }

  bool _isDownloadable(DownloadSourceMetadataV2? metadata, String providerId) {
    if (metadata?.size == null) return false;
    if (providerId == animeWitcherNativeProviderId) return true;
    final type = metadata?.mimeType?.split(';').first.trim().toLowerCase();
    return type != 'text/html' &&
        type != 'application/xhtml+xml' &&
        type != 'application/json' &&
        type != 'application/dash+xml' &&
        type?.contains('mpegurl') != true;
  }

  Future<void> _verifyAndDownload(
    BuildContext context,
    List<StreamResult> streams,
    MultimediaItem item,
    String resolveUrl, {
    required String providerId,
    Episode? episode,
  }) async {
    final l10n = AppLocalizations.of(context)!;
    final navContext = rootNavigatorKey.currentContext ?? context;

    bool isCanceled = false;
    var closingAfterVerification = false;
    DownloadSourceProbeAttemptV2? activeProbe;
    void retireVerification() {
      if (isCanceled) return;
      isCanceled = true;
      activeProbe?.cancel();
    }

    final verification = _DownloadStage.show(navContext, (ctx) {
      return PopScope(
        canPop: false,
        child: AlertDialog(
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const AppLoadingIndicator(),
              const SizedBox(height: 16),
              Text(l10n.verifyingSourceSize),
            ],
          ),
          actions: [
            CustomButton(
              isPrimary: false,
              onPressed: () {
                retireVerification();
                Navigator.of(ctx).pop();
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Text(l10n.cancel),
              ),
            ),
          ],
        ),
      );
    });

    unawaited(verification.route.popped.then<void>((_) {
      if (!closingAfterVerification) retireVerification();
    }));

    var stream = streams.first;
    DownloadSourceMetadataV2? metadata;
    final candidates = providerId != animeWitcherNativeProviderId
        ? streams
        : [stream];
    var wasCurrent = false;
    try {
      for (final candidate in candidates) {
        if (isCanceled || !context.mounted || !verification.route.isCurrent) {
          return;
        }
        final attempt = DownloadSourceProbeAttemptV2(
          _ref.read(dioClientProvider),
          candidate.url,
          headers: candidate.headers,
          canContinue: () => context.mounted && verification.route.isActive,
        );
        activeProbe = attempt;
        final DownloadSourceMetadataV2? probe;
        try {
          probe = await attempt.result;
        } finally {
          activeProbe = null;
        }
        if (isCanceled || !context.mounted || !verification.route.isCurrent) {
          return;
        }
        if (_isDownloadable(probe, providerId)) {
          stream = candidate;
          metadata = probe;
          break;
        }
      }
    } finally {
      closingAfterVerification = true;
      wasCurrent = verification.dismiss();
    }

    if (isCanceled || !wasCurrent || !_downloadOriginIsCurrent(context)) return;

    final finalContext = rootNavigatorKey.currentContext ?? navContext;

    if (metadata == null || metadata.size == null) {
      if (finalContext.mounted) {
        _showErrorDialog(
          finalContext,
          'This source doesn\'t support direct downloading or is currently unavailable. Please try another source.',
          stream,
          item,
          resolveUrl,
          episode: episode,
        );
      }
      return;
    }
    final verifiedMetadata = metadata;

    if (finalContext.mounted) {
      Future<void>? confirmationStart;
      await showDialog<void>(
        context: finalContext,
        builder: (ctx) => AlertDialog(
          title: Text(l10n.confirmDownload),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.titleWithParam(item.title)),
              const SizedBox(height: 8),
              Text(l10n.sourceWithParam(stream.source)),
              const SizedBox(height: 8),
              Text(l10n.sizeWithParam(verifiedMetadata.sizeString)),
              const SizedBox(height: 12),
              Row(
                textDirection: TextDirection.rtl,
                children: [
                  IconButton(
                    tooltip: appText(
                      ctx,
                      english: 'Copy link',
                      arabic: 'نسخ الرابط',
                    ),
                    onPressed: () => copyDownloadLink(ctx, stream.url),
                    icon: const Icon(Icons.copy_rounded),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Directionality(
                      textDirection: TextDirection.ltr,
                      child: Text(
                        stream.url,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(ctx).textTheme.bodySmall,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(l10n.fileSaveLocationNotification),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(l10n.cancel),
            ),
            ElevatedButton(
              onPressed: () {
                if (confirmationStart != null) return;
                confirmationStart = () async {
                  try {
                    await _startDownload(
                      stream,
                      item,
                      resolveUrl,
                      metadata: verifiedMetadata,
                      providerId: providerId,
                      episode: episode,
                    );
                  } catch (error) {
                    if (!finalContext.mounted) return;
                    _ref
                        .read(notificationServiceProvider)
                        .showError(_friendlyErrorMessage(l10n, error));
                  }
                }();
                Navigator.pop(ctx);
              },
              child: Text(l10n.downloadNow),
            ),
          ],
        ),
      );
      await confirmationStart;
    }
  }

  /// Shared by single and batch downloads so file paths, V2 identities,
  /// refresh descriptors and metadata rollback stay identical.
  Future<void> _startDownload(
    StreamResult stream,
    MultimediaItem item,
    String resolveUrl, {
    required DownloadSourceMetadataV2 metadata,
    required String providerId,
    Episode? episode,
    bool forceEpisodeFilename = false,
    PreparedVideoDownloadSourceV2? preparedVideoSource,
  }) async {
    final episodeData =
        episode ?? item.episodes?.firstWhereOrNull((e) => e.url == resolveUrl);
    unawaited(cacheSkipSegmentsForDownloadV2(_ref, item, episodeData));
    final notificationPrefs = _ref
        .read(settingsRepositoryProvider)
        .getDownloadNotificationPrefs();
    await requestDownloadPermissionsV2(
      requestNotifications: !notificationPrefs.noneEnabled,
    );
    final extension = _getFileExtension(stream.url, metadata.mimeType);
    final filename = downloadFilenameV2(
      extension: extension,
      serverFilename: metadata.filename,
      item: item,
      episode: episodeData,
      quality: stream.quality,
      forceEpisodeFilename: forceEpisodeFilename,
    );

    final animeId = downloadMediaIdForItemV2(item);
    final episodeKey = resolveUrl.trim();
    final audioVariant = switch (episodeData?.dubStatus) {
      DubStatus.dubbed => 'dub',
      DubStatus.subbed => 'sub',
      _ => item.isDubbed ? 'dub' : 'default',
    };
    final variantKey = downloadVariantKeyV2(
      audioVariant: audioVariant,
      quality: stream.quality,
    );
    final logicalId = logicalDownloadIdFor(
      animeId: animeId,
      episodeKey: episodeKey,
      variantKey: variantKey,
      providerId: providerId,
    );
    final store = _ref.read(logicalDownloadStoreV2Provider);
    final existingRecord = await store.get(logicalId);
    final String destinationPath;
    String? reservedDestination;
    if (existingRecord != null &&
        existingRecord.intent != DownloadUserIntent.canceled &&
        existingRecord.destinationPath.trim().isNotEmpty) {
      destinationPath = existingRecord.destinationPath;
    } else {
      final records = await store.all();
      final occupiedPaths = <String>{
        ..._reservedDestinations,
        for (final record in records)
          if (record.logicalId != logicalId &&
              record.intent != DownloadUserIntent.canceled &&
              record.destinationPath.trim().isNotEmpty)
            record.destinationPath,
      };
      destinationPath = await downloadDestinationPathV2(
        item,
        episode: episodeData,
        filename: filename,
        providerId: providerId,
        logicalId: logicalId,
        occupiedPaths: occupiedPaths,
      );
      reservedDestination = destinationPath;
      _reservedDestinations.add(reservedDestination);
    }
    final descriptor = DownloadUrlRefreshDescriptor(
      trackingUrl: episodeKey,
      providerId: providerId,
      source: stream.source,
      quality: stream.quality,
      refreshUrl: stream.refreshUrl,
      updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
    );
    final preference = _ref
        .read(settingsRepositoryProvider)
        .getDownloadParallelParts();
    final isIOS = !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
    final selectedParallelChunks = selectV2DownloadParts(
      preference: preference,
      totalBytes: metadata.size ?? -1,
      metadataSupportsRanges: metadata.supportsRanges,
      isIOS: isIOS,
    );
    final parallelChunks = effectiveDownloadPartsForPlatform(
      selectedParts: selectedParallelChunks,
      isIOS: isIOS,
    );
    final absolutePath = await absoluteDownloadDestinationPathV2(
      destinationPath,
    );
    final storage = _ref.read(storageServiceProvider);
    var hasExistingMetadata = false;
    var metadataSaved = false;
    final downloadManager = _ref.read(downloadManagerV2Provider);
    try {
      hasExistingMetadata =
          await storage.getDownloadMetadata(logicalId.value) != null;
      if (!hasExistingMetadata) {
        await storage.saveDownloadMetadata(
          logicalId.value,
          item.copyWith(provider: providerId),
          episode: episodeData,
          trackingUrl: episodeKey,
          filePath: absolutePath,
          logicalId: logicalId.value,
        );
        metadataSaved = true;
      }
      await downloadManager.start(
        DownloadStartRequestV2(
          logicalId: logicalId,
          mediaId: animeId,
          unitKey: episodeKey,
          variantKey: variantKey,
          destinationPath: destinationPath,
          sourceDescriptor: descriptor.toJson(),
          expectedBytes: metadata.size,
          preparedVideoSource: preparedVideoSource,
          allowPause: true,
          retries: 2,
          parallelChunks: parallelChunks,
        ),
      );
      if (hasExistingMetadata) {
        await storage.saveDownloadMetadata(
          logicalId.value,
          item.copyWith(provider: providerId),
          episode: episodeData,
          trackingUrl: episodeKey,
          filePath: absolutePath,
          logicalId: logicalId.value,
        );
      }
    } catch (startError, startStackTrace) {
      if (!hasExistingMetadata && metadataSaved) {
        await storage.removeDownloadMetadata(logicalId.value);
      }
      Error.throwWithStackTrace(startError, startStackTrace);
    } finally {
      if (reservedDestination != null) {
        _reservedDestinations.remove(reservedDestination);
      }
    }
  }

  void _showErrorDialog(
    BuildContext context,
    String message,
    StreamResult stream,
    MultimediaItem item,
    String resolveUrl, {
    Episode? episode,
  }) {
    final l10n = AppLocalizations.of(context)!;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.downloadUnavailable),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l10n.cancel),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(ctx);
              launch(context, item, episodeUrl: resolveUrl, episode: episode);
            },
            child: Text(l10n.selectAnotherSource),
          ),
        ],
      ),
    );
  }

  String _getFileExtension(String url, String? mimeType) {
    if (mimeType != null) {
      if (mimeType.contains('video/mp4')) return '.mp4';
      if (mimeType.contains('video/x-matroska')) return '.mkv';
      if (mimeType.contains('video/webm')) return '.webm';
    }

    final uri = Uri.tryParse(url);
    if (uri != null) {
      final path = uri.path.toLowerCase();
      if (path.endsWith('.mp4')) return '.mp4';
      if (path.endsWith('.mkv')) return '.mkv';
      if (path.endsWith('.webm')) return '.webm';
      if (path.endsWith('.avi')) return '.avi';
    }

    return '.mp4';
  }
}
