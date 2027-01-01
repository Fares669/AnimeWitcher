import 'dart:async';

import '../../../../shared/widgets/card_flight.dart';
import '../../../../shared/widgets/confirm_dialog.dart';
import '../../../../shared/widgets/batch_selection_dock.dart';

import 'dart:io';

import '../../../../core/services/download_v2/download_task_status.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:octo_image/octo_image.dart';
import '../../../../core/network/queued_poster_image_provider.dart';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform, TargetPlatform, listEquals, setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:animewitcher/shared/widgets/app_side_menu.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/core/utils/image_fallbacks.dart';

import '../../../../core/utils/catalog_title.dart';
import '../../../../core/utils/media_display_labels.dart';

import 'package:animewitcher/core/utils/episode_order.dart';
import 'package:animewitcher/core/providers/episode_sort_provider.dart';

import '../../../../core/domain/entity/manga.dart';
import '../../../../core/domain/entity/multimedia_item.dart'
    show Episode, MultimediaContentType;
import '../../../../core/utils/download_progress_data.dart'
    show visibleDownloadFractionFromProjection;
import '../../../../core/services/download_v2/download_v2_models.dart';
import '../../../../core/router/app_router.dart';
import 'segmented_download_progress.dart';
import 'completed_download_episode_card.dart';
import '../../../../core/utils/layout_constants.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../details/presentation/downloaded_file_provider.dart';
import '../../../details/presentation/playback_launcher.dart';
import '../download_progress_v2_provider.dart';
import '../download_delete_confirmation.dart';
import '../downloads_provider.dart';
import '../history_provider.dart';
import '../library_lists.dart' show libraryForegroundAccent, libraryTabStrip;
import '../download_playback_catalog.dart';
import '../../../../core/services/download_v2/download_v2_identity.dart';
import '../download_episode_artwork.dart';
import '../download_unit_count_label.dart';
import 'completed_download_chapter_card.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../../../../core/services/notification_service.dart';
import '../../../../core/utils/file_size_formatter.dart';
import '../../../../shared/widgets/loading_indicator.dart';
import '../../../../shared/widgets/underline_segment_tabs.dart';
import '../../../../shared/widgets/touch_long_press_feedback.dart';

Widget _downloadNetworkPoster(String url, int? decodeWidth, Widget Function() placeholder) => OctoImage(
  image: !kIsWeb && defaultTargetPlatform != TargetPlatform.windows && decodeWidth != null
      ? QueuedPosterImageProvider.defaultCacheDisk(url)
      : CachedNetworkImageProvider(url),
  width: 80,
  height: 120,
  fit: BoxFit.cover,
  memCacheWidth: decodeWidth,
  filterQuality: FilterQuality.medium,
  // CachedNetworkImage supplies this empty placeholder even when callers
  // omit one, preserving its normal fade transition.
  placeholderBuilder: (_) => Container(),
  errorBuilder: (_, _, _) => placeholder(),
);

Future<String?> _resolveLocalPlaybackUrl(
  WidgetRef ref,
  DownloadItem item,
) async {
  final file = await ref
      .read(downloadedFilesProvider.notifier)
      .resolveFile(item.item, episode: item.episode, logicalId: item.logicalId);
  return file?.path;
}

Future<void> _removeMissingDownload(
  BuildContext context,
  WidgetRef ref,
  DownloadItem item,
  AppLocalizations l10n,
) async {
  if (!context.mounted) return;
  ref.read(notificationServiceProvider).showError(l10n.fileNotFoundRemoving);
  await ref.read(downloadsProvider.notifier).removeDownload(item);
}

bool _canPauseDownload(TaskStatus status) => switch (status) {
  TaskStatus.running ||
  TaskStatus.enqueued ||
  TaskStatus.waitingToRetry => true,
  _ => false,
};

bool _canShowDownloadFeedback(
  BuildContext context,
  ModalRoute<dynamic>? origin,
) =>
    context.mounted &&
    (origin?.isCurrent ?? true) &&
    TickerMode.valuesOf(context).enabled;

// A transport task ID can be reused. Remember only the stable identity, not
// the whole row (progress, poster and episode metadata change independently).
typedef _LegacyTarget = ({
  String? provider,
  String series,
  String tracking,
  String? episode,
  String? chapter,
  String path,
});
typedef _DownloadTarget = (DownloadMediaKind, String, _LegacyTarget?);
typedef _QueueControlKey = (String, _DownloadTarget);

_QueueControlKey _queueControlKey(DownloadItem row) => (row.id, _targetOf(row));

_DownloadTarget _targetOf(DownloadItem row) {
  final logical = row.logicalId?.trim() ?? '';
  return (
    row.mediaKind,
    logical,
    logical.isNotEmpty
        ? null
        : (
            provider: row.item.provider,
            series: row.item.url,
            tracking: row.trackingUrl,
            episode: row.episode?.url,
            chapter: row.chapter?.url,
            path: row.destinationPath,
          ),
  );
}

class DownloadsTab extends ConsumerStatefulWidget {
  const DownloadsTab({super.key, this.headerPadding = EdgeInsets.zero});

  final EdgeInsetsGeometry headerPadding;

  @override
  ConsumerState<DownloadsTab> createState() => _DownloadsTabState();
}

typedef _DownloadPaneRows = ({
  List<DownloadItem> active,
  List<DownloadItem> completed,
  List<DownloadItem> controllableActive,
  bool allPaused,
  bool hasUniqueTaskIds,
});

