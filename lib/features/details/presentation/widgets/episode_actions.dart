import 'dart:async';

import '../../../../core/services/download_v2/download_task_status.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../core/account/anime3rb_comment_models.dart';
import '../../../../core/account/animewitcher_comment_models.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/utils/episode_label.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../../../comments/presentation/anime3rb_comments_screen.dart';
import '../../../comments/presentation/animewitcher_comments_screen.dart';
import '../../../library/presentation/download_delete_confirmation.dart';
import '../../../library/presentation/download_progress_v2_provider.dart';
import '../../../library/presentation/downloads_provider.dart';
import '../details_controller.dart';
import '../download_launcher.dart';
import '../downloaded_file_provider.dart';
import 'download_management_dialog.dart';
import 'download_progress_dialog.dart';
import 'episode_action_chip.dart';
import 'episode_download_index.dart';

String episodeActionTitle(MultimediaItem item, Episode episode) =>
    formatEpisodeLabel(
      episode: episode.episode,
      title: episode.name,
      isFinal: episode.isFinal,
      serverName: episode.serverName,
      whenEmpty: () => item.title,
    );

String episodeCommentsLabel(BuildContext context) =>
    appText(context, english: 'Episode comments', arabic: 'تعليقات الحلقة');

VoidCallback? episodeCommentsAction(
  BuildContext context,
  MultimediaItem item,
  Episode episode,
) {
  final native = isAnimeWitcherCommentItem(item)
      ? animeWitcherEpisodeCommentTarget(item, episode)
      : null;
  final anime3rb = Anime3rbCommentTarget.fromEpisode(item, episode);
  final WidgetBuilder builder;
  if (native != null) {
    builder = (_) => AnimeWitcherCommentsScreen(target: native);
  } else if (anime3rb != null) {
    builder = (_) => Anime3rbCommentsScreen(target: anime3rb);
  } else {
    return null;
  }
  return () =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: builder));
}

