import 'more_sidebar_shell.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/account_providers.dart';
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

typedef _HistoryOwner = ({WatchHistory history, int revision, String? uid});

_HistoryOwner _historyOwner(WidgetRef ref) {
  final history = ref.read(watchHistoryProvider.notifier);
  return (
    history: history,
    revision: ref.read(accountDataRevisionProvider),
    // The real history repository owns this service. Do not start one for a
    // standalone local history override or a preview.
    uid: ref.read(animeWitcherAccountServiceProvider.exists)
        ? ref.read(animeWitcherAccountServiceProvider).accountUid
        : null,
  );
}

/// Library can still be syncing the Recent count when the user opens its tab.
/// Share only the pending read, not its result or the view's error handling.
/// This coordinator belongs to a single Library route, never a global cache.
class RecentHistorySync {
  ({_HistoryOwner owner, Future<void> task})? _running;

  Future<void> warm(WidgetRef ref) => _read(_historyOwner(ref));

  Future<void> _read(_HistoryOwner owner) {
    final pending = _running;
    if (pending != null && pending.owner == owner) return pending.task;
    late final Future<void> task;
    task = Future<void>.sync(owner.history.refreshFromServer).whenComplete(() {
      if (identical(_running?.task, task)) _running = null;
    });
    _running = (owner: owner, task: task);
    return task;
  }
}

class _RecentRefresh {
  _RecentRefresh(this.owner, this.manual);

  final _HistoryOwner owner;
  bool manual;
  late final Future<void> task;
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
    this.historySync,
  });

  /// The library filter's order; "latest added" here is latest watched.
  final LibrarySort sort;
  final double topPadding;

  /// A neighbouring phone tab can be mounted before it is selected.
  final bool isActive;
  final RecentHistorySync? historySync;

  @override
  ConsumerState<RecentWatchedBody> createState() => _RecentWatchedBodyState();
}

class _RecentWatchedBodyState extends ConsumerState<RecentWatchedBody> {
  bool _entryRequested = false;
  bool _initialSyncRunning = false;
  _HistoryOwner? _failedOwner;
  _RecentRefresh? _pendingRefresh;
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
    // Manual pulls can join entry; neither work nor feedback can cross a
    // sign-in, session revision, or provider replacement.
    final owner = _historyOwner(ref);
    final pending = _pendingRefresh;
    if (pending != null && pending.owner == owner) {
      pending.manual |= manual;
      return pending.task;
    }
    final request = _RecentRefresh(owner, manual);
    _pendingRefresh = request;
    return request.task = _runRefresh(request);
  }

  Future<void> _runRefresh(_RecentRefresh request) async {
    // Don't start provider work during the widget lifecycle or cache a
    // synchronous failure as a pending request.
    await Future<void>.value();
    if (!identical(_pendingRefresh, request)) return;
    if (!_foreground || request.owner != _historyOwner(ref)) {
      if (_initialSyncRunning) _entryRequested = false;
      _finish(request);
      return;
    }
    if (_sortedHistory.isEmpty && !_initialSyncRunning) {
      setState(() => _initialSyncRunning = true);
    }
    _failedOwner = null;
    try {
      await (widget.historySync?._read(request.owner) ??
          request.owner.history.refreshFromServer());
    } catch (_) {
      if (!mounted ||
          !identical(_pendingRefresh, request) ||
          request.owner != _historyOwner(ref)) {
        return;
      }
      _failedOwner = request.owner;
      if (_foreground && request.manual && _sortedHistory.isNotEmpty) {
        ref
            .read(notificationServiceProvider)
            .showError(
              'تعذّر تحديث آخر المشاهدات. السجل المحفوظ لا يزال متاحًا.',
            );
      }
    } finally {
      _finish(request);
    }
  }

  void _finish(_RecentRefresh request) {
    if (!identical(_pendingRefresh, request)) return;
    _pendingRefresh = null;
    if (mounted && _initialSyncRunning) {
      _initialSyncRunning = false;
      // Only an empty catalogue renders the entry-sync placeholder. The
      // history listener already rebuilds this view for changed rows.
      if (_sortedHistory.isEmpty) setState(() {});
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
    // A previous account may never resolve. Retire its UI immediately, not
    // when that request finishes, without initiating a replacement read.
    if (_pendingRefresh != null || _failedOwner != null) {
      final owner = _historyOwner(ref);
      if (_pendingRefresh?.owner != owner) {
        _pendingRefresh = null;
        _initialSyncRunning = false;
      }
      if (_failedOwner != owner) _failedOwner = null;
    }
    final failure = _failedOwner;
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
        retry: failure == null
            ? null
            : () {
                if (!_foreground ||
                    _failedOwner != failure ||
                    _historyOwner(ref) != failure) {
                  return Future<void>.value();
                }
                return _refreshFromServer(manual: true);
              },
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
