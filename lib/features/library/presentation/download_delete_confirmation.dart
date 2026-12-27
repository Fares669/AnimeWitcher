import '../../../core/services/download_v2/download_task_status.dart';
import 'package:flutter/material.dart';

import '../../../shared/widgets/confirm_dialog.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../core/services/notification_service.dart';
import '../../../core/utils/localized_text.dart';
import '../../../core/utils/media_display_labels.dart';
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
  final unit = item.chapter != null
      ? localizedChapterLabel(context, item.chapter!)
      : episode == null
      ? null
      : localizedEpisodeLabel(
          context,
          episode: episode.episode,
          isFinal: episode.isFinal,
          serverName: episode.serverName,
        ).primary;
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
    // An optimistic delete can unmount this row before it fails. The
    // foreground tab still owns the feedback; don't read the row's locale
    // after awaiting or suppress feedback because that row disappeared.
    final english = appUsesEnglish(context);
    try {
      await ref.read(downloadsProvider.notifier).removeDownload(item);
    } catch (error) {
      if (canShowFailure?.call() ?? true) {
        _showDownloadActionError(
          notifications,
          error,
          english: english,
          fallbackMessage: english
              ? 'Couldn’t delete the download. Try again.'
              : 'تعذّر حذف التنزيل. حاول مرة أخرى.',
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
final _arabicDownloadReason = RegExp(r'[\u0621-\u06D3]');
final _sensitiveDownloadField = RegExp(
  r'\b(?:token|bearer|cookie|secret|password|signature|authorization|apikey)\b',
  caseSensitive: false,
);

void showDownloadActionError(
  BuildContext context,
  NotificationService notifications,
  Object error, {
  String? fallbackMessage,
}) => _showDownloadActionError(
  notifications,
  error,
  english: appUsesEnglish(context),
  fallbackMessage: fallbackMessage,
);

void _showDownloadActionError(
  NotificationService notifications,
  Object error, {
  required bool english,
  String? fallbackMessage,
}) {
  final reason = error is StateError ? error.message.trim() : '';
  final readable =
      reason.isNotEmpty &&
      reason.length <= 120 &&
      _downloadReason.hasMatch(reason) &&
      !_sensitiveDownloadField.hasMatch(reason);
  final useReason =
      readable && (!english || !_arabicDownloadReason.hasMatch(reason));
  notifications.showError(
    useReason
        ? reason
        : fallbackMessage ??
              (english
                  ? 'Couldn’t update the download. Try again.'
                  : 'تعذّر التحكم في التنزيل. حاول مرة أخرى.'),
  );
}