class _DownloadsTabState extends ConsumerState<DownloadsTab>
    with AutomaticKeepAliveClientMixin, TickerProviderStateMixin {
  late final TabController _tabs;
  late final _tabStrip = _DownloadTabs(controller: _tabs);
  final _selectionOverlay = OverlayPortalController();
  final _selectionFocus = FocusNode(debugLabel: 'Download selection');
  final _selection = <String, _DownloadTarget>{};
  // The queue's controls outlive a tile while the other tab is open or a
  // refresh temporarily replaces the list. Only the exact task is busy.
  final _pendingQueueControls = <_QueueControlKey>{};
  // TabBarView can unmount the archive. Keep identities here without
  // keeping its group widgets, chapter rows or artwork alive on the queue.
  final _expandedArchiveGroups = <String>{};
  bool _bulkInFlight = false;
  int _tabIndex = 0;
  // An archive row can stay mounted after tab or selection ownership changes.
  int _archivePlaybackVisit = 0;
  List<DownloadItem>? _uniqueDownloadRows;
  (AsyncValue<List<DownloadItem>>, _DownloadPaneRows)? _cachedPaneRows;

  List<DownloadItem> _visibleRowsFor(List<DownloadItem> rows) {
    final previous = _uniqueDownloadRows;
    if (identical(previous, rows)) return rows;
    if (previous != null && previous.length == rows.length) {
      // With unique task IDs and one nonempty logical identity per row the
      // duplicate resolver cannot change visibility or order. A transfer tick
      // only replaces its own row. Keep fresh rows for controls and artwork.
      var sameIdentities = true;
      for (var i = 0; i < rows.length; i++) {
        if (!identical(rows[i], previous[i]) &&
            (rows[i].id != previous[i].id ||
                rows[i].logicalId != previous[i].logicalId)) {
          sameIdentities = false;
          break;
        }
      }
      if (sameIdentities) {
        _uniqueDownloadRows = rows;
        return rows;
      }
    }
    final visible = collapseDuplicateDownloads(rows).visible;
    final ids = <String>{};
    final unique =
        visible.length == rows.length &&
        rows.every(
          (row) => row.logicalId?.trim().isNotEmpty == true && ids.add(row.id),
        );
    _uniqueDownloadRows = unique ? rows : null;
    return unique ? rows : visible;
  }

  _DownloadPaneRows _paneRowsFor(AsyncValue<List<DownloadItem>> downloads) {
    final previous = _cachedPaneRows;
    // The notifier publishes replacement snapshots and row statuses do not
    // mutate. Local selection/layout changes can reuse only this snapshot.
    if (previous != null && identical(previous.$1, downloads)) {
      return previous.$2;
    }

    final rows = _visibleRowsFor(
      downloads.hasValue
          ? downloads.value ?? const <DownloadItem>[]
          : const <DownloadItem>[],
    );
    final active = <DownloadItem>[];
    final completed = <DownloadItem>[];
    final controllable = <DownloadItem>[];
    var allPaused = true;
    for (final item in rows) {
      final status = item.status;
      if (status == TaskStatus.complete) {
        completed.add(item);
      } else {
        // A canceled row may still be visible to remove, but isn't playable
        // from the local archive or eligible for the bulk pause/resume.
        active.add(item);
        if (_canPauseDownload(status) || status == TaskStatus.paused) {
          controllable.add(item);
          if (status != TaskStatus.paused) allPaused = false;
        }
      }
    }
    final panes = (
      active: active,
      completed: completed,
      controllableActive: controllable,
      allPaused: controllable.isNotEmpty && allPaused,
      hasUniqueTaskIds: identical(rows, _uniqueDownloadRows),
    );
    _cachedPaneRows = (downloads, panes);
    return panes;
  }

  bool _isSelected(DownloadItem item) {
    final target = _selection[item.id];
    return target != null && target == _targetOf(item);
  }

  List<DownloadItem> _selectedFromUniqueRows(List<DownloadItem> rows) {
    final selected = <DownloadItem>[];
    final count = _selection.length;
    for (final item in rows) {
      if (!_isSelected(item)) continue;
      selected.add(item);
      // Each ID can appear only once in this exact snapshot. Keep the
      // visible order but do not visit the remaining, unselected archive.
      if (selected.length == count) break;
    }
    return selected;
  }

  bool _toggleSelected(DownloadItem item) {
    if (!_inForeground ||
        (_tabIndex == 1) != (item.status == TaskStatus.complete)) {
      return false;
    }
    setState(() {
      if (_isSelected(item)) {
        _selection.remove(item.id);
      } else {
        _selection[item.id] = _targetOf(item);
      }
    });
    _afterSelectionChanged();
    return true;
  }

  bool _toggleGroupSelection(List<DownloadItem> items) {
    if (items.isEmpty) return false;
    setState(() {
      final remove = items.every(_isSelected);
      for (final item in items) {
        if (remove) {
          _selection.remove(item.id);
        } else {
          _selection[item.id] = _targetOf(item);
        }
      }
    });
    _afterSelectionChanged();
    return true;
  }

  bool _toggleArchiveGroupSelection(List<DownloadItem> items) {
    if (_tabIndex != 1 || !_inForeground) return false;
    return _toggleGroupSelection(items);
  }

  void _afterSelectionChanged() {
    if (_selection.isEmpty) return;
    if (_tabIndex == 1) {
      // Selection is a newer intent, even if the viewer clears it before an
      // earlier file lookup finishes. That lookup must not open the player.
      _archivePlaybackVisit++;
    }
    if (!_selectionFocus.hasFocus) _selectionFocus.requestFocus();
  }

  // Verify the exact targets the user reviewed, even if a refresh landed
  // between the tap and the next build. Never include a newly arrived row.
  bool _canConfirmRemoval(List<DownloadItem> approved) {
    if (!mounted ||
        !_canShowDownloadFeedback(context, ModalRoute.of(context))) {
      return false;
    }
    final latest = ref.read(downloadsProvider);
    final archive = _tabIndex == 1;
    if (latest.hasValue &&
        (archive || (!latest.hasError && !latest.isLoading))) {
      final pending = {for (final item in approved) item.id: _targetOf(item)};
      for (final row in _visibleRowsFor(latest.value!)) {
        final target = pending[row.id];
        if (target == null) continue;
        if (archive != (row.status == TaskStatus.complete) ||
            target != _targetOf(row)) {
          break;
        }
        pending.remove(row.id);
        if (pending.isEmpty) return true;
      }
    }
    ref
        .read(notificationServiceProvider)
        .showError(
          appText(
            context,
            english: 'Downloads changed. Review your selection and try again.',
            arabic: 'تغيّرت قائمة التنزيلات. راجع اختيارك وحاول مجددًا.',
          ),
        );
    return false;
  }

  bool get _inForeground =>
      mounted && _canShowDownloadFeedback(context, ModalRoute.of(context));

  bool get _canStartArchiveDelete =>
      _inForeground && _tabIndex == 1 && _selection.isEmpty;

  bool _ownsSelection(List<DownloadItem> items) =>
      _inForeground &&
      _selection.length == items.length &&
      items.every(_isSelected);

  Future<void> _controlQueueRow(DownloadItem shown, TaskStatus status) async {
    final key = _queueControlKey(shown);
    if (_tabIndex != 0 || !_inForeground || !_pendingQueueControls.add(key)) {
      return;
    }
    setState(() {});
    final origin = ModalRoute.of(context);
    try {
      await toggleDownloadPlayback(
        ref.read(downloadsProvider.notifier),
        shown.id,
        status,
      );
    } catch (error) {
      // The original tile may have unmounted. Its feedback still belongs to
      // the same visible queue task, never to the archive or a replacement.
      if (!mounted ||
          _tabIndex != 0 ||
          !_canShowDownloadFeedback(context, origin)) {
        return;
      }
      final latest = ref.read(downloadsProvider);
      if (latest.isLoading ||
          latest.hasError ||
          latest.value?.any(
                (row) =>
                    row.id == shown.id &&
                    row.status != TaskStatus.complete &&
                    _targetOf(row) == key.$2,
              ) !=
              true) {
        return;
      }
      showDownloadActionError(
        context,
        ref.read(notificationServiceProvider),
        error,
        fallbackMessage: switch (status) {
          TaskStatus.paused => appText(
            context,
            english: 'Couldn’t resume the download. Try again.',
            arabic: 'تعذّر استئناف التنزيل. حاول مرة أخرى.',
          ),
          TaskStatus.failed || TaskStatus.notFound => appText(
            context,
            english: 'Couldn’t retry the download. Try again.',
            arabic: 'تعذّرت إعادة التنزيل. حاول مرة أخرى.',
          ),
          _ => appText(
            context,
            english: 'Couldn’t pause the download. Try again.',
            arabic: 'تعذّر إيقاف التنزيل مؤقتًا. حاول مرة أخرى.',
          ),
        },
      );
    } finally {
      _pendingQueueControls.remove(key);
      if (mounted) setState(() {});
    }
  }

  Future<void> _bulkAction(
    List<DownloadItem> items,
    String action, {
    bool selectedOnly = false,
  }) async {
    if (_bulkInFlight || items.isEmpty) return;
    if (selectedOnly
        ? !_ownsSelection(items)
        : !_inForeground || _tabIndex != 0 || _selection.isNotEmpty) {
      return;
    }
    setState(() => _bulkInFlight = true);
    try {
      await _runBulkAction(items, action);
    } finally {
      if (mounted) setState(() => _bulkInFlight = false);
    }
  }

  Future<void> _runBulkAction(List<DownloadItem> items, String action) async {
    final l10n = AppLocalizations.of(context)!;
    final origin = ModalRoute.of(context);
    bool canShowFeedback() =>
        mounted && _canShowDownloadFeedback(context, origin);
    if (action == 'delete') {
      final confirmed = await showConfirmDialog(
        context,
        title: l10n.deleteDownload,
        message: appText(
          context,
          english: 'Downloads to delete: ${items.length}',
          arabic: 'التنزيلات المحددة للحذف: ${items.length}',
        ),
        confirmLabel: l10n.delete,
        cancelLabel: l10n.cancel,
      );
      if (!confirmed || !mounted || !_canConfirmRemoval(items)) return;
    }
    var failed = 0;
    var unverified = 0;
    final container = ProviderScope.containerOf(context, listen: false);
    final notifier = container.read(downloadsProvider.notifier);
    final notifications = container.read(notificationServiceProvider);
    try {
      if (action == 'delete') {
        final complete = await notifier.removeDownloads(items);
        if (!complete && canShowFeedback()) {
          notifications.showError(
            appText(
              context,
              english: 'Some downloads could not be deleted. Try again.',
              arabic: 'لم يكتمل حذف التنزيلات. حاول مجددًا.',
            ),
          );
        }
        if (mounted) {
          final latest = ref.read(downloadsProvider);
          if (latest.hasValue) {
            final remainingIds = (latest.value ?? const <DownloadItem>[])
                .map((item) => item.id)
                .toSet();
            setState(
              () =>
                  _selection.removeWhere((id, _) => !remainingIds.contains(id)),
            );
          }
        }
      } else {
        final positions = <String, int>{};
        final startingRows = container.read(downloadsProvider).value;
        if (startingRows != null) {
          for (var i = 0; i < startingRows.length; i++) {
            positions[startingRows[i].id] = i;
          }
        }
        for (var i = 0; i < items.length; i++) {
          final item = items[i];
          final state = container.read(downloadsProvider);
          if (!state.hasValue || state.hasError || state.isLoading) {
            unverified = items.length - i;
            break;
          }
          final latest = state.value!;
          var index = positions[item.id] ?? -1;
          if (index < 0 ||
              index >= latest.length ||
              latest[index].id != item.id) {
            index = latest.indexWhere((row) => row.id == item.id);
          }
          if (index < 0) continue;
          final current = latest[index];
          if (_targetOf(current) != _targetOf(item)) continue;
          try {
            if (action == 'pause' && _canPauseDownload(current.status)) {
              await notifier.pauseDownload(current.id);
            } else if (action == 'resume' &&
                current.status == TaskStatus.paused) {
              await notifier.resumeDownload(current.id);
            }
          } catch (_) {
            // Bulk actions can fail for several downloads at once. One
            // summary is useful; individual and summary toasts compete.
            failed++;
          }
        }
      }
      if (unverified > 0 && canShowFeedback()) {
        notifications.showError(
          appText(
            context,
            english: unverified == 1
                ? 'Couldn’t check 1 download. Open the list and try again.'
                : 'Couldn’t check $unverified downloads. Open the list and try again.',
            arabic:
                'تعذّر التحقق من حالة $unverified من التنزيلات. افتح القائمة وحاول مجددًا.',
          ),
        );
      } else if (failed > 0 && canShowFeedback()) {
        final failedAction = action == 'pause' ? 'إيقاف' : 'إكمال';
        notifications.showError(
          appText(
            context,
            english:
                'Couldn’t ${action == 'pause' ? 'pause' : 'resume'} $failed ${failed == 1 ? 'download' : 'downloads'}. Try again from the download row.',
            arabic:
                'تعذّر $failedAction $failed من التنزيلات. حاول مجددًا من صف التنزيل.',
          ),
        );
      }
    } catch (error) {
      if (canShowFeedback())
        showDownloadActionError(context, notifications, error);
    }
  }

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _selectionOverlay.show();
    _tabs = TabController(length: 2, vsync: this);
    _tabs.addListener(_handleTabChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The app shell also retains an inactive Downloads branch.
    if (!TickerMode.valuesOf(context).enabled) _archivePlaybackVisit++;
  }

  void _handleTabChanged() {
    if (!mounted || _tabs.index == _tabIndex) return;
    setState(() {
      _tabIndex = _tabs.index;
      _archivePlaybackVisit++;
      _selection.clear();
    });
  }

  void _pruneHiddenArchiveExpansion(AsyncValue<List<DownloadItem>> downloads) {
    if (_tabIndex != 0 ||
        _expandedArchiveGroups.isEmpty ||
        downloads is! AsyncData<List<DownloadItem>> ||
        downloads.isLoading) {
      return;
    }
    // A group removed while the queue is visible must not reopen if it
    // later returns. Transient loading and errors are not removals.
    final missing = _expandedArchiveGroups.toSet();
    final keys = _ArchivePruneKeyMemo();
    for (final item in _visibleRowsFor(downloads.value)) {
      if (item.status != TaskStatus.complete) continue;
      final key = _archiveGroupKey(item, pruneMemo: keys);
      // Adjacent rows in the same archive group cannot remove anything
      // else from this shrinking set. Still read each row's current fields.
      if (keys.reused) continue;
      missing.remove(key);
      if (missing.isEmpty) return;
    }
    _expandedArchiveGroups.removeAll(missing);
  }

  Widget _loadFailure(
    AsyncValue<List<DownloadItem>> failed,
    AppLocalizations l10n, {
    required bool archive,
  }) {
    final pane = archive ? 1 : 0;
    return _DownloadsEmptyState(
      icon: Icons.error_outline_rounded,
      message: archive
          ? appText(
              context,
              english: 'Couldn’t load completed downloads',
              arabic: 'تعذر عرض التنزيلات المكتملة',
            )
          : appText(
              context,
              english: 'Couldn’t load downloads',
              arabic: 'تعذر عرض قائمة التنزيلات',
            ),
      announce: _tabIndex == pane && _inForeground,
      action: FilledButton.tonalIcon(
        icon: const Icon(Icons.refresh_rounded),
        label: Text(l10n.retry),
        // Re-read the failed listing, never a different pane, a newer
        // operation or an individual transfer.
        onPressed: () {
          if (!_inForeground ||
              _tabIndex != pane ||
              !identical(ref.read(downloadsProvider), failed)) {
            return;
          }
          ref.invalidate(downloadsProvider);
        },
      ),
    );
  }

  Widget _buildSelectionBar({
    required List<DownloadItem> selected,
    required List<DownloadItem> currentDownloads,
    required bool canPause,
    required bool canResume,
    required bool compact,
  }) => BatchSelectionDock(
    key: const ValueKey('downloads-selection-bar'),
    keyPrefix: 'downloads',
    count: selected.length,
    allSelected: selected.length == currentDownloads.length,
    compact: compact,
    onClear: () {
      if (_ownsSelection(selected)) setState(_selection.clear);
    },
    onSelectAll: () {
      if (_ownsSelection(selected)) _toggleGroupSelection(currentDownloads);
    },
    onDelete: _bulkInFlight
        ? null
        : () => _bulkAction(selected, 'delete', selectedOnly: true),
    middleActions: [
      if (_tabIndex == 0) ...[
        const SizedBox(width: 6),
        Expanded(
          child: _buildSelectionTransferButton(
            onPressed: _bulkInFlight || !canPause
                ? null
                : () => _bulkAction(selected, 'pause', selectedOnly: true),
            icon: const Icon(Icons.pause_rounded, size: 19),
            label: appText(context, english: 'Pause', arabic: 'إيقاف'),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: _buildSelectionTransferButton(
            onPressed: _bulkInFlight || !canResume
                ? null
                : () => _bulkAction(selected, 'resume', selectedOnly: true),
            icon: const Icon(Icons.play_arrow_rounded, size: 19),
            label: appText(context, english: 'Resume', arabic: 'إكمال'),
          ),
        ),
      ],
    ],
  );

  static FilledButton _buildSelectionTransferButton({
    required VoidCallback? onPressed,
    required Icon icon,
    required String label,
  }) => FilledButton.tonalIcon(
    style: FilledButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      minimumSize: const Size(0, 48),
    ),
    onPressed: onPressed,
    icon: icon,
    label: FittedBox(fit: BoxFit.scaleDown, child: Text(label)),
  );

  Widget _buildQueueHeader({
    required List<DownloadItem> active,
    required List<DownloadItem> controllable,
    required bool showBulk,
    required bool allPaused,
    required bool scrolls,
  }) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: scrolls ? 0 : 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showBulk)
            Padding(
              padding: const EdgeInsets.only(top: 12, bottom: 6),
              child: Directionality(
                textDirection: TextDirection.rtl,
                child: Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        key: const ValueKey('downloads-delete-all'),
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.red.shade700,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor: Colors.red.shade700,
                          disabledForegroundColor: Colors.white70,
                        ),
                        onPressed: _bulkInFlight
                            ? null
                            : () => _bulkAction(active, 'delete'),
                        icon: const Icon(Icons.delete_outline_rounded),
                        label: Text(
                          appText(
                            context,
                            english: 'Delete all',
                            arabic: 'حذف الكل',
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.tonalIcon(
                        key: const ValueKey('downloads-pause-resume-all'),
                        onPressed: _bulkInFlight || controllable.isEmpty
                            ? null
                            : () => _bulkAction(
                                controllable,
                                allPaused ? 'resume' : 'pause',
                              ),
                        icon: Icon(
                          allPaused
                              ? Icons.play_arrow_rounded
                              : Icons.pause_rounded,
                        ),
                        label: Text(
                          allPaused
                              ? appText(
                                  context,
                                  english: 'Resume all',
                                  arabic: 'إكمال الكل',
                                )
                              : appText(
                                  context,
                                  english: 'Pause all',
                                  arabic: 'إيقاف الكل',
                                ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _selectionFocus.dispose();
    _tabs.removeListener(_handleTabChanged);
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final downloadsAsync = ref.watch(downloadsProvider);
    if (_tabIndex == 0 && _expandedArchiveGroups.isNotEmpty) {
      ref.listen(downloadsProvider, (_, next) {
        _pruneHiddenArchiveExpansion(next);
      });
    }
    final l10n = AppLocalizations.of(context)!;

    // Keep local completed rows available through refreshes and transport errors.
    final (
      :active,
      :completed,
      :controllableActive,
      :allPaused,
      :hasUniqueTaskIds,
    ) = _paneRowsFor(
      downloadsAsync,
    );
    // Previous values can survive an error/refresh in Riverpod. The active
    // pane is then a recovery/loading state: do not target its hidden rows
    // with destructive controls. The completed archive remains usable.
    final activeRowsVisible =
        downloadsAsync.hasValue &&
        !downloadsAsync.isLoading &&
        !downloadsAsync.hasError;
    final currentDownloads = _tabIndex != 0
        ? completed
        : activeRowsVisible
        ? active
        : const <DownloadItem>[];
    final selected = _selection.isEmpty
        ? const <DownloadItem>[]
        : _tabIndex != 0 && hasUniqueTaskIds
        ? _selectedFromUniqueRows(currentDownloads)
        : currentDownloads.where(_isSelected).toList();
    final currentSelectedIds = selected.isEmpty
        ? const <String>{}
        : selected.map((item) => item.id).toSet();
    // A row that left this tab must not be silently selected if it comes back.
    // Only prune against authoritative data, not a transient loading/error pane.
    if (downloadsAsync is AsyncData<List<DownloadItem>> &&
        !downloadsAsync.isLoading &&
        selected.length != _selection.length) {
      _selection.removeWhere((id, _) => !currentSelectedIds.contains(id));
    }
    final canPause = selected.any((item) => _canPauseDownload(item.status));
    final canResume = selected.any((item) => item.status == TaskStatus.paused);
    // RTL only for the tab strip + pager swipe (like المواسم). Each
    // pane is LTR so cards stay poster-left — do not mirror the page.
    final activePage = TickerMode.valuesOf(context).enabled;

    Widget activePane({required bool scrollHeader}) {
      final header = _buildQueueHeader(
        active: active,
        controllable: controllableActive,
        showBulk:
            activeRowsVisible &&
            active.isNotEmpty &&
            currentSelectedIds.isEmpty,
        allPaused: allPaused,
        scrolls: scrollHeader,
      );
      return Column(
        children: [
          if (scrollHeader) const SizedBox.shrink() else header,
          Expanded(
            child: downloadsAsync.when(
              skipLoadingOnRefresh: false,
              skipLoadingOnReload: false,
              data: (_) => _ActiveDownloadsList(
                items: active,
                emptyMessage: l10n.noDownloadsYet,
                selectedIds: currentSelectedIds,
                pendingControls: _pendingQueueControls,
                onToggleSelection: _toggleSelected,
                header: scrollHeader ? header : null,
              ),
              loading: () => const Center(child: AppLoadingIndicator()),
              error: (_, _) =>
                  _loadFailure(downloadsAsync, l10n, archive: false),
            ),
          ),
        ],
      );
    }

    // Keyboard motion changes the available height every frame. Reuse the
    // pane while the header stays in the same place. A queue, selection or
    // locale update creates fresh configurations; no row or scroll state is
    // cached here.
    late final fixedHeaderQueue = activePane(scrollHeader: false);
    late final scrollingHeaderQueue = activePane(scrollHeader: true);
    final portal = OverlayPortal(
      overlayLocation: OverlayChildLocation.rootOverlay,
      controller: _selectionOverlay,
      overlayChildBuilder: (context) => selected.isEmpty || !activePage
          ? const SizedBox.shrink()
          : Positioned(
              left: 12,
              right: 12,
              bottom: 8,
              // Use device safe insets, without the shell's reserved dock space.
              child: MediaQuery.fromView(
                view: View.of(context),
                child: _buildSelectionBar(
                  selected: selected,
                  currentDownloads: currentDownloads,
                  canPause: canPause,
                  canResume: canResume,
                  compact: useCompactBatchSelectionDock(context),
                ),
              ),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: widget.headerPadding,
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: Row(
                children: [
                  Expanded(child: _tabStrip),
                  // The side menu's button, in the corner it comes from.
                  const AppSideMenuButton(
                    padding: EdgeInsetsDirectional.only(start: 4, end: 12),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: TabBarView(
                controller: _tabs,
                children: [
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        // On short panes, two large-type toolbar rows can
                        // consume the entire list. Give them one scroll with
                        // the cards instead of reducing type or hit targets.
                        final scrollHeader =
                            activeRowsVisible &&
                            active.isNotEmpty &&
                            constraints.maxHeight <
                                6 * kMinInteractiveDimension &&
                            MediaQuery.textScalerOf(context).scale(14) >= 28;
                        return scrollHeader
                            ? scrollingHeaderQueue
                            : fixedHeaderQueue;
                      },
                    ),
                  ),
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: completed.isEmpty && downloadsAsync.isLoading
                        ? const Center(
                            child: AppLoadingIndicator(
                              key: ValueKey('downloads-archive-loading'),
                            ),
                          )
                        : completed.isEmpty && downloadsAsync.hasError
                        ? _loadFailure(downloadsAsync, l10n, archive: true)
                        : _CompletedDownloadsList(
                            items: completed,
                            emptyMessage: l10n.noCompletedDownloadsYet,
                            selectedIds: currentSelectedIds,
                            expandedGroups: _expandedArchiveGroups,
                            onToggleSelection: _toggleSelected,
                            onToggleGroupSelection:
                                _toggleArchiveGroupSelection,
                          ),
                  ),
                ],
              ),
            ),
          ),
          // Reserve room so the last download can scroll clear of the controls.
          if (selected.isNotEmpty)
            Builder(
              builder: (context) => SizedBox(
                height: useCompactBatchSelectionDock(context) ? 100 : 148,
              ),
            ),
        ],
      ),
    );
    return Focus(
      focusNode: _selectionFocus,
      skipTraversal: true,
      includeSemantics: false,
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape &&
            activePage &&
            selected.isNotEmpty) {
          setState(_selection.clear);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: PopScope<Object?>(
        canPop: !activePage || selected.isEmpty,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && activePage && selected.isNotEmpty && mounted) {
            setState(_selection.clear);
          }
        },
        child: portal,
      ),
    );
  }
}