/// Shares the current download and its actions between an episode card and
/// the watch page. The task's live progress only rebuilds its own button.
({Widget button, VoidCallback onPressed}) useEpisodeDownloadAction(
  BuildContext context,
  WidgetRef ref,
  MultimediaItem item,
  Episode episode, {
  bool labeled = false,
  double iconButtonSize = EpisodeActionChip.defaultSize,
}) {
  final trackingUrl = episode.url.trim();
  final scope = ref.watch(
    episodeDownloadScopeProvider((provider: item.provider, url: item.url)),
  );
  final indexProvider = episodeDownloadsForDetailsProvider(scope);
  final (completed, isDownloading) = ref.watch(
    indexProvider.select((index) {
      final row = index.forEpisode(trackingUrl);
      return (row.completed, row.active != null);
    }),
  );
  final fileKey = useMemoized(
    () => downloadedFileKeyInScope(episode.url, providerScope: scope.$1),
    [episode.url, scope.$1],
  );
  final file = ref.watch(
    downloadedFilesProvider.select((files) => files[fileKey]),
  );
  useEffect(() {
    if (!isDownloading) {
      Future.microtask(() {
        if (context.mounted) {
          ref
              .read(downloadedFilesProvider.notifier)
              .checkFile(item, episode: episode);
        }
      });
    }
    return null;
  }, [episode.url, isDownloading]);

  void showActive() {
    final active = ref.read(indexProvider).forEpisode(trackingUrl).active;
    if (active == null) return;
    final logicalId = active.logicalId?.trim();
    final hasLogicalId = logicalId != null && logicalId.isNotEmpty;
    if (!hasLogicalId &&
        ref.read(downloadProgressProvider)[episode.url]?.taskId != active.id) {
      return;
    }
    DownloadProgressDialog.show(
      context,
      episodeActionTitle(item, episode),
      hasLogicalId ? logicalId : episode.url,
    );
  }

  Future<void> deleteCompleted(DownloadItem download) async {
    await confirmAndRemoveDownload(context, ref, download);
    if (!context.mounted) return;
    await ref
        .read(downloadedFilesProvider.notifier)
        .checkFile(item, episode: episode);
  }

  void onPressed() {
    if (isDownloading) {
      showActive();
    } else if (completed != null) {
      unawaited(deleteCompleted(completed));
    } else if (file != null) {
      DownloadManagementDialog.show(
        context,
        ref.read(detailsControllerProvider(detailsControllerKey(item))).item ??
            item,
        file,
        episode: episode,
      );
    } else {
      ref
          .read(downloadLauncherProvider)
          .launch(context, item, episodeUrl: episode.url, episode: episode);
    }
  }

  final l10n = AppLocalizations.of(context)!;
  if (isDownloading) {
    return (
      onPressed: onPressed,
      button: Consumer(
        builder: (context, ref, _) {
          final active = ref.watch(
            indexProvider.select((index) {
              final task = index.forEpisode(trackingUrl).active;
              return task == null
                  ? null
                  : (task.id, task.logicalId?.trim(), task.progress);
            }),
          );
          if (active == null) return const SizedBox.shrink();
          final (id, logicalId, fallback) = active;
          final (value, status) = logicalId != null && logicalId.isNotEmpty
              ? ref.watch(
                  downloadProgressProvider.select((items) {
                    final task = items[logicalId];
                    if (task == null || task.taskId != id) return (null, null);
                    return (task.progress, task.status);
                  }),
                )
              : (null, null);
          return _episodeDownloadProgress(
            context,
            progress: value ?? fallback,
            paused: status == TaskStatus.paused,
            onPressed: onPressed,
            labeled: labeled,
            iconButtonSize: iconButtonSize,
          );
        },
      ),
    );
  }

  final exists = completed != null || file != null;
  final tooltip = exists
      ? appText(context, english: 'Delete episode', arabic: 'حذف الحلقة')
      : appText(context, english: 'Download episode', arabic: 'تنزيل الحلقة');
  final icon = exists ? Icons.delete_outline_rounded : Icons.save_alt_rounded;
  return (
    onPressed: onPressed,
    button: labeled
        ? Tooltip(
            message: tooltip,
            child: FilledButton.tonalIcon(
              onPressed: onPressed,
              icon: Icon(icon, size: 20),
              label: Text(exists ? l10n.downloaded : l10n.download),
            ),
          )
        : EpisodeActionChip(
            tooltip: tooltip,
            icon: icon,
            color: exists ? Theme.of(context).colorScheme.error : null,
            size: iconButtonSize,
            onPressed: onPressed,
          ),
  );
}

Widget _episodeDownloadProgress(
  BuildContext context, {
  required double progress,
  required bool paused,
  required VoidCallback onPressed,
  required bool labeled,
  required double iconButtonSize,
}) {
  final tooltip = appText(
    context,
    english: 'Downloading',
    arabic: 'جارٍ التنزيل',
  );
  final percentage = '${(progress * 100).toInt()}%';
  final ring = CircularProgressIndicator(
    value: progress > 0 ? progress : null,
    strokeWidth: 2,
  );
  final pause = Icon(
    Icons.pause_rounded,
    size: 16,
    color: Theme.of(context).colorScheme.primary,
  );
  if (labeled) {
    return FilledButton.tonalIcon(
      onPressed: onPressed,
      icon: paused ? pause : SizedBox.square(dimension: 16, child: ring),
      label: Text('$tooltip $percentage'),
    );
  }
  return EpisodeActionChip(
    tooltip: tooltip,
    onPressed: onPressed,
    size: iconButtonSize,
    child: Padding(
      padding: const EdgeInsets.all(4),
      child: paused
          ? pause
          : Stack(
              alignment: Alignment.center,
              children: [
                ring,
                Text(
                  percentage,
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
    ),
  );
}
