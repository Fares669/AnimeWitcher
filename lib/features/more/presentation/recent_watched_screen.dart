import 'more_sidebar_shell.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/services/notification_service.dart';
import '../../../core/storage/history_repository.dart'
    show WatchHistorySnapshot;
import '../../../shared/widgets/catalog_page.dart';
import '../../../shared/widgets/multimedia_card.dart';
import '../../library/presentation/history_provider.dart';
import '../../library/presentation/library_lists.dart';
import '../../library/presentation/widgets/bookmarks_tab.dart'
    show openLibraryItem;

class RecentWatchedScreen extends StatelessWidget {
  const RecentWatchedScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final embedded = MorePaneScope.of(context);
    return CatalogPage(
      title: 'آخر المشاهدات',
      canPop: !embedded && Navigator.of(context).canPop(),
      onBack: () => Navigator.of(context).pop(),
      builder: (context, topInset) => RecentWatchedBody(topPadding: topInset),
    );
  }
}

/// The watch history as a poster grid, latest first, synced from the
/// account when it opens. Long press takes a title off it. The library's
/// "آخر المشاهدات" and the full page both show this.
class RecentWatchedBody extends ConsumerStatefulWidget {
  const RecentWatchedBody({
    super.key,
    this.sort = LibrarySort.added,
    this.topPadding = 0,
    this.isActive = true,
  });

  /// The library filter's order; "latest added" here is latest watched.
  final LibrarySort sort;
  final double topPadding;

  /// A neighbouring phone tab can be mounted before it is selected.
  final bool isActive;

  @override
  ConsumerState<RecentWatchedBody> createState() => _RecentWatchedBodyState();
}

class _RecentWatchedBodyState extends ConsumerState<RecentWatchedBody> {
  bool _entryRequested = false;
  bool _initialSyncRunning = false;
  bool _refreshFailed = false;
  bool _manualRefreshRequested = false;
  Future<void>? _pendingRefresh;
  final _pendingRemovals = <String>{};
  List<HistoryItem>? _sortedSource;
  LibrarySort? _sortedOrder;
  List<HistoryItem> _sortedHistory = const [];