/// Keep the normal two equal-width tabs until larger text needs tighter
/// spacing or a taller line. Even with oversized fallback glyphs, both
/// actions must stay reachable without first discovering a horizontal scroll.
/// The header is independent of transfer updates.
class _DownloadTabs extends StatelessWidget {
  const _DownloadTabs({required this.controller});

  final TabController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final scaler = MediaQuery.textScalerOf(context);
    final style = theme.tabBarTheme.labelStyle ?? theme.textTheme.titleSmall;
    final labels = [l10n.downloads, l10n.downloadsTabCompleted];
    var width = 0.0;
    var height = 0.0;
    for (final label in labels) {
      final text = TextPainter(
        text: TextSpan(text: label, style: style),
        textDirection: TextDirection.rtl,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      if (text.width > width) width = text.width;
      if (text.height > height) height = text.height;
      text.dispose();
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final cell = constraints.maxWidth / labels.length;
        final compact = cell < width + 32;
        return libraryTabStrip(
          context,
          FilterStyleTabBar(
            controller: controller,
            isScrollable: false,
            labelPadding: compact
                ? const EdgeInsets.symmetric(horizontal: 4)
                : null,
            tabs: height <= 46 && cell >= width + 8
                ? [
                    FilterStyleTab(label: l10n.downloads),
                    FilterStyleTab(label: l10n.downloadsTabCompleted),
                  ]
                : [
                    for (final label in labels)
                      Tab(
                        height: height > 46 ? height + 6 : null,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(label, maxLines: 1),
                        ),
                      ),
                  ],
          ),
        );
      },
    );
  }
}

/// Formats per-download throughput like "497 KB/s" / "1.8 MB/s",
/// returning "--" while the speed is unknown.
String formatDownloadSpeed(double bytesPerSecond) {
  if (!bytesPerSecond.isFinite || bytesPerSecond < 0) return '--';
  if (bytesPerSecond == 0) return '0 KB/s';
  final kiloBytes = bytesPerSecond / 1000;
  if (kiloBytes < 1000) return '${kiloBytes.round()} KB/s';
  return '${(kiloBytes / 1000).toStringAsFixed(1)} MB/s';
}

/// Formats estimated remaining download time compactly for active cards,
/// returning "--" when no positive estimate is available.
String formatDownloadRemainingTime(
  Duration remaining, {
  required bool english,
}) {
  if (remaining <= Duration.zero) return '--';
  final totalSeconds = remaining.inSeconds;
  if (totalSeconds <= 0) return '--';
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  if (hours > 0) {
    if (english) return minutes == 0 ? '${hours}h' : '${hours}h ${minutes}m';
    return minutes == 0 ? '$hours س' : '$hours س $minutes د';
  }
  if (minutes > 0) {
    if (english) {
      return seconds == 0 ? '${minutes}m' : '${minutes}m ${seconds}s';
    }
    return seconds == 0 ? '$minutes د' : '$minutes د $seconds ث';
  }
  return english ? '${seconds}s' : '$seconds ث';
}

class _DownloadsEmptyState extends StatelessWidget {
  const _DownloadsEmptyState({
    required this.message,
    this.icon = Icons.download_for_offline_outlined,
    this.announce = false,
    this.action,
  });

  final String message;
  final IconData icon;
  final bool announce;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 64,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 16),
            Semantics(
              liveRegion: announce,
              child: Text(
                message,
                textDirection: action == null
                    ? null
                    : appUsesEnglish(context)
                    ? TextDirection.ltr
                    : TextDirection.rtl,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyLarge,
              ),
            ),
            if (action != null) ...[const SizedBox(height: 12), action!],
          ],
        ),
      ),
    );
  }
}

class _ActiveDownloadsList extends StatefulWidget {
  const _ActiveDownloadsList({
    required this.items,
    required this.emptyMessage,
    required this.selectedIds,
    required this.pendingControls,
    required this.onToggleSelection,
    this.header,
  });

  final List<DownloadItem> items;
  final String emptyMessage;
  final Set<String> selectedIds;
  final Set<_QueueControlKey> pendingControls;
  final bool Function(DownloadItem) onToggleSelection;
  final Widget? header;

  @override
  State<_ActiveDownloadsList> createState() => _ActiveDownloadsListState();
}

/// A single delegate's lazy lookup, indexed without the optional header.
/// Only the owned pane snapshot with ordinary immutable task identities can
/// share the already-built table with another delegate of the same list.
class _ActiveDownloadIndexes {
  _ActiveDownloadIndexes(this.rows);

  final List<DownloadItem> rows;
  Map<String, int>? _byId;
  bool _ordinary = true;

  bool reusableFor(List<DownloadItem> next) =>
      identical(rows, next) && _byId != null && _ordinary;

  int? find(String id) {
    var indexes = _byId;
    if (indexes == null) {
      indexes = <String, int>{};
      for (var i = 0; i < rows.length; i++) {
        final row = rows[i];
        // Preserve the original map's last position for a repeated key.
        indexes[row.id] = i;
        if (row.runtimeType != DownloadItem) _ordinary = false;
      }
      _byId = indexes;
    }
    return indexes[id];
  }
}

class _ActiveDownloadsListState extends State<_ActiveDownloadsList> {
  _ActiveDownloadIndexes? _indexes;

  @override
  Widget build(BuildContext context) {
    // Capture the exact widget for this delegate, including its callbacks and
    // header. A later instance must not alter an older delegate's indices.
    final config = widget;
    final items = config.items;
    if (items.isEmpty) {
      _indexes = null;
      return _DownloadsEmptyState(message: config.emptyMessage);
    }

    final header = config.header;
    final rowStart = header == null ? 0 : 1;
    final previous = _indexes;
    final rowIndices = previous != null && previous.reusableFor(items)
        ? previous
        : _ActiveDownloadIndexes(items);
    _indexes = rowIndices;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: ListView.separated(
        key: const PageStorageKey('downloads-active-scroll'),
        padding: EdgeInsets.fromLTRB(16, header == null ? 16 : 0, 16, 100),
        itemCount: items.length + rowStart,
        findItemIndexCallback: (key) {
          if (key is! ValueKey<String>) return null;
          final index = rowIndices.find(key.value);
          return index == null ? null : index + rowStart;
        },
        separatorBuilder: (context, index) => const SizedBox(height: 16),
        itemBuilder: (context, index) {
          if (header != null && index == 0) return header;
          final download = items[index - rowStart];
          return _ActiveDownloadRow(
            key: ValueKey(download.id),
            item: download,
            selecting: config.selectedIds.isNotEmpty,
            selected: config.selectedIds.contains(download.id),
            controlInFlight:
                config.pendingControls.isNotEmpty &&
                config.pendingControls.contains(_queueControlKey(download)),
            onToggleSelection: config.onToggleSelection,
          );
        },
      ),
    );
  }
}

// A transfer update replaces only the changed DownloadItem. Keep unaffected
// mounted rows' tile configurations stable; each tile still watches its own
// projected progress and inherited settings independently.
class _ActiveDownloadRow extends StatefulWidget {
  const _ActiveDownloadRow({
    super.key,
    required this.item,
    required this.selecting,
    required this.selected,
    required this.controlInFlight,
    required this.onToggleSelection,
  });

