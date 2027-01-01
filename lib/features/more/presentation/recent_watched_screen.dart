import 'more_sidebar_shell.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/services/notification_service.dart';
import '../../../core/utils/localized_text.dart';
import '../../../core/storage/history_repository.dart'
    show WatchHistorySnapshot;
import '../../../shared/widgets/catalog_page.dart';
import '../../../shared/widgets/multimedia_card.dart';
import '../../library/presentation/history_provider.dart';
import '../../library/presentation/library_bulk_removal.dart';
import '../../library/presentation/library_lists.dart';
import '../../library/presentation/library_media_kind.dart';
import '../../library/presentation/widgets/bookmarks_tab.dart'
    show openLibraryItem;
import '../../library/presentation/widgets/library_selection_pane.dart';

class RecentWatchedScreen extends StatelessWidget {
  const RecentWatchedScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final embedded = MorePaneScope.of(context);
    return CatalogPage(
      title: appText(
        context,
        english: 'Watch history',
        arabic: 'آخر المشاهدات',
      ),
      canPop: !embedded && Navigator.of(context).canPop(),
      onBack: () => Navigator.of(context).maybePop(),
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
  final Map<LibraryMediaKind?, ({_HistoryOwner owner, Future<void> task})>
  _running = <LibraryMediaKind?, ({_HistoryOwner owner, Future<void> task})>{};

  Future<void> warm(
    WidgetRef ref, {
    LibraryMediaKind? mediaKind = LibraryMediaKind.anime,
  }) => _read(_historyOwner(ref), mediaKind);

  Future<void> _read(_HistoryOwner owner, LibraryMediaKind? mediaKind) {
    final pending = _running[mediaKind];
    if (pending != null && pending.owner == owner) return pending.task;
    late final Future<void> task;
    task =
        Future<void>.sync(
          mediaKind == LibraryMediaKind.manga
              ? owner.history.refreshMangaFromServer
              : owner.history.refreshFromServer,
        ).whenComplete(() {
          if (identical(_running[mediaKind]?.task, task)) {
            _running.remove(mediaKind);
          }
        });
    _running[mediaKind] = (owner: owner, task: task);
    return task;
  }
}

class _RecentRefresh {
  _RecentRefresh(this.owner, this.mediaKind, this.manual);

  final _HistoryOwner owner;
  final LibraryMediaKind? mediaKind;
  bool manual;
  late final Future<void> task;
}

/// The watch/read history as a poster grid, latest first, synced from the
/// account when it opens. Long press starts selection. The library's
/// "آخر المشاهدات" (anime), "آخر القراءة" (manga), and the full page all
/// share this view.
class RecentWatchedBody extends ConsumerStatefulWidget {
  const RecentWatchedBody({
    super.key,
    this.mediaKind,
    this.sort = LibrarySort.added,
    this.topPadding = 0,
    this.isActive = true,
    this.historySync,
  });

  /// Restricts the grid to one media kind when set; null shows mixed history.
  final LibraryMediaKind? mediaKind;

  /// The library filter's order; "latest added" here is latest watched/read.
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
  List<HistoryItem>? _sortedSource;
  LibrarySort? _sortedOrder;
  LibraryMediaKind? _sortedKind;
  List<HistoryItem> _sortedHistory = const [];

  bool get _isManga => widget.mediaKind == LibraryMediaKind.manga;

  String get _arabicSectionTitle => _isManga ? 'آخر القراءة' : 'آخر المشاهدات';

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
    if (widget.mediaKind != oldWidget.mediaKind) {
      _entryRequested = false;
      _initialSyncRunning = false;
      _pendingRefresh = null;
      _failedOwner = null;
      _sortedSource = null;
      _refreshOnEntry();
      return;
    }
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
    if (pending != null &&
        pending.owner == owner &&
        pending.mediaKind == widget.mediaKind) {
      pending.manual |= manual;
      return pending.task;
    }
    final request = _RecentRefresh(owner, widget.mediaKind, manual);
    _pendingRefresh = request;
    return request.task = _runRefresh(request);
  }

