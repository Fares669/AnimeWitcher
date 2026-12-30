import 'dart:io';

import '../../../../shared/widgets/confirm_dialog.dart';

import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/shared/widgets/custom_widgets.dart';

import '../../../library/presentation/downloads_provider.dart';
import '../playback_launcher.dart';
import '../source_picker.dart';
import '../details_controller.dart';
import '../downloaded_file_provider.dart';

import 'package:animewitcher/l10n/generated/app_localizations.dart';

class DownloadManagementDialog extends HookConsumerWidget {
  final MultimediaItem item;
  final Episode? episode;
  final File file;

  const DownloadManagementDialog({
    super.key,
    required this.item,
    this.episode,
    required this.file,
  });

  static Future<void> show(
    BuildContext context,
    MultimediaItem item,
    File file, {
    Episode? episode,
  }) async {
    final details = await showDialog<MultimediaItem>(
      context: context,
      builder: (_) =>
          DownloadManagementDialog(item: item, file: file, episode: episode),
    );
    if (details == null || !context.mounted) return;
    final providers = ProviderScope.containerOf(context, listen: false);
    final episodeUrl = episode?.url.trim() ?? '';
    final identity = episodeUrl.isNotEmpty ? episodeUrl : details.url;
    // The launcher guards the originating route. Never give it the dismissed
    // dialog's context, or turn a missing local file into a streaming launch.
    await providers
        .read(playbackLauncherProvider)
        .play(
          context,
          identity,
          baseItem: details,
          detailedItem: details,
          episode: episode,
          resolveUrl: () async =>
              await file.exists() ? file.absolute.path : null,
          onMissingFile: () async {
            if (!context.mounted) return;
            providers
                .read(notificationServiceProvider)
                .showError(AppLocalizations.of(context)!.fileNotFound);
          },
        );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final busy = useState(false);
    // Try to get fresh details from the controller if available
    final detailsState = ref.watch(
      detailsControllerProvider(detailsControllerKey(item)),
    );
    final currentItem = detailsState.item ?? item;

    final episodeLabel = episodePickerTitle(episode, context: context) ?? '';
    final title = episodeLabel.isEmpty
        ? currentItem.title
        : '${currentItem.title} - $episodeLabel';

    // Keep the existing archive initialization/subscription, including a cold
    // dialog open. Download progress is not displayed here, though, and does
    // not need to rebuild these controls or repeatedly filter the archive.
    ref.listen(downloadsProvider, (_, _) {});

    return AlertDialog(
      scrollable: true,
      surfaceTintColor: Colors.transparent,
      title: Text(title),
      content: Text(l10n.videoAlreadyDownloadedPrompt),
      actionsAlignment: MainAxisAlignment.start,
      actionsOverflowAlignment: OverflowBarAlignment.start,
      actions: [
        CustomButton(
          isPrimary: false,
          onPressed: busy.value ? null : () => Navigator.pop(context),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(l10n.cancel),
          ),
        ),
        CustomButton(
          isPrimary: false,
          isOutlined: true,
          onPressed: busy.value
              ? null
              : () async {
                  if (busy.value) return;
                  busy.value = true;
                  try {
                    // Capture the exact completed-target selection at this
                    // admitted tap, before opening the confirmation. Later
                    // archive publications cannot retarget that confirmation.
                    final matchingItems = _matchingDownloads(ref);
                    await _showDeleteConfirmation(
                      context,
                      ref,
                      matchingItems,
                      title,
                    );
                  } finally {
                    if (context.mounted) busy.value = false;
                  }
                },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.delete_outline_rounded,
                  color: Colors.red,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    l10n.delete,
                    style: const TextStyle(color: Colors.red),
                  ),
                ),
              ],
            ),
          ),
        ),
        CustomButton(
          isPrimary: true,
          onPressed: busy.value
              ? null
              : () => Navigator.pop(context, currentItem),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.play_arrow_rounded, size: 20),
                const SizedBox(width: 8),
                Flexible(child: Text(l10n.playNow)),
              ],
            ),
          ),
        ),
      ],
    );
  }

  List<DownloadItem> _matchingDownloads(WidgetRef ref) {
    final downloads = ref.read(downloadsProvider).value ?? const <DownloadItem>[];
    final tracking = episode?.url.trim().isNotEmpty == true
        ? episode!.url.trim()
        : item.url.trim();
    return downloads
        .where(
          (d) =>
              tracking.isNotEmpty &&
              d.status == TaskStatus.complete &&
              d.mediaKind == DownloadMediaKind.videoEpisode &&
              sameDownloadProvider(d.item, item) &&
              (d.trackingUrl.trim() == tracking ||
                  (d.episode?.url.trim() ?? '') == tracking),
        )
        .toList();
  }

  Future<void> _showDeleteConfirmation(
    BuildContext context,
    WidgetRef ref,
    List<DownloadItem> matchingItems,
    String title,
  ) async {
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showConfirmDialog(
      context,
      title: l10n.deleteDownloadPrompt,
      message: l10n.deleteDownloadConfirmation,
      subject: title,
      confirmLabel: l10n.yesDelete,
      cancelLabel: l10n.no,
    );

    if (confirmed && context.mounted) {
      final deleted = matchingItems.isNotEmpty
          ? await ref
                .read(downloadsProvider.notifier)
                .removeDownloads(matchingItems)
          : await ref
                .read(downloadManagerV2Provider)
                .deleteLegacyDownloadedVideo(file);
      if (!deleted || !context.mounted) return;

      ref
          .read(downloadedFilesProvider.notifier)
          .removeFile(downloadedFileKey(item, episode: episode));
      if (context.mounted && ModalRoute.of(context)?.isCurrent != false) {
        Navigator.pop(context);
      }
    }
  }
}