  final DownloadItem item;
  final bool selecting;
  final bool selected;
  final bool controlInFlight;
  final bool Function(DownloadItem) onToggleSelection;

  @override
  State<_ActiveDownloadRow> createState() => _ActiveDownloadRowState();
}

class _ActiveDownloadRowState extends State<_ActiveDownloadRow> {
  late Widget _tile = _buildTile();

  @override
  void didUpdateWidget(covariant _ActiveDownloadRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.item, widget.item) ||
        oldWidget.selecting != widget.selecting ||
        oldWidget.selected != widget.selected ||
        oldWidget.controlInFlight != widget.controlInFlight) {
      _tile = _buildTile();
    }
  }

  Widget _buildTile() => _DownloadItemTile(
    item: widget.item,
    selecting: widget.selecting,
    selected: widget.selected,
    controlInFlight: widget.controlInFlight,
    onToggleSelection: _toggleSelection,
  );

  bool _toggleSelection() => widget.onToggleSelection(widget.item);

  @override
  Widget build(BuildContext context) => _tile;
}

const _largeDownloadGroupLimit = 64;

typedef _ArchivePosition = (String, String?);

// Shared by the series and its visible (possibly virtualized) downloads.
class _ArchiveDeleteGuard extends ValueNotifier<bool> {
  _ArchiveDeleteGuard() : super(false);

  // Leaf actions observe actual single-file removal, not its confirmation.
  // Canceling the dialog must return focus to the unchanged opener.
  late final singleRemovalPending = ValueNotifier(false);
}

// Retain one scalar group only during an exact pruning pass. Neither the
// model nor a possibly stale group key survives the next publication.
final class _ArchivePruneKeyMemo {
  DownloadMediaKind? _kind;
  String? _source;
  String? _mediaIdentity;
  String? _key;
  bool reused = false;

  String keyFor(DownloadMediaKind kind, String source, String mediaIdentity) {
    final previous = _key;
    if (previous != null &&
        _kind == kind &&
        _source == source &&
        _mediaIdentity == mediaIdentity) {
      reused = true;
      return previous;
    }
    reused = false;
    _kind = kind;
    _source = source;
    _mediaIdentity = mediaIdentity;
    return _key = '${kind.name}:$source:$mediaIdentity';
  }
}

String _archiveGroupKey(DownloadItem item, {_ArchivePruneKeyMemo? pruneMemo}) {
  final mediaIdentity =
      downloadTmdbIdentity(item.item) ??
      (item.item.url.trim().isNotEmpty
          ? item.item.url.trim()
          : item.item.title);
  final source = item.mediaKind == DownloadMediaKind.videoEpisode
      ? downloadProviderScopeV2(item.item.provider) ?? ''
      : '';
  final kind = item.mediaKind;
  return pruneMemo == null
      ? '${kind.name}:$source:$mediaIdentity'
      : pruneMemo.keyFor(kind, source, mediaIdentity);
}

class _CompletedDownloadsList extends ConsumerStatefulWidget {
  const _CompletedDownloadsList({
    required this.items,
    required this.emptyMessage,
    required this.selectedIds,
    required this.expandedGroups,
    required this.onToggleSelection,
    required this.onToggleGroupSelection,
  });

  final List<DownloadItem> items;
  final String emptyMessage;
  final Set<String> selectedIds;
  final Set<String> expandedGroups;
  final bool Function(DownloadItem) onToggleSelection;
  final bool Function(List<DownloadItem>) onToggleGroupSelection;

  @override
  ConsumerState<_CompletedDownloadsList> createState() =>
      _CompletedDownloadsListState();
}

class _CompletedDownloadsListState
    extends ConsumerState<_CompletedDownloadsList> {
  late List<MapEntry<String, List<DownloadItem>>> _groups;
  Widget? _listPane;
  Set<String> get _expandedGroups => widget.expandedGroups;
  Set<String> _largeGroups = const {};
  final _largeGuards = <String, _ArchiveDeleteGuard>{};
  final _orderedLarge =
      <String, (List<DownloadItem>, bool, List<DownloadItem>)>{};
  bool? _largeAscending;
  bool _hasLarge = false;

  @override
  void initState() {
    super.initState();
    _groupRows();
  }

  @override
  void didUpdateWidget(covariant _CompletedDownloadsList oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Committed rows keep their identity on another transfer's progress tick.
    // Rebuild the groups only for a genuinely new completed snapshot.
    if (!listEquals(oldWidget.items, widget.items)) {
      _groupRows();
    } else if (!setEquals(oldWidget.selectedIds, widget.selectedIds) ||
        oldWidget.onToggleSelection != widget.onToggleSelection ||
        oldWidget.onToggleGroupSelection != widget.onToggleGroupSelection) {
      _listPane = null;
    }
  }

  void _groupRows() {
    final grouped = <String, List<DownloadItem>>{};
    for (final item in widget.items) {
      grouped.putIfAbsent(_archiveGroupKey(item), () => []).add(item);
    }
    _groups = grouped.entries.toList(growable: false);
    final visible = grouped.keys.toSet();
    _expandedGroups.retainAll(visible);
    final large = {
      for (final entry in _groups)
        if (entry.value.length > _largeDownloadGroupLimit ||
            (_largeGroups.contains(entry.key) &&
                _expandedGroups.contains(entry.key)))
          entry.key,
    };
    _largeGroups = large;
    _hasLarge = large.isNotEmpty;
    _largeGuards.removeWhere((key, _) => !large.contains(key));
    _orderedLarge.clear();
    _listPane = null;
  }

  @override
  Widget build(BuildContext context) {
    if (_groups.isEmpty) {
      return _DownloadsEmptyState(message: widget.emptyMessage);
    }
    // A new sliver builder recreates every opened group's episode cards.
    // Keep this one config through unrelated active-transfer updates.
    final ascending = !_largeGroups.any(_expandedGroups.contains)
        ? null
        : ref.watch(episodeSortAscendingProvider);
    if (_largeAscending != ascending) {
      _largeAscending = ascending;
      _listPane = null;
    }
    return _listPane ??= _hasLarge ? _buildLazyArchive() : _buildListPane();
  }

  List<DownloadItem> _largeRows(String key, List<DownloadItem> input) {
    if (!_largeGroups.contains(key) || !_expandedGroups.contains(key))
      return const [];
    final ascending = _largeAscending ?? true;
    final previous = _orderedLarge[key];
    if (previous != null &&
        identical(previous.$1, input) &&
        previous.$2 == ascending) {
      return previous.$3;
    }
    final items = _orderArchiveRows(
      input,
      isManga: input.first.mediaKind == DownloadMediaKind.mangaChapter,
      ascending: ascending,
    );
    _orderedLarge[key] = (input, ascending, items);
    return items;
  }

  void _rememberExpansion(String key, bool expanded) {
    if (!mounted) return;
    void remember() {
      if (expanded) {
        _expandedGroups.add(key);
      } else {
        _expandedGroups.remove(key);
        _orderedLarge.remove(key);
      }
    }

    if (_largeGroups.contains(key)) {
      setState(() {
        remember();
        _listPane = null;
      });
    } else {
      remember();
    }
  }

  Widget _buildLazyArchive() {
    var childCount = 0;
    final spans =
        <
          ({
            int start,
            String key,
            List<DownloadItem> items,
            List<DownloadItem> open,
          })
        >[];
    final spanByKey = <String, int>{};
    for (final entry in _groups) {
      final open = _largeRows(entry.key, entry.value);
      spanByKey[entry.key] = spans.length;
      spans.add((
        start: childCount,
        key: entry.key,
        items: entry.value,
        open: open,
      ));
      childCount += 2 + open.length;
    }
    final selectedIds = widget.selectedIds;
    return ListView.builder(
      key: const PageStorageKey('downloads-completed-scroll'),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
      itemCount: childCount - 1,
      findChildIndexCallback: (key) {
        if (key is ValueKey<String>) {
          final index = spanByKey[key.value];
          return index == null ? null : spans[index].start;
        }
        if (key is! ValueKey<_ArchivePosition>) return null;
        final (group, id) = key.value;
        final i = spanByKey[group];
        if (i == null) return null;
        final span = spans[i];
        if (id == null) return span.start;
        final row = span.open.indexWhere((item) => item.id == id);
        return row < 0 ? null : span.start + row + 1;
      },
      itemBuilder: (context, index) {
        var low = 0;
        var high = spans.length - 1;
        while (low < high) {
          final mid = (low + high + 1) ~/ 2;
          if (spans[mid].start <= index) {
            low = mid;
          } else {
            high = mid - 1;
          }
        }
        final span = spans[low];
        final entry = index - span.start;
        final large = _largeGroups.contains(span.key);
        final guard = large
            ? _largeGuards.putIfAbsent(span.key, _ArchiveDeleteGuard.new)
            : null;
        if (entry == 0) {
          return _GroupedDownloadTile(
            key: ValueKey(span.key),
            items: span.items,
            selectedIds: selectedIds,
            onToggleSelection: widget.onToggleSelection,
            onToggleGroupSelection: widget.onToggleGroupSelection,
            deleteGuard: guard,
            outerExpanded: _expandedGroups.contains(span.key),
            usesOuterRows: large,
            onOuterExpansion: (expanded) =>
                _rememberExpansion(span.key, expanded),
          );
        }
        if (entry > span.open.length) return const SizedBox(height: 16);
        final item = span.open[entry - 1];
        return _ArchiveDownloadRow(
          key: ValueKey<_ArchivePosition>((span.key, item.id)),
          item: item,
          isFirst: entry == 1,
          isLast: entry == span.open.length,
          selectedIds: selectedIds,
          onToggleSelection: widget.onToggleSelection,
          // Use the full ordered group, not just what's alive on screen.
          albums: span.open,
          episodeSource: span.items,
          deleteGuard: guard!,
          detached: true,
        );
      },
    );
  }

  Widget _buildListPane() {
    final groups = _groups;
    final selectedIds = widget.selectedIds;
    final onToggleSelection = widget.onToggleSelection;
    final onToggleGroupSelection = widget.onToggleGroupSelection;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: ListView.separated(
        key: const PageStorageKey('downloads-completed-scroll'),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
        itemCount: groups.length,
        findItemIndexCallback: (key) {
          if (key is! ValueKey<String>) return null;
          final index = groups.indexWhere((group) => group.key == key.value);
          return index < 0 ? null : index;
        },
        separatorBuilder: (context, index) => const SizedBox(height: 16),
        itemBuilder: (context, index) {
          final group = groups[index];
          return _GroupedDownloadTile(
            key: ValueKey(group.key),
            items: group.value,
            selectedIds: selectedIds,
            onToggleSelection: onToggleSelection,
            onToggleGroupSelection: onToggleGroupSelection,
            outerExpanded: _expandedGroups.contains(group.key),
            onOuterExpansion: (expanded) =>
                _rememberExpansion(group.key, expanded),
          );
        },
      ),
    );
  }
}

class _GroupedDownloadTile extends ConsumerStatefulWidget {
  final List<DownloadItem> items;
  final Set<String> selectedIds;
  final bool Function(DownloadItem) onToggleSelection;
  final bool Function(List<DownloadItem>) onToggleGroupSelection;
  final _ArchiveDeleteGuard? deleteGuard;
  final bool outerExpanded;
  final bool usesOuterRows;
  final ValueChanged<bool>? onOuterExpansion;

  const _GroupedDownloadTile({
    super.key,
    required this.items,
    required this.selectedIds,
    required this.onToggleSelection,
    required this.onToggleGroupSelection,
    this.deleteGuard,
    this.outerExpanded = false,
    this.usesOuterRows = false,
    this.onOuterExpansion,
  });

  @override
  ConsumerState<_GroupedDownloadTile> createState() =>
      _GroupedDownloadTileState();
}

class _GroupedDownloadTileState extends ConsumerState<_GroupedDownloadTile> {
  late Future<File?> _poster;
  late Future<bool> _showNetworkFallback;
  String? _remotePosterUrl;
  int _artworkGeneration = 0;
  Widget? _posterWidget;
  (String?, Color)? _posterInputs;
  final _ownDeleteGuard = _ArchiveDeleteGuard();
  final _expansionStorage = PageStorageBucket();
  final _deleteButtonFocus = FocusNode(debugLabel: 'Archive group action');
  _ArchiveDeleteGuard get _deleteGuard => widget.deleteGuard ?? _ownDeleteGuard;
  List<DownloadItem> get items => widget.items;

  String _artworkId(DownloadItem item) {
    final logical = item.logicalId?.trim() ?? '';
    return logical.isEmpty ? item.id : logical;
  }

