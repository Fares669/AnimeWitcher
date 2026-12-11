import 'package:background_downloader/background_downloader.dart';
import 'package:flutter/material.dart';

import '../../../shared/widgets/confirm_dialog.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../core/services/notification_service.dart';
import '../../../core/utils/episode_label.dart';
import 'downloads_provider.dart';

Future<void> confirmAndRemoveDownload(
  BuildContext context,
  WidgetRef ref,
  DownloadItem item, {
  bool Function()? canRemove,
  bool Function()? canShowFailure,
}) async {
  final l10n = AppLocalizations.of(context)!;
  final episode = item.episode;
  final unit =
      item.chapter?.displayName ??
      (episode == null
          ? null
          : formatEpisodePrimaryLabel(
              episode: episode.episode,
              isFinal: episode.isFinal,
              serverName: episode.serverName,
            ));
  final subject = [
    item.item.title.trim(),
    if (unit != null) unit.trim(),
  ].where((part) => part.isNotEmpty).join(' • ');
  final confirmed = await showConfirmDialog(
    context,
    title: l10n.deleteDownload,
    message: l10n.confirmDeleteDownload,
    subject: subject.isEmpty ? null : subject,
    confirmLabel: l10n.delete,
    cancelLabel: l10n.cancel,
  );
  if (confirmed && context.mounted && (canRemove?.call() ?? true)) {
    final notifications = ref.read(notificationServiceProvider);
    try {
      await ref.read(downloadsProvider.notifier).removeDownload(item);
    } catch (error) {
      if (canShowFailure?.call() ?? true) {
        showDownloadActionError(
          notifications,
          error,
          fallbackMessage: 'تعذّر حذف التنزيل. حاول مرة أخرى.',
        );
      }
    }
  }
}

/// The one pause/resume/retry dispatch for a download: failed or
/// missing tasks retry, paused tasks resume, everything else pauses.
Future<void> toggleDownloadPlayback(
  DownloadsNotifier notifier,
  String taskId,
  TaskStatus status,
) async {
  if (status == TaskStatus.failed || status == TaskStatus.notFound) {
    await notifier.retryDownload(taskId);
  } else if (status == TaskStatus.paused) {
    await notifier.resumeDownload(taskId);
  } else {
    await notifier.pauseDownload(taskId);
  }
}

// The local manager uses short StateError reasons for actionable conditions.
// Never pass a serialized provider error, filesystem path or URL to a toast.
final _downloadReason = RegExp(
  r"^[A-Za-z0-9\u0621-\u065F\u0660-\u0669\u0670-\u06D3 ،؛؟,'!-]+[.]?$",
);
final _sensitiveDownloadField = RegExp(
  r'\b(?:token|bearer|cookie|secret|password|signature|authorization|apikey)\b',
  caseSensitive: false,
);

void showDownloadActionError(
  NotificationService notifications,
  Object error, {
  String fallbackMessage = 'تعذّر التحكم في التنزيل. حاول مرة أخرى.',
}) {
  final reason = error is StateError ? error.message.trim() : '';
  final readable =
      reason.isNotEmpty &&
      reason.length <= 120 &&
      _downloadReason.hasMatch(reason) &&
      !_sensitiveDownloadField.hasMatch(reason);
  notifications.showError(readable ? reason : fallbackMessage);
}