  Future<void> _runRefresh(_RecentRefresh request) async {
    // Don't start provider work during the widget lifecycle or cache a
    // synchronous failure as a pending request.
    await Future<void>.value();
    if (!identical(_pendingRefresh, request)) return;
    if (!_foreground ||
        request.owner != _historyOwner(ref) ||
        request.mediaKind != widget.mediaKind) {
      if (_initialSyncRunning) _entryRequested = false;
      _finish(request);
      return;
    }
    if (_sortedHistory.isEmpty && !_initialSyncRunning) {
      setState(() => _initialSyncRunning = true);
    }
    _failedOwner = null;
    try {
      await (widget.historySync?._read(request.owner, request.mediaKind) ??
          (request.mediaKind == LibraryMediaKind.manga
              ? request.owner.history.refreshMangaFromServer()
              : request.owner.history.refreshFromServer()));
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
              appText(
                context,
                english: _isManga
                    ? 'Could not refresh reading history. Your saved history is still available.'
                    : 'Could not refresh watch history. Your saved history is still available.',
                arabic:
                    'تعذّر تحديث $_arabicSectionTitle. السجل المحفوظ لا يزال متاحًا.',
              ),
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

  // Storage normally publishes newest first. Keep the normal sort for
  // equal timestamps because List.sort does not promise stable tie order.
  // Restrict reuse to owned immutable snapshots; providers can be overridden.
  bool _canUsePublishedOrder(List<HistoryItem> source) {
    if (widget.sort != LibrarySort.added || source is! WatchHistorySnapshot) {
      return false;
    }
    final kind = widget.mediaKind;
    for (var i = 0; i < source.length; i++) {
      if (kind != null && !kind.accepts(source[i].item)) return false;
      if (i > 0 && source[i - 1].timestamp <= source[i].timestamp) return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final source = ref.watch(watchHistoryProvider);
    if (!identical(_sortedSource, source) ||
        _sortedOrder != widget.sort ||
        _sortedKind != widget.mediaKind) {
      final kind = widget.mediaKind;
      _sortedHistory = _canUsePublishedOrder(source)
          ? source
          : sortLibraryHistory(
              kind == null
                  ? source
                  : libraryRecentEntries(source, kind).toList(),
              widget.sort,
            );
      _sortedSource = source;
      _sortedOrder = widget.sort;
      _sortedKind = widget.mediaKind;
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

    return LibrarySelectionPane<LibraryBulkRemovalOwner>(
      key: ValueKey(widget.mediaKind),
      items: history.map((entry) => entry.item),
      scopeLabel: appText(
        context,
        english: _isManga ? 'Recently read' : 'Recently watched',
        arabic: _arabicSectionTitle,
      ),
      isActive: widget.isActive,
      captureOwner: (bulk) => bulk.captureOwner(),
      isCurrentOwner: (bulk, owner) => bulk.isCurrentOwner(owner),
      onRemove: (bulk, owner, selected) =>
          bulk.removeFromRecent(owner, kind: widget.mediaKind, items: selected),
      builder: (controls) => CatalogBody(
        topInset: widget.topPadding,
        isLoading: history.isEmpty && _initialSyncRunning,
        itemsHaveRepaintBoundaries: true,
        emptyWidget: _EmptyRecentWatched(
          active: widget.isActive,
          isManga: _isManga,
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
          Widget buildCard(bool? selection) => MultimediaCard.fromItem(
            key: ValueKey('recent-${item.url}'),
            item: item,
            heroTag: heroTagWithId('recent', item, index, dashed: true),
            selection: selection,
            enableKeyboardSelection: true,
            onTap: () {
              if (!ownsRow() || !context.mounted) return;
              if (controls.selecting) {
                controls.toggle(item);
              } else {
                openLibraryItem(context, item);
              }
            },
            onSelectionLongPress: () =>
                ownsRow() && context.mounted && controls.toggle(item),
          );
          return controls.project(
            item,
            key: 'recent-${item.url}',
            builder: buildCard,
          );
        },
      ),
    );
  }
}

class _EmptyRecentWatched extends StatelessWidget {
  const _EmptyRecentWatched({
    required this.active,
    this.isManga = false,
    this.retry,
  });

  final bool active;
  final bool isManga;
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
                    ? (isManga
                          ? appText(
                              context,
                              english: 'No reading history yet',
                              arabic: 'لا توجد قراءات حتى الآن',
                            )
                          : appText(
                              context,
                              english: 'No watch history yet',
                              arabic: 'لا توجد مشاهدات حتى الآن',
                            ))
                    : (isManga
                          ? appText(
                              context,
                              english: 'Could not load reading history',
                              arabic: 'تعذّر تحميل آخر القراءة',
                            )
                          : appText(
                              context,
                              english: 'Could not load watch history',
                              arabic: 'تعذّر تحميل آخر المشاهدات',
                            )),
                style: Theme.of(context).textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
            ),
            if (retry != null) ...[
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                onPressed: retry,
                icon: const Icon(Icons.refresh_rounded),
                label: Text(
                  appText(
                    context,
                    english: 'Try again',
                    arabic: 'إعادة المحاولة',
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