  String _posterKey(List<DownloadItem> values) => values
      .map(
        (item) =>
            '${_artworkId(item)}:${item.artworkMetadataVerified}:${item.item.posterUrl}',
      )
      .join('|');

  @override
  void initState() {
    super.initState();
    _startPosterLookup();
  }

  @override
  void didUpdateWidget(covariant _GroupedDownloadTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.items, items) &&
        _posterKey(oldWidget.items) != _posterKey(items)) {
      _startPosterLookup();
    }
  }

  @override
  void dispose() {
    _deleteButtonFocus.dispose();
    super.dispose();
  }

  void _startPosterLookup() {
    _posterWidget = null;
    final generation = ++_artworkGeneration;
    bool current() => mounted && generation == _artworkGeneration;
    final input = items;
    _remotePosterUrl = AppImageFallbacks.poster(input.first.item.posterUrl);
    if (_remotePosterUrl == null) {
      for (final item in input.skip(1)) {
        if (!item.artworkMetadataVerified) continue;
        _remotePosterUrl = AppImageFallbacks.poster(item.item.posterUrl);
        if (_remotePosterUrl != null) break;
      }
    }
    final local = firstExistingDownloadedPosterArtwork(input.map(_artworkId));
    _poster = local.then(
      (saved) => saved ?? (current() ? _restorePoster(input, current) : null),
    );
    // A retained poster should not start a second disk/network image decode.
    // Bound the grace period so slow storage or a very large group cannot hold
    // up the ordinary remote fallback.
    _showNetworkFallback = _remotePosterUrl == null
        ? Future.value(false)
        : local
              .then((saved) => saved == null)
              .timeout(const Duration(milliseconds: 60), onTimeout: () => true);
  }

  Future<File?> _restorePoster(
    List<DownloadItem> input,
    bool Function() current,
  ) async {
    for (final item in input) {
      if (!current()) return null;
      if (!item.artworkMetadataVerified) continue;
      final saved = await ensureDownloadedPosterArtwork(
        logicalId: _artworkId(item),
        posterUrl: item.item.posterUrl,
      );
      if (saved != null) return saved;
    }
    return null;
  }

  Widget _posterFor(String? rawUrl, Color dividerColor) {
    final inputs = (rawUrl, dividerColor);
    final previous = _posterWidget;
    if (previous != null && _posterInputs == inputs) return previous;
    _posterInputs = inputs;

    Widget placeholder() => Container(
      width: 80,
      height: 120,
      color: dividerColor,
      child: Icon(
        items.first.mediaKind == DownloadMediaKind.mangaChapter
            ? Icons.menu_book_outlined
            : Icons.movie_outlined,
      ),
    );

    final url = AppImageFallbacks.poster(rawUrl);
    final poster = _poster;
    final showNetworkFallback = _showNetworkFallback;
    // Keep the mounted image builders out of selection and transfer updates.
    // ArtworkDecode still owns its quality and device pixel ratio dependencies.
    return _posterWidget = ClipRRect(
      borderRadius: BorderRadius.circular(LayoutConstants.radiusMd),
      child: ArtworkDecode(
        paintedWidth: 80,
        sizeHighQualityToDisplay: true,
        builder: (BuildContext context, int? decodeWidth) =>
            FutureBuilder<File?>(
              key: ObjectKey(poster),
              future: poster,
              builder: (context, snapshot) {
                final remote = url;
                Widget fallback() => remote == null
                    ? placeholder()
                    : _downloadNetworkPoster(remote, decodeWidth, placeholder);
                final saved = snapshot.data;
                if (saved != null) {
                  return Image(
                    image: downloadedArtworkImage(saved, decodeWidth),
                    width: 80,
                    height: 120,
                    fit: BoxFit.cover,
                    filterQuality: FilterQuality.medium,
                    errorBuilder: (_, _, _) => fallback(),
                  );
                }
                if (remote == null) return placeholder();
                return FutureBuilder<bool>(
                  future: showNetworkFallback,
                  builder: (context, allowed) =>
                      allowed.data != true ? placeholder() : fallback(),
                );
              },
            ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final largeType = MediaQuery.textScalerOf(context).scale(14) > 18;
    final firstItem = items.first;
    final selecting = widget.selectedIds.isNotEmpty;
    final anySelected = items.any(
      (item) => widget.selectedIds.contains(item.id),
    );
    final allSelected = items.every(
      (item) => widget.selectedIds.contains(item.id),
    );
    final isManga = firstItem.mediaKind == DownloadMediaKind.mangaChapter;
    final english = appUsesEnglish(context);

    final title = Text(
      catalogDisplayTitle(context, firstItem.item),
      style: theme.textTheme.titleMedium?.copyWith(
        fontWeight: FontWeight.bold,
        color: theme.colorScheme.primary,
      ),
      maxLines: largeType ? null : 2,
      overflow: largeType ? TextOverflow.clip : TextOverflow.ellipsis,
    );
    final count = Row(
      children: [
        Icon(
          Icons.library_books_rounded,
          size: 14,
          color: theme.colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            completedDownloadUnitCountLabel(
              kind: firstItem.mediaKind,
              count: items.length,
              english: english,
            ),
            // The poster stays on the left, but the count's number and noun
            // follow the app language rather than the card's physical order.
            textDirection: english ? TextDirection.ltr : TextDirection.rtl,
            textAlign: TextAlign.left,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
    final summary = Row(
      textDirection: TextDirection.ltr,
      children: [
        _posterFor(_remotePosterUrl, theme.dividerColor),
        const SizedBox(width: LayoutConstants.spacingMd),
        if (largeType)
          const Spacer()
        else
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [title, const SizedBox(height: 4), count],
            ),
          ),
        const SizedBox(width: LayoutConstants.spacingSm),
        ValueListenableBuilder<bool>(
          valueListenable: _deleteGuard,
          builder: (_, busy, _) => IconButton(
            focusNode: _deleteButtonFocus,
            tooltip: selecting
                ? allSelected
                      ? appText(
                          context,
                          english: 'Deselect group',
                          arabic: 'إلغاء تحديد المجموعة',
                        )
                      : appText(
                          context,
                          english: 'Select group',
                          arabic: 'تحديد المجموعة',
                        )
                : appText(
                    context,
                    english: 'Delete downloads for ${firstItem.item.title}',
                    arabic: 'حذف تنزيلات ${firstItem.item.title}',
                  ),
            icon: Icon(
              selecting
                  ? allSelected
                        ? Icons.check_circle_rounded
                        : anySelected
                        ? Icons.remove_circle_outline_rounded
                        : Icons.radio_button_unchecked_rounded
                  : Icons.delete_outline_rounded,
            ),
            onPressed: widget.selectedIds.isNotEmpty
                ? () => widget.onToggleGroupSelection(items)
                : busy
                ? null
                : () => _confirmDeleteAll(context, ref),
            color: selecting
                ? theme.colorScheme.primary
                : theme.colorScheme.error.withValues(alpha: 0.8),
            visualDensity: VisualDensity.standard,
            constraints: const BoxConstraints(
              minWidth: kMinInteractiveDimension,
              minHeight: kMinInteractiveDimension,
            ),
          ),
        ),
      ],
    );

    final card = Card(
      margin: EdgeInsets.zero,
      color: anySelected
          ? theme.colorScheme.primary.withValues(alpha: 0.24)
          : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.2),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(LayoutConstants.radiusXl),
        side: BorderSide(
          color: anySelected
              ? theme.colorScheme.primary
              : theme.dividerColor.withValues(alpha: 0.5),
          width: anySelected ? 2 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        initiallyExpanded: widget.outerExpanded,
        onExpansionChanged: widget.onOuterExpansion,
        shape: const Border(),
        collapsedShape: const Border(),
        backgroundColor: Colors.transparent,
        collapsedBackgroundColor: Colors.transparent,
        tilePadding: const EdgeInsets.symmetric(
          horizontal: LayoutConstants.spacingMd,
          vertical: LayoutConstants.spacingXs,
        ),
        title: TouchLongPressDetector(
          behavior: HitTestBehavior.opaque,
          onLongPress: () => widget.onToggleGroupSelection(items),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Give enlarged metadata the whole header width instead of
              // splitting count words between the poster and action button.
              if (largeType) ...[
                title,
                const SizedBox(height: 4),
                count,
                const SizedBox(height: LayoutConstants.spacingSm),
              ],
              summary,
            ],
          ),
        ),
        children: widget.usesOuterRows
            ? const []
            : [
                _CompletedDownloadRows(
                  items: items,
                  isManga: isManga,
                  builder: (_, _, orderedItems) =>
                      _buildDownloadRows(orderedItems),
                ),
              ],
      ),
    );
    // The archive list owns expansion by group identity. Prevent Flutter's
    // implicit PageStorage entry from reviving a group that was removed.
    // Match the individual row's keyboard interaction at the group header.
    // Expanded rows' closer shortcuts still take precedence over this one.
    void toggleGroup() => widget.onToggleGroupSelection(items);
    return PageStorage(
      bucket: _expansionStorage,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.contextMenu): toggleGroup,
          const SingleActivator(LogicalKeyboardKey.f10, shift: true):
              toggleGroup,
        },
        child: card,
      ),
    );
  }

  Widget _buildDownloadRows(List<DownloadItem> orderedItems) => Column(
    children: [
      for (var index = 0; index < orderedItems.length; index++)
        _ArchiveDownloadRow(
          // Preserve row focus and actions when episode/chapter order changes.
          key: ValueKey<(String,)>((orderedItems[index].id,)),
          item: orderedItems[index],
          isFirst: index == 0,
          isLast: index == orderedItems.length - 1,
          selectedIds: widget.selectedIds,
          onToggleSelection: widget.onToggleSelection,
          albums: orderedItems,
          episodeSource: items,
          deleteGuard: _deleteGuard,
        ),
    ],
  );

  Future<void> _confirmDeleteAll(BuildContext context, WidgetRef ref) async {
    if (!mounted || !context.mounted) return;
    final guard = _deleteGuard;
    if (guard.value) return;
    final tab = context.findAncestorStateOfType<_DownloadsTabState>();
    if (tab == null || !tab._canStartArchiveDelete) return;
    final hadActionFocus = _deleteButtonFocus.hasPrimaryFocus;
    final originScope = hadActionFocus ? FocusScope.of(context) : null;
    final focusManager = FocusManager.instance;
    var restoreOnCancel = false;
    var restoreOnRefusal = false;
    var watchingRetryFocus = false;
    var retryFocusMoved = false;
    FocusNode? retryFallback;
    void observeRetryFocus() {
      final current = focusManager.primaryFocus;
      if (retryFallback == null) {
        // Ignore the dialog's focus until it returns to the underlying route.
        if (originScope?.hasFocus == true) retryFallback = current;
      } else if (!identical(retryFallback, current)) {
        retryFocusMoved = true;
      }
    }

    guard.value = true;
    final l10n = AppLocalizations.of(context)!;
    final selected = List<DownloadItem>.of(items);
    final origin = ModalRoute.of(context);
    final notifications = ref.read(notificationServiceProvider);
    try {
      final confirmed = await showConfirmDialog(
        context,
        title: selected.first.mediaKind == DownloadMediaKind.mangaChapter
            ? appText(
                context,
                english: 'Delete all chapters',
                arabic: 'حذف جميع الفصول',
              )
            : l10n.deleteAllEpisodes,
        message: selected.first.mediaKind == DownloadMediaKind.mangaChapter
            ? appText(
                context,
                english:
                    'Delete all ${selected.length} downloaded chapters of “${selected.first.item.title}” and their files?',
                arabic:
                    'حذف الفصول الـ ${selected.length} المنزّلة من «${selected.first.item.title}» وملفاتها؟',
              )
            : l10n.confirmDeleteAllEpisodes(
                items.length,
                items.first.item.title,
              ),
        confirmLabel: l10n.deleteAll,
        cancelLabel: l10n.cancel,
      );
      if (!confirmed || !context.mounted) {
        restoreOnCancel = !confirmed && hadActionFocus;
        return;
      }
      if (originScope != null) {
        // The confirmation may complete before the Navigator's queued focus
        // change. Track the returned owner, not the dialog's Confirm button.
        watchingRetryFocus = true;
        focusManager.addListener(observeRetryFocus);
        focusManager.applyFocusChangesIfNeeded();
        observeRetryFocus();
      }
      if (!tab._canConfirmRemoval(selected)) {
        restoreOnRefusal = true;
        return;
      }
      final removed = await ref
          .read(downloadsProvider.notifier)
          .removeDownloads(selected);
      if (!removed && tab.mounted && tab._tabIndex == 1 && tab._inForeground) {
        restoreOnRefusal = true;
        notifications.showError(
          appText(
            tab.context,
            english: 'Some downloads could not be deleted. Try again.',
            arabic: 'لم يكتمل حذف التنزيلات. حاول مجددًا.',
          ),
        );
      }
    } catch (error) {
      if (tab._tabIndex == 1 && tab._inForeground) {
        restoreOnRefusal = true;
        showDownloadActionError(
          tab.context,
          notifications,
          error,
          fallbackMessage: appText(
            tab.context,
            english: 'Couldn’t delete the downloads. Try again.',
            arabic: 'تعذّر حذف التنزيلات. حاول مرة أخرى.',
          ),
        );
      }
    } finally {
      guard.value = false;
      if (mounted && restoreOnCancel) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              _canShowDownloadFeedback(context, origin) &&
              _deleteButtonFocus.canRequestFocus) {
            _deleteButtonFocus.requestFocus();
          }
        });
      }
      if (watchingRetryFocus) {
        try {
          if (mounted && restoreOnRefusal) {
            // Let the same group's action re-enable before requesting focus.
            await WidgetsBinding.instance.endOfFrame;
            if (mounted &&
                context.mounted &&
                tab._canStartArchiveDelete &&
                identical(guard, _deleteGuard) &&
                !guard.value &&
                _deleteButtonFocus.canRequestFocus) {
              focusManager.applyFocusChangesIfNeeded();
              observeRetryFocus();
              if (!retryFocusMoved && retryFallback?.hasPrimaryFocus == true) {
                _deleteButtonFocus.requestFocus();
              }
            }
          }
        } finally {
          focusManager.removeListener(observeRetryFocus);
        }
      }
    }
  }
}