  bool get _foreground =>
      mounted && widget.isActive && libraryControlsActive(context);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _refreshOnEntry();
  }

  @override
  void didUpdateWidget(covariant RecentWatchedBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.isActive) _entryRequested = false;
    if (widget.isActive && !oldWidget.isActive) _refreshOnEntry();
  }

  void _refreshOnEntry() {
    // A neighbouring tab or hidden shell may be built before first display.
    // Returning from Details must not trigger another sync for that entry.
    if (_entryRequested || !_foreground) return;
    _entryRequested = true;
    _initialSyncRunning = true;
    unawaited(_refreshFromServer());
  }

  Future<void> _refreshFromServer({bool manual = false}) {
    if (!_foreground) return Future<void>.value();
    // An explicit gesture may join a silent entry refresh. Don't lose the
    // requested feedback just because both can use the same server read.
    _manualRefreshRequested = _manualRefreshRequested || manual;
    return _pendingRefresh ??= _runRefresh();
  }

  Future<void> _runRefresh() async {
    // Defer provider work so even a synchronous failure cannot leave a
    // completed operation cached as if it were still in flight.
    await Future<void>.value();
    if (!_foreground) {
      if (_initialSyncRunning) _entryRequested = false;
      _initialSyncRunning = false;
      _pendingRefresh = null;
      _manualRefreshRequested = false;
      return;
    }
    if (_sortedHistory.isEmpty && !_initialSyncRunning) {
      setState(() => _initialSyncRunning = true);
    }
    try {
      await ref.read(watchHistoryProvider.notifier).refreshFromServer();
      _refreshFailed = false;
    } catch (_) {
      _refreshFailed = true;
      if (_foreground && _manualRefreshRequested && _sortedHistory.isNotEmpty) {
        ref
            .read(notificationServiceProvider)
            .showError(
              'تعذّر تحديث آخر المشاهدات. السجل المحفوظ لا يزال متاحًا.',
            );
      }
    } finally {
      _pendingRefresh = null;
      _manualRefreshRequested = false;
      if (mounted && _initialSyncRunning) {
        _initialSyncRunning = false;
        // Only an empty catalogue renders the entry-sync placeholder. The
        // history listener already rebuilds this view for changed rows.
        if (_sortedHistory.isEmpty) setState(() {});
      }
    }
  }

  Future<void> _remove(MultimediaItem item) async {
    if (!_pendingRemovals.add(item.url)) return;
    unawaited(HapticFeedback.mediumImpact());
    try {
      await ref.read(watchHistoryProvider.notifier).removeForItem(item);
      if (!_foreground) return;
      ref
          .read(notificationServiceProvider)
          .showSuccess('تم حذف ${item.title} من آخر المشاهدات');
    } catch (_) {
      if (!_foreground) return;
      ref
          .read(notificationServiceProvider)
          .showError('تعذّر الحذف من آخر المشاهدات. حاول مجددًا.');
    } finally {
      _pendingRemovals.remove(item.url);
    }
  }

  // Storage normally publishes newest first. Keep the normal sort for
  // equal timestamps because List.sort does not promise stable tie order.
  // Restrict reuse to owned immutable snapshots; providers can be overridden.
  bool _canUsePublishedOrder(List<HistoryItem> source) {
    if (widget.sort != LibrarySort.added || source is! WatchHistorySnapshot) {
      return false;
    }
    for (var i = 1; i < source.length; i++) {
      if (source[i - 1].timestamp <= source[i].timestamp) return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final source = ref.watch(watchHistoryProvider);
    if (!identical(_sortedSource, source) || _sortedOrder != widget.sort) {
      _sortedHistory = _canUsePublishedOrder(source)
          ? source
          : sortLibraryHistory(source, widget.sort);
      _sortedSource = source;
      _sortedOrder = widget.sort;
    }
    final history = _sortedHistory;
    // A snapshot may change between a pointer-down and a committed gesture.
    // In particular, an item with the same URL may now belong to a new row.
    bool ownsRow() =>
        _foreground &&
        identical(history, _sortedHistory) &&
        identical(source, ref.read(watchHistoryProvider));

    return CatalogBody(
      topInset: widget.topPadding,
      isLoading: history.isEmpty && _initialSyncRunning,
      itemsHaveRepaintBoundaries: true,
      emptyWidget: _EmptyRecentWatched(
        active: widget.isActive,
        retry: _refreshFailed ? () => _refreshFromServer(manual: true) : null,
      ),
      onRefresh: () => _refreshFromServer(manual: true),
      itemCount: history.length,
      itemBuilder: (context, index) {
        final historyItem = history[index];
        final item = historyItem.item;
        return MultimediaCard.fromItem(
          key: ValueKey('recent-${item.url}'),
          item: item,
          heroTag: heroTagWithId('recent', item, index, dashed: true),
          onTap: () {
            if (ownsRow() && context.mounted) openLibraryItem(context, item);
          },
          onLongPress: () {
            if (ownsRow() && context.mounted) unawaited(_remove(item));
          },
        );
      },
    );
  }
}

class _EmptyRecentWatched extends StatelessWidget {
  const _EmptyRecentWatched({required this.active, this.retry});

  final bool active;

  final Future<void> Function()? retry;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Center(
      child: SingleChildScrollView(
        primary: false,
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              retry == null
                  ? Icons.history_rounded
                  : Icons.sync_problem_rounded,
              size: 52,
              color: libraryForegroundAccent(colors),
            ),
            const SizedBox(height: 14),
            Semantics(
              liveRegion: active && libraryControlsActive(context),
              child: Text(
                retry == null
                    ? 'لا توجد مشاهدات حتى الآن'
                    : 'تعذّر تحميل آخر المشاهدات',
                style: Theme.of(context).textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
            ),
            if (retry != null) ...[
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                onPressed: retry,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('إعادة المحاولة'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