class _ArchiveDownloadRow extends ConsumerStatefulWidget {
  const _ArchiveDownloadRow({
    super.key,
    required this.item,
    required this.isFirst,
    required this.isLast,
    required this.selectedIds,
    required this.onToggleSelection,
    required this.albums,
    required this.episodeSource,
    required this.deleteGuard,
    this.detached = false,
  });

  final DownloadItem item;
  final bool isFirst;
  final bool isLast;
  final Set<String> selectedIds;
  final bool Function(DownloadItem) onToggleSelection;
  final List<DownloadItem> albums;
  final List<DownloadItem> episodeSource;
  final _ArchiveDeleteGuard deleteGuard;
  final bool detached;

  @override
  ConsumerState<_ArchiveDownloadRow> createState() =>
      _ArchiveDownloadRowState();

  void _open(BuildContext context, WidgetRef ref) {
    if (selectedIds.isNotEmpty) {
      onToggleSelection(item);
      return;
    }
    if (item.mediaKind == DownloadMediaKind.mangaChapter) {
      final chapter = item.chapter;
      if (chapter == null) return;
      final chapters = <MangaChapter>[
        for (final entry in albums)
          if (entry.chapter != null) entry.chapter!,
      ];
      try {
        unawaited(
          ref
              .read(watchHistoryProvider.notifier)
              .recordOpened(
                item.item,
                lastEpisodeUrl: chapter.url,
                episodeTitle: chapter.name,
              ),
        );
      } catch (_) {}
      MangaReaderRoute(
        $extra: MangaReaderRouteExtra(
          manga: item.item,
          chapter: chapter,
          chapters: chapters,
          localChapterDirectory: item.destinationPath,
        ),
      ).push<void>(context);
      return;
    }
    unawaited(_openVideo(context, ref));
  }

  Future<String?> _resolveArchivedVideo(WidgetRef ref) async {
    final tracked = item.trackingUrl.trim();
    final episode = item.episode;
    final savedId = item.logicalId?.trim() ?? '';
    if (savedId.isEmpty || tracked == episode?.url.trim()) {
      return _resolveLocalPlaybackUrl(ref, item);
    }
    if (tracked.isEmpty) {
      if (item.item.contentType != MultimediaContentType.movie &&
          (episode?.url.trim().isNotEmpty != true)) {
        // Missing identity is not evidence that the stored file is missing.
        throw const FormatException('Archive unit key unavailable');
      }
      return _resolveLocalPlaybackUrl(ref, item);
    }
    // The durable tracking key is authoritative for byte lookup. Keep the
    // optional episode metadata and its progress identity intact in the player.
    final lookup =
        episode?.copyWith(url: tracked) ?? Episode(name: '', url: tracked);
    final file = await ref
        .read(downloadedFilesProvider.notifier)
        .resolveFile(item.item, episode: lookup, logicalId: savedId);
    return file?.path;
  }

  Future<void> _openVideo(BuildContext context, WidgetRef ref) async {
    final tab = context.findAncestorStateOfType<_DownloadsTabState>();
    if (tab == null) return;
    final visit = tab._archivePlaybackVisit;
    bool ownsVisit() =>
        tab._archivePlaybackVisit == visit &&
        tab._tabIndex == 1 &&
        tab._selection.isEmpty &&
        tab._inForeground;
    if (!ownsVisit()) return;

    final origin = ModalRoute.of(context);
    void showOpenFailure() {
      if (!ownsVisit() || !_canShowDownloadFeedback(context, origin)) return;
      ref
          .read(notificationServiceProvider)
          .showError(
            appText(
              context,
              english: 'Could not open the saved file. Try again.',
              arabic: 'تعذّر فتح الملف المحفوظ. حاول مجددًا.',
            ),
          );
    }

    try {
      await ref
          .read(playbackLauncherProvider)
          .playDownloaded(
            context,
            item.trackingUrl,
            prepareBaseItem: () => savedDownloadPlaybackItem(
              item.item,
              episodeSource,
              current: item.episode,
            ),
            episode: item.episode,
            resolveUrl: () => _resolveArchivedVideo(ref),
            canContinue: ownsVisit,
            // A null lookup can mean invalid or unavailable bytes, not a
            // missing file. Opening never authorizes archive removal.
            onMissingFile: () async => showOpenFailure(),
          );
    } catch (_) {
      showOpenFailure();
    }
  }

  Future<void> _remove(BuildContext context, WidgetRef ref) async {
    if (selectedIds.isNotEmpty) {
      onToggleSelection(item);
      return;
    }
    if (deleteGuard.value || !context.mounted) return;
    final tab = context.findAncestorStateOfType<_DownloadsTabState>();
    if (tab == null || !tab._canStartArchiveDelete) return;
    deleteGuard.value = true;
    final origin = ModalRoute.of(context);
    try {
      await confirmAndRemoveDownload(
        context,
        ref,
        item,
        canRemove: () {
          if (!tab._canConfirmRemoval([item])) return false;
          deleteGuard.singleRemovalPending.value = true;
          return true;
        },
        canShowFailure: () =>
            tab.mounted &&
            tab._tabIndex == 1 &&
            _canShowDownloadFeedback(tab.context, origin),
      );
    } finally {
      deleteGuard.singleRemovalPending.value = false;
      deleteGuard.value = false;
    }
  }

  Widget _buildRow(BuildContext context, WidgetRef ref, FocusNode rowFocus) {
    final divider = Theme.of(context).dividerColor.withValues(alpha: 0.4);
    final selecting = selectedIds.isNotEmpty;
    final selected = selectedIds.contains(item.id);
    bool toggle() => onToggleSelection(item);
    void toggleFromKeyboard() {
      // Selection replaces the nested Delete control with a passive icon.
      // Keep the next key on this row by moving focus before that unmount.
      if (!selecting && rowFocus.canRequestFocus) rowFocus.requestFocus();
      toggle();
    }

    void open() => _open(context, ref);
    void remove() => unawaited(_remove(context, ref));
    final row = Column(
      children: [
        if (isFirst) Divider(height: 1, color: divider),
        Padding(
          key: const ValueKey('archive-row-content'),
          padding: const EdgeInsets.symmetric(
            horizontal: LayoutConstants.spacingMd,
            vertical: LayoutConstants.spacingSm,
          ),
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.contextMenu):
                  toggleFromKeyboard,
              const SingleActivator(LogicalKeyboardKey.f10, shift: true):
                  toggleFromKeyboard,
            },
            child: Semantics(
              selected: selecting ? selected : null,
              child: TouchLongPressDetector(
                behavior: HitTestBehavior.opaque,
                onLongPress: toggle,
                child: item.mediaKind == DownloadMediaKind.mangaChapter
                    ? CompletedDownloadChapterCard(
                        key: ValueKey(item.id),
                        item: item,
                        focusNode: rowFocus,
                        selecting: selecting,
                        selected: selected,
                        onOpen: open,
                        onDelete: remove,
                        deletePending: deleteGuard.singleRemovalPending,
                      )
                    : CompletedDownloadEpisodeCard(
                        key: ValueKey(item.id),
                        item: item,
                        focusNode: rowFocus,
                        selecting: selecting,
                        selected: selected,
                        onPlay: open,
                        onDelete: remove,
                        deletePending: deleteGuard.singleRemovalPending,
                      ),
              ),
            ),
          ),
        ),
        if (!isLast)
          Divider(
            height: 1,
            indent: LayoutConstants.spacingMd,
            endIndent: LayoutConstants.spacingMd,
            color: divider,
          ),
      ],
    );
    if (!detached) return row;
    final colors = Theme.of(context).colorScheme;
    return ColoredBox(
      color: colors.surfaceContainerHighest.withValues(alpha: 0.2),
      child: row,
    );
  }
}

class _ArchiveDownloadRowState extends ConsumerState<_ArchiveDownloadRow> {
  final _rowFocus = FocusNode(debugLabel: 'Archive download row');

  @override
  Widget build(BuildContext context) =>
      widget._buildRow(context, ref, _rowFocus);

  @override
  void dispose() {
    _rowFocus.dispose();
    super.dispose();
  }
}

// ExpansionTile only mounts this projection while the group is open.
// Selection and active-transfer updates do not change the completed rows
// or their order. Keep the same projection until either one changes.
class _CompletedDownloadRows extends ConsumerStatefulWidget {
  const _CompletedDownloadRows({
    required this.items,
    required this.isManga,
    required this.builder,
  });

  final List<DownloadItem> items;
  final bool isManga;
  final Widget Function(BuildContext, WidgetRef, List<DownloadItem>) builder;

  @override
  ConsumerState<_CompletedDownloadRows> createState() =>
      _CompletedDownloadRowsState();
}

class _CompletedDownloadRowsState
    extends ConsumerState<_CompletedDownloadRows> {
  List<DownloadItem>? _input;
  late List<DownloadItem> _ordered;
  late bool _ascending;
  late bool _isManga;

  @override
  Widget build(BuildContext context) {
    final ascending = ref.watch(episodeSortAscendingProvider);
    final items = widget.items;
    final isManga = widget.isManga;
    if (!identical(_input, items) ||
        _ascending != ascending ||
        _isManga != isManga) {
      _ordered = _orderArchiveRows(
        items,
        isManga: isManga,
        ascending: ascending,
      );
      _input = items;
      _ascending = ascending;
      _isManga = isManga;
    }
    return widget.builder(context, ref, _ordered);
  }
}

List<DownloadItem> _orderArchiveRows(
  List<DownloadItem> items, {
  required bool isManga,
  required bool ascending,
}) {
  return isManga
      ? (List<DownloadItem>.from(items)..sort((a, b) {
          final aNumber = a.chapter?.number;
          final bNumber = b.chapter?.number;
          final an = aNumber?.isFinite == true ? aNumber : null;
          final bn = bNumber?.isFinite == true ? bNumber : null;
          // Keep bonus/unknown chapters together after the numbered run.
          // Comparing by name only when *one* number is absent creates
          // contradictory pairwise results and can scramble that run.
          if ((an == null) != (bn == null)) return an == null ? 1 : -1;
          if (an != null && bn != null) {
            final value = an.compareTo(bn);
            if (value != 0) return ascending ? value : -value;
          }
          final name = (a.chapter?.name ?? '').compareTo(b.chapter?.name ?? '');
          return name == 0 ? a.id.compareTo(b.id) : (ascending ? name : -name);
        }))
      : episodeItemsInDisplayOrder(
          items,
          episodeOf: (item) => item.episode,
          ascending: ascending,
        );
}

class _DownloadItemTile extends ConsumerStatefulWidget {
  final DownloadItem item;
  final bool selecting;
  final bool selected;
  final bool controlInFlight;
  final bool Function() onToggleSelection;

  const _DownloadItemTile({
    required this.item,
    required this.selecting,
    required this.selected,
    required this.controlInFlight,
    required this.onToggleSelection,
  });

  @override
  ConsumerState<_DownloadItemTile> createState() => _DownloadItemTileState();
}

typedef _ThrottledDownloadMetrics = ({
  double? progress,
  int? totalBytes,
  int? completedPages,
  int? totalPages,
  double networkSpeedMBps,
  Duration timeRemaining,
});

class _DownloadItemTileState extends ConsumerState<_DownloadItemTile>
    with WidgetsBindingObserver {
  static const Duration _metricsRefreshInterval = Duration(seconds: 1);

  final _rowFocus = FocusNode(debugLabel: 'Download queue row');
  bool _deleteInFlight = false;
  late TaskStatus _displayedStatus;
  Timer? _metricsTimer;
  String? _metricsTaskId;
  TaskStatus? _metricsStatus;
  _ThrottledDownloadMetrics? _displayedMetrics;
  _ThrottledDownloadMetrics? _latestIncomingMetrics;
  bool _metricsRouteVisible = false;
  bool _metricsAppVisible = true;
  bool _observingMetricsLifecycle = false;
  bool _refreshMetricsOnReturn = false;
  Object? _metricWidgetInputs;
  List<Widget> _metricWidgets = const [];

  static bool _isMetricsAppVisible(AppLifecycleState? state) =>
      state != AppLifecycleState.hidden &&
      state != AppLifecycleState.paused &&
      state != AppLifecycleState.detached;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.valuesOf(context).enabled;
    if (_metricsRouteVisible != visible) {
      _metricsRouteVisible = visible;
      _syncMetricsTimer();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_observingMetricsLifecycle) return;
    final visible = _isMetricsAppVisible(state);
    if (_metricsAppVisible == visible) return;
    _metricsAppVisible = visible;
    _syncMetricsTimer();
    if (visible && mounted && _refreshMetricsOnReturn) setState(() {});
  }

  void _syncMetricsTimer() {
    final running = _metricsStatus == TaskStatus.running;
    final observeLifecycle = running && _metricsRouteVisible;
    if (observeLifecycle != _observingMetricsLifecycle) {
      _observingMetricsLifecycle = observeLifecycle;
      final binding = WidgetsBinding.instance;
      if (observeLifecycle) {
        _metricsAppVisible = _isMetricsAppVisible(binding.lifecycleState);
        binding.addObserver(this);
      } else {
        binding.removeObserver(this);
      }
    }

    // Retained hidden routes and background apps have no UI to refresh.
    // Inactive desktop windows and non-opaque routes may still be visible.
    if (!running || !_metricsRouteVisible || !_metricsAppVisible) {
      _refreshMetricsOnReturn = running;
      _metricsTimer?.cancel();
      _metricsTimer = null;
      return;
    }
    _metricsTimer ??= Timer.periodic(
      _metricsRefreshInterval,
      (_) => _onMetricsTick(),
    );
  }

  String _progressKey(DownloadItem row) {
    final logical = row.logicalId?.trim();
    if (logical != null && logical.isNotEmpty) return logical;
    return row.task.metaData.isNotEmpty ? row.task.metaData : row.task.url;
  }

  void _syncMetricsThrottle({
    required String metricsKey,
    required TaskStatus status,
    required bool isChapter,
    required _ThrottledDownloadMetrics incoming,
  }) {
    final previous = _displayedMetrics;
    _latestIncomingMetrics = incoming;
    final identityOrStatusChanged =
        _metricsTaskId != metricsKey || _metricsStatus != status;
    final pageTotalResolved =
        isChapter &&
        previous != null &&
        ((previous.totalPages ?? 0) <= 0) != ((incoming.totalPages ?? 0) <= 0);
    _metricsTaskId = metricsKey;
    _metricsStatus = status;
    if (identityOrStatusChanged) _refreshMetricsOnReturn = false;

    if (identityOrStatusChanged ||
        pageTotalResolved ||
        status != TaskStatus.running) {
      _displayedMetrics = incoming;
    }

    _syncMetricsTimer();
    if (_refreshMetricsOnReturn && _metricsTimer != null) {
      _refreshMetricsOnReturn = false;
      // The row may have new in-memory metrics while it was parked. Render
      // them on its first visible build, with the current task identity.
      _displayedMetrics = _sampleMetrics() ?? incoming;
    }
  }

  _ThrottledDownloadMetrics? _sampleMetrics() {
    final logicalId = item.logicalId?.trim() ?? '';
    final liveSnapshot = logicalId.isEmpty
        ? null
        : ref.read(downloadLiveSnapshotLookupProvider)(logicalId, item.id);
    final incoming = _latestIncomingMetrics;
    final isChapter = item.mediaKind == DownloadMediaKind.mangaChapter;
    if (liveSnapshot != null) {
      final totalPages = liveSnapshot.totalPages ?? item.totalPages;
      final effectiveTotal =
          (liveSnapshot.totalBytes ?? -1) > 0
          ? liveSnapshot.totalBytes
          : (incoming?.totalBytes ?? item.totalBytes);
      final running = liveSnapshot.status == DownloadTransportStatus.running;
      return (
        progress: isChapter && (totalPages ?? 0) <= 0
            ? null
            : visibleDownloadFractionFromProjection(
                liveSnapshot.progress,
                item.progress,
                fallbackOnUnknown: true,
              ),
        totalBytes: effectiveTotal,
        completedPages: liveSnapshot.completedPages ?? incoming?.completedPages,
        totalPages: totalPages,
        networkSpeedMBps: running ? liveSnapshot.networkSpeedMBps : -1,
        timeRemaining: running ? liveSnapshot.timeRemaining : Duration.zero,
      );
    }
    return incoming;
  }

  void _onMetricsTick() {
    if (!mounted ||
        _metricsStatus != TaskStatus.running ||
        !_metricsRouteVisible ||
        !_metricsAppVisible) {
      _metricsTimer?.cancel();
      _metricsTimer = null;
      return;
    }
    final next = _sampleMetrics();
    if (next != null && next != _displayedMetrics) {
      setState(() {
        _displayedMetrics = next;
      });
    }
  }

  bool _canActOn(DownloadItem shown, {TaskStatus? expectedStatus}) {
    if (!mounted ||
        widget.selecting ||
        shown.id != item.id ||
        _targetOf(shown) != _targetOf(item) ||
        !_canShowDownloadFeedback(context, ModalRoute.of(context))) {
      return false;
    }
    // A provider can publish a replacement between activation and repaint.
    // Recheck only on a user command, never scan the queue on a progress tick.
    final latest = ref.read(downloadsProvider);
    if (!latest.hasValue || latest.isLoading || latest.hasError) return false;
    final index = latest.value!.indexWhere((row) => row.id == shown.id);
    if (index < 0) return false;
    final current = latest.value![index];
    if (current.status == TaskStatus.complete ||
        _targetOf(shown) != _targetOf(current)) {
      return false;
    }
    if (expectedStatus == null) return true;
    final progress = ref.read(downloadProgressProvider)[_progressKey(current)];
    final status = progress != null && progress.taskId == current.id
        ? progress.status
        : current.status;
    return status == expectedStatus;
  }

  DownloadItem get item => widget.item;

  (String, Color, DownloadMediaKind)? _posterInputs;
  Widget? _posterWidget;

  Widget _posterFor(String url, Color errorColor) {
    final inputs = (url, errorColor, item.mediaKind);
    final previous = _posterWidget;
    if (previous != null && _posterInputs == inputs) return previous;
    _posterInputs = inputs;

    Widget placeholder() => Container(
      width: 80,
      height: 120,
      color: errorColor,
      child: Icon(
        item.mediaKind == DownloadMediaKind.mangaChapter
            ? Icons.menu_book_outlined
            : Icons.movie_outlined,
      ),
    );

    // A missing poster is already known to be unavailable. Do not start a
    // cache lookup and network image subscription for an empty URI.
    // Keep an actual image stable across progress ticks and let ArtworkDecode
    // continue to handle quality and device-scale changes.
    return _posterWidget = ClipRRect(
      borderRadius: BorderRadius.circular(LayoutConstants.radiusMd),
      child: url.isEmpty
          ? placeholder()
          : ArtworkDecode(
              paintedWidth: 80,
              sizeHighQualityToDisplay: true,
              builder: (context, decodeWidth) => _downloadNetworkPoster(url, decodeWidth, placeholder),
            ),
    );
  }

  void _toggleSelectionFromKeyboard() {
    // The row's action buttons unmount in selection mode. Move focus to
    // their own row before toggling so the next key still addresses it.
    _rowFocus.requestFocus();
    widget.onToggleSelection();
  }

  @override
  void dispose() {
    if (_observingMetricsLifecycle) {
      WidgetsBinding.instance.removeObserver(this);
      _observingMetricsLifecycle = false;
    }
    _metricsTimer?.cancel();
    _metricsTimer = null;
    _rowFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final english = appUsesEnglish(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final largeType = textScaler.scale(14) > 18;
    // At larger text the end of a title can identify a different episode or
    // edition. Let both names wrap in the existing scroll instead of hiding
    // their ends; keep the compact layout at the usual text size.
    final nameLines = largeType ? null : 1;
    final nameOverflow = largeType ? TextOverflow.clip : TextOverflow.ellipsis;
    final l10n = AppLocalizations.of(context)!;
    final progressKey = _progressKey(item);
    final progressData = ref.watch(
      downloadProgressProvider.select((rows) {
        final data = rows[progressKey];
        // The shared projection allocates the data object on every emission.
        // Compare only what this row actually uses.
        return data == null || data.taskId != item.id
            ? null
            : (
                data.progress,
                data.status,
                data.totalSize,
                data.completedPages,
                data.totalPages,
                data.networkSpeedMBps,
                data.timeRemaining,
              );
      }),
    );
    final shown = item;
    final status = _displayedStatus = progressData?.$2 ?? shown.status;
    final isDone = status == TaskStatus.complete;
    // The play icon and tapping anywhere on a finished tile both open from
    // the whole card, never just the small icon.
    void openVideo() => CardFlight.run(
      context,
      () => _playLocalFile(context, ref, l10n),
      identity: shown.id,
    );

    final isQueued = status == TaskStatus.enqueued;
    final isWorking = _canPauseDownload(status);
    final isPaused = status == TaskStatus.paused;
    final isFailed =
        status == TaskStatus.failed || status == TaskStatus.notFound;

    final episode = item.episode;
    final episodeLabel = episode == null
        ? null
        : localizedEpisodeLabel(
            context,
            episode: episode.episode,
            // Some providers mirror the catalogue label in both fields. Omit
            // the copy before localizing the primary label (e.g. Special episode).
            title: episode.name == episode.serverName ? null : episode.name,
            isFinal: episode.isFinal,
            serverName: episode.serverName,
          ).full;
    final isChapter = item.mediaKind == DownloadMediaKind.mangaChapter;
    final totalPages = progressData?.$5 ?? item.totalPages;
    final progress = isChapter && (totalPages ?? 0) <= 0
        ? null
        : visibleDownloadFractionFromProjection(
            progressData?.$1,
            item.progress,
            fallbackOnUnknown: !isPaused || isChapter,
          );
    final incomingMetrics = (
      progress: progress,
      totalBytes: (progressData?.$3 ?? -1) > 0
          ? progressData!.$3
          : item.totalBytes,
      completedPages: progressData?.$4,
      totalPages: totalPages,
      networkSpeedMBps: status == TaskStatus.running
          ? (progressData?.$6 ?? -1.0)
          : -1.0,
      timeRemaining: status == TaskStatus.running
          ? (progressData?.$7 ?? Duration.zero)
          : Duration.zero,
    );
    final metricsKey =
        '${item.id}|${item.logicalId ?? ''}|${item.chapter?.url ?? item.episode?.url ?? item.trackingUrl}';
    _syncMetricsThrottle(
      metricsKey: metricsKey,
      status: status,
      isChapter: isChapter,
      incoming: incomingMetrics,
    );
    final displayedMetrics = _displayedMetrics ?? incomingMetrics;
    final metricChildren = _metricChildren(
      context,
      theme: theme,
      english: english,
      textScaler: textScaler,
      status: status,
      isChapter: isChapter,
      metricsKey: metricsKey,
      displayedMetrics: displayedMetrics,
    );
    final chapter = item.chapter;
    final unitLabel = isChapter
        ? (chapter == null ? null : localizedChapterLabel(context, chapter))
        : episodeLabel;

    final poster = _posterFor(
      AppImageFallbacks.poster(item.item.posterUrl) ?? '',
      theme.dividerColor,
    );

    final content = Row(
      textDirection: TextDirection.ltr,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        poster,
        const SizedBox(width: LayoutConstants.spacingMd),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                catalogDisplayTitle(context, item.item),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: libraryForegroundAccent(theme.colorScheme),
                ),
                maxLines: nameLines,
                overflow: nameOverflow,
              ),
              if (unitLabel != null) ...[
                const SizedBox(height: 2),
                Text(
                  unitLabel,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  maxLines: nameLines,
                  overflow: nameOverflow,
                ),
              ],
              const SizedBox(height: 4),
              Row(
                children: [
                  Icon(
                    isDone
                        ? Icons.check_circle_rounded
                        : isFailed
                        ? Icons.error_outline_rounded
                        : isPaused
                        ? Icons.pause_circle_outline_rounded
                        : isQueued
                        ? Icons.hourglass_top_rounded
                        : Icons.download_rounded,
                    size: 14,
                    color: isDone
                        ? Colors.green
                        : isFailed
                        ? theme.colorScheme.error
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      isDone
                          ? l10n.completed
                          : _getStatusText(context, status, l10n),
                      maxLines: largeType ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: isDone
                            ? Colors.green
                            : theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: LayoutConstants.spacingSm),
              ...metricChildren,
              if (widget.selecting)
                Align(
                  alignment: Alignment.centerRight,
                  child: Icon(
                    widget.selected
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    color: theme.colorScheme.primary,
                    size: 30,
                  ),
                )
              else
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (isWorking || isPaused || isFailed)
                      IconButton(
                        tooltip: isWorking
                            ? l10n.pause
                            : isFailed
                            ? appText(
                                context,
                                english: 'Retry',
                                arabic: 'إعادة المحاولة',
                              )
                            : l10n.resume,
                        icon: isWorking
                            ? const Icon(Icons.pause_rounded)
                            : Icon(
                                isFailed
                                    ? Icons.refresh_rounded
                                    : Icons.play_arrow_rounded,
                              ),
                        onPressed: widget.controlInFlight || _deleteInFlight
                            ? null
                            : () => _controlDownload(shown, status),
                        visualDensity: VisualDensity.standard,
                        constraints: const BoxConstraints(
                          minWidth: kMinInteractiveDimension,
                          minHeight: kMinInteractiveDimension,
                        ),
                      ),
                    if (isDone)
                      IconButton(
                        tooltip: l10n.play,
                        icon: const Icon(
                          Icons.play_circle_fill_rounded,
                          color: Colors.green,
                        ),
                        onPressed: openVideo,
                        iconSize: 28,
                      ),
                    IconButton(
                      tooltip: l10n.deleteDownload,
                      icon: const Icon(Icons.delete_outline_rounded),
                      onPressed: _deleteInFlight
                          ? null
                          : () => _confirmDelete(shown),
                      color: theme.colorScheme.error.withValues(alpha: 0.8),
                      visualDensity: VisualDensity.standard,
                      constraints: const BoxConstraints(
                        minWidth: kMinInteractiveDimension,
                        minHeight: kMinInteractiveDimension,
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ],
    );

    final tile = CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.contextMenu):
            _toggleSelectionFromKeyboard,
        const SingleActivator(LogicalKeyboardKey.f10, shift: true):
            _toggleSelectionFromKeyboard,
      },
      child: TouchLongPressInkWell(
        focusNode: _rowFocus,
        onLongPress: widget.onToggleSelection,
        onTap: widget.selecting
            ? widget.onToggleSelection
            : isDone
            ? openVideo
            : null,
        borderRadius: BorderRadius.circular(LayoutConstants.radiusLg),
        child: content,
      ),
    );

    final surface = Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(LayoutConstants.radiusXl),
        side: BorderSide(
          color: widget.selected
              ? theme.colorScheme.primary
              : theme.dividerColor.withValues(alpha: 0.5),
          width: widget.selected ? 2 : 1,
        ),
      ),
      color: widget.selected
          ? theme.colorScheme.primary.withValues(alpha: 0.24)
          : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.2),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(LayoutConstants.spacingMd),
        child: Semantics(
          selected: widget.selecting ? widget.selected : null,
          child: tile,
        ),
      ),
    );
    return CardFlightSource(child: surface);
  }

  Future<void> _controlDownload(DownloadItem shown, TaskStatus status) async {
    if (widget.controlInFlight ||
        _deleteInFlight ||
        status != _displayedStatus ||
        !_canActOn(shown, expectedStatus: status)) {
      return;
    }
    final tab = context.findAncestorStateOfType<_DownloadsTabState>();
    if (tab != null) await tab._controlQueueRow(shown, status);
  }

  // A transport notification may rebuild this row many times before its
  // one-second visible sample changes. Keep only the current display-only
  // children (no callbacks) while their exact styling and values are equal.
  // The normal row build still updates its status, identity and actions.
  List<Widget> _metricChildren(
    BuildContext context, {
    required ThemeData theme,
    required bool english,
    required TextScaler textScaler,
    required TaskStatus status,
    required bool isChapter,
    required String metricsKey,
    required _ThrottledDownloadMetrics displayedMetrics,
  }) {
    if (status == TaskStatus.complete) {
      _metricWidgetInputs = null;
      return _metricWidgets = const [];
    }
    final task = item.task;
    final inputs = (
      theme,
      english,
      status,
      isChapter,
      metricsKey,
      displayedMetrics,
      textScaler,
      item.activeConnections,
      item.completedPages,
      (
        task.taskId,
        task.url,
        task.filename,
        task.directory,
        task.metaData,
        task.chunks,
      ),
    );
    if (_metricWidgetInputs == inputs) return _metricWidgets;
    final shownProgress = displayedMetrics.progress;
    final shownTotalBytes = displayedMetrics.totalBytes;
    final shownCompletedPages = displayedMetrics.completedPages;
    final shownTotalPages = displayedMetrics.totalPages;
    final shownSpeedMBps = displayedMetrics.networkSpeedMBps;
    final shownEta = displayedMetrics.timeRemaining;
    final showSpeedAndEta =
        status == TaskStatus.running &&
        (!isChapter || shownSpeedMBps > 0 || shownEta > Duration.zero);
    final speedText = formatDownloadSpeed(
      shownSpeedMBps >= 0 ? shownSpeedMBps * 1000000.0 : -1,
    );
    final etaText = formatDownloadRemainingTime(
      shownSpeedMBps > 0 ? shownEta : Duration.zero,
      english: english,
    );
    final metaStyle = theme.textTheme.bodySmall?.copyWith(
      fontSize: 10,
      fontWeight: FontWeight.w600,
      color: theme.colorScheme.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final children = <Widget>[
      SizedBox(
        width: double.infinity,
        child: OverflowBar(
          textDirection: TextDirection.ltr,
          alignment: MainAxisAlignment.spaceBetween,
          overflowAlignment: OverflowBarAlignment.start,
          spacing: LayoutConstants.spacingSm,
          children: [
            _downloadedAmount(
              context,
              progress: shownProgress,
              totalBytes: shownTotalBytes,
              completedPages: shownCompletedPages,
              totalPages: shownTotalPages,
              style: metaStyle,
            ),
            if (shownProgress != null)
              Text(
                isChapter
                    ? '${(shownProgress * 100).floor()}%'
                    : '${item.activeConnections}×  ${(shownProgress * 100).floor()}%',
                textDirection: TextDirection.ltr,
                textAlign: TextAlign.end,
                style: metaStyle,
              ),
          ],
        ),
      ),
      if (shownProgress != null) ...[
        const SizedBox(height: 4),
        SegmentedDownloadProgress(
          task: item.task,
          value: shownProgress,
          backgroundColor: theme.dividerColor.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(
            LayoutConstants.radiusSm,
          ),
        ),
      ],
      if (showSpeedAndEta) ...[
        const SizedBox(height: 4),
        SizedBox(
          width: double.infinity,
          child: OverflowBar(
            textDirection: TextDirection.ltr,
            alignment: MainAxisAlignment.spaceBetween,
            overflowAlignment: OverflowBarAlignment.start,
            spacing: LayoutConstants.spacingSm,
            children: [
              Semantics(
                label: speedText == '--'
                    ? appText(
                        context,
                        english: 'Download speed unavailable',
                        arabic: 'سرعة التنزيل غير معروفة',
                      )
                    : appText(
                        context,
                        english: 'Download speed: $speedText',
                        arabic: 'سرعة التنزيل: $speedText',
                      ),
                excludeSemantics: true,
                child: Text(
                  speedText,
                  key: const ValueKey('download-card-speed'),
                  textDirection: TextDirection.ltr,
                  textAlign: TextAlign.start,
                  style: metaStyle,
                ),
              ),
              Semantics(
                label: etaText == '--'
                    ? appText(
                        context,
                        english: 'Time remaining unavailable',
                        arabic: 'الوقت المتبقي غير معروف',
                      )
                    : appText(
                        context,
                        english: 'Time remaining: $etaText',
                        arabic: 'الوقت المتبقي: $etaText',
                      ),
                excludeSemantics: true,
                child: Text(
                  etaText,
                  key: const ValueKey('download-card-eta'),
                  textDirection: english
                      ? TextDirection.ltr
                      : TextDirection.rtl,
                  textAlign: TextAlign.end,
                  style: metaStyle,
                ),
              ),
            ],
          ),
        ),
      ],
    ];
    _metricWidgetInputs = inputs;
    return _metricWidgets = children;
  }

  Widget _downloadedAmount(
    BuildContext context, {
    required double? progress,
    required int? totalBytes,
    required int? completedPages,
    required int? totalPages,
    required TextStyle? style,
  }) {
    final pages = item.mediaKind == DownloadMediaKind.mangaChapter
        ? DownloadPageCount(
            completedPages: completedPages ?? item.completedPages,
            totalPages: totalPages,
          )
        : null;
    final text = Text(
      pages == null
          ? _downloadedByteSizeText(progress, totalBytes)
          : pages.compactLabel(
              appText(
                context,
                english: (pages.total ?? pages.completed) == 1
                    ? 'page'
                    : 'pages',
                arabic: 'صفحة',
              ),
            ),
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.start,
      style: style,
    );
    if (pages == null || pages.total != null) return text;

    // Explain the unknown total instead of announcing the raw visual ratio.
    return Semantics(
      container: true,
      excludeSemantics: true,
      label: appText(
        context,
        english: 'Pages downloaded: ${pages.completed}. Total unknown.',
        arabic:
            'الصفحات المنزّلة: ${pages.completed}، العدد الإجمالي غير معروف',
      ),
      textDirection: appUsesEnglish(context)
          ? TextDirection.ltr
          : TextDirection.rtl,
      child: text,
    );
  }

  String _downloadedByteSizeText(double? progress, int? totalBytes) {
    if (progress == null && (totalBytes ?? 0) > 0) {
      return '-- / ${formatFileSize(totalBytes!, fractionDigits: 1)}';
    }
    return formatDownloadSizePair(
      totalBytes: totalBytes ?? -1,
      progress: progress ?? 0,
    );
  }

  String _getStatusText(
    BuildContext context,
    TaskStatus status,
    AppLocalizations l10n,
  ) {
    switch (status) {
      case TaskStatus.enqueued:
        return l10n.statusQueued;
      case TaskStatus.running:
        return l10n.statusDownloading;
      case TaskStatus.complete:
        return l10n.statusFinished;
      case TaskStatus.failed:
      case TaskStatus.notFound:
        return appText(
          context,
          english: 'Download failed',
          arabic: 'فشل التنزيل',
        );
      case TaskStatus.paused:
        return l10n.statusPaused;
      case TaskStatus.canceled:
        return l10n.statusCanceled;
      case TaskStatus.waitingToRetry:
        return l10n.statusWaiting;
    }
  }

  Future<void> _playLocalFile(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) {
    final selected = item;
    return ref
        .read(playbackLauncherProvider)
        .playDownloaded(
          context,
          selected.trackingUrl,
          prepareBaseItem: () => savedDownloadPlaybackItem(
            selected.item,
            ref.read(downloadsProvider).value ?? [selected],
            current: selected.episode,
          ),
          episode: selected.episode,
          resolveUrl: () => _resolveLocalPlaybackUrl(ref, selected),
          onMissingFile: () =>
              _removeMissingDownload(context, ref, selected, l10n),
        );
  }

  Future<void> _confirmDelete(DownloadItem shown) async {
    if (_deleteInFlight || !_canActOn(shown)) return;
    // A pending pause must never trap the user without a delete control.
    setState(() => _deleteInFlight = true);
    final origin = ModalRoute.of(context);
    // Removal hides the original row optimistically. Check the owning tab,
    // not that row, so a failed removal still explains a restored item.
    final tab = context.findAncestorStateOfType<_DownloadsTabState>();
    try {
      await confirmAndRemoveDownload(
        context,
        ref,
        shown,
        canRemove: () =>
            _canActOn(shown) && tab != null && tab._canConfirmRemoval([shown]),
        canShowFailure: () =>
            tab != null &&
            tab.mounted &&
            tab._tabIndex == 0 &&
            _canShowDownloadFeedback(tab.context, origin),
      );
    } finally {
      if (mounted) setState(() => _deleteInFlight = false);
    }
  }
}
