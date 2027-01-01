import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/account/animewitcher_account_models.dart';
import '../../../core/account/animewitcher_notification_models.dart';
import '../../../core/account/firestore_rest_client.dart';
import '../../../core/services/notification_service.dart';
import '../../../core/utils/request_generation.dart';
import '../../../core/utils/avatar_image.dart';
import '../../../core/utils/localized_text.dart';
import '../../../core/utils/relative_time.dart';
import '../../../shared/widgets/account_notifications_button.dart';
import '../../../shared/widgets/animewitcher_profile_link.dart';
import '../../../shared/widgets/app_page_header.dart';
import '../../../shared/widgets/mouse_drag_refresh_indicator.dart';
import '../../../shared/widgets/touch_long_press_feedback.dart';
import '../../comments/presentation/animewitcher_replies_screen.dart';

// The inbox only needs to know whether the signed-in owner changed.
// Profile edits and sync timestamps don't affect any inbox row.
final _inboxAccount = animeWitcherAccountControllerProvider.select((state) {
  final profile = state.asData?.value.profile;
  if (profile == null) return null;
  return (documentId: profile.documentId, uid: profile.uid);
});

class AnimeWitcherNotificationsScreen extends ConsumerStatefulWidget {
  const AnimeWitcherNotificationsScreen({super.key});

  @override
  ConsumerState<AnimeWitcherNotificationsScreen> createState() =>
      _NotificationsState();
}

enum _InboxFailure { refresh, append }

enum _BulkInboxAction { markViewed, delete }

class _NotificationsState
    extends ConsumerState<AnimeWitcherNotificationsScreen> {
  final _scroll = ScrollController();
  final _selectionFailure = GlobalKey();
  final _generation = RequestGeneration();
  final _pending = <String>{};
  final _pendingChanges = ValueNotifier<int>(0);
  List<AnimeWitcherNotification> _items = [];
  FirestoreDocument? _cursor;
  CancelToken? _pageRead;
  bool _loading = true;
  bool _initialLoadScheduled = false;
  bool _loadingMore = false;
  bool _hasMore = false;
  bool _observingScroll = false;
  _InboxFailure? _error;
  Future<void>? _refresh;
  Set<String>? _selected;
  // Individual changes within selection mode only affect row checkmarks
  // and the dock. Mode boundaries and account changes still rebuild the
  // screen, immediately retiring its previous selection and rows.
  final _selectionChanges = ValueNotifier<int>(0);
  bool _confirmingDelete = false;
  bool _applyingSelection = false;
  _BulkInboxAction? _retrySelection;

  String? get _accountId {
    // The local session may be available before the controller publishes its
    // owner. Do not fetch a page for an unconfirmed or superseded login.
    final selected = ref.read(_inboxAccount);
    if (selected == null) return null;
    final profile = ref
        .read(animeWitcherAccountServiceProvider)
        .snapshot
        .profile;
    return profile?.uid == selected.uid &&
            profile?.documentId == selected.documentId
        ? selected.documentId
        : null;
  }

  @override
  void initState() {
    super.initState();
    _scheduleInitialLoad();
  }

  void _scheduleInitialLoad() {
    // Authentication can publish multiple owners before the next frame.
    // Clear each retired owner's rows immediately, but fetch only the
    // owner still current when this callback runs.
    if (_initialLoadScheduled) return;
    _initialLoadScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initialLoadScheduled = false;
      if (mounted) _load();
    });
  }

  @override
  void dispose() {
    _cancelPageRead();
    if (_observingScroll) _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _selectionChanges.dispose();
    _pendingChanges.dispose();
    super.dispose();
  }

  void _cancelPageRead() {
    final retired = _pageRead;
    _pageRead = null;
    retired?.cancel('Inbox page read retired');
  }

  bool _current(int generation, String? accountId) =>
      mounted && _generation.isCurrent(generation) && _accountId == accountId;

  // These are exactly the paging callback's existing state guards. A
  // pending, failed or finished inbox need not inspect every scroll tick.
  // Explicit retry and refresh continue to use their own admission rules.
  void _syncScrollObservation() {
    final observe = !_loading && !_loadingMore && _hasMore && _error == null;
    if (_observingScroll == observe) return;
    _observingScroll = observe;
    if (observe) {
      _scroll.addListener(_onScroll);
    } else {
      _scroll.removeListener(_onScroll);
    }
  }

  void _onScroll() {
    if (_scroll.position.extentAfter < 300 &&
        !_loading &&
        !_loadingMore &&
        _hasMore &&
        _error == null) {
      _load(more: true);
    }
  }

  Future<void> _load({bool more = false}) {
    if (more) return _loadPage(more: true);
    // A pull and the toolbar can arrive before the first busy frame.
    // Share that read, but let a new owner retire it immediately.
    final active = _refresh;
    if (active != null && _loading) return active;
    late final Future<void> refresh;
    refresh = _loadPage(more: false).whenComplete(() {
      if (identical(_refresh, refresh)) _refresh = null;
    });
    return _refresh = refresh;
  }

  Future<void> _loadPage({required bool more}) async {
    if (!mounted ||
        _pending.isNotEmpty ||
        (!more && _selected != null) ||
        (more && (_loading || _loadingMore || !_hasMore))) {
      return;
    }
    final generation = more ? _generation.current : _generation.begin();
    _cancelPageRead();
    final accountId = _accountId;
    setState(() {
      _error = null;
      if (more) {
        _loadingMore = true;
      } else {
        _loading = true;
        _loadingMore = false;
      }
    });
    _syncScrollObservation();
    if (accountId == null) {
      setState(() => _loading = false);
      _syncScrollObservation();
      return;
    }
    final request = CancelToken();
    _pageRead = request;
    try {
      final AnimeWitcherNotificationPage page;
      try {
        page = await ref
            .read(animeWitcherAccountServiceProvider)
            .loadNotifications(
              cursor: more ? _cursor : null,
              cancelToken: request,
            );
      } finally {
        if (identical(_pageRead, request)) _pageRead = null;
      }
      if (!_current(generation, accountId)) return;
      // Keep the old page and its reading position until a replacement
      // actually succeeds. A full reload starts at the newest notification.
      if (!more && _scroll.hasClients && _scroll.offset > 0) {
        _scroll.jumpTo(0);
      }
      setState(() {
        if (more) {
          _appendItems(page.items);
        } else {
          _items = List.of(page.items);
        }
        _cursor = page.cursor;
        _hasMore = page.hasMore;
        _loading = false;
        _loadingMore = false;
      });
      _syncScrollObservation();
      if (!more) {
        // A successful fetch is not yet a displayed inbox.
        await WidgetsBinding.instance.endOfFrame;
        if (_current(generation, accountId)) {
          await _markSeen(generation, accountId);
        }
      }
    } catch (_) {
      if (!_current(generation, accountId)) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _error = more ? _InboxFailure.append : _InboxFailure.refresh;
      });
      _syncScrollObservation();
    }
  }

  void _appendItems(List<AnimeWitcherNotification> incoming) {
    if (incoming.isEmpty) return;
    // Index only the new page. Keep existing payloads and the first payload
    // within the page for each new path, in the same server order.
    final pending = {for (final item in incoming) item.path};
    for (final item in _items) {
      pending.remove(item.path);
      if (pending.isEmpty) return;
    }
    for (final item in incoming) {
      if (pending.remove(item.path)) _items.add(item);
    }
  }

  Future<void> _markSeen(int generation, String accountId) async {
    if (!_current(generation, accountId)) return;
    try {
      await ref
          .read(animeWitcherAccountServiceProvider)
          .markNotificationsSeen(accountId);
      if (_current(generation, accountId)) {
        ref.invalidate(accountNotificationCountProvider);
      }
    } catch (_) {
      if (!_current(generation, accountId) || !_inFront) return;
      ref
          .read(notificationServiceProvider)
          .showToast(
            message: appText(
              context,
              english: 'Could not update the notification count.',
              arabic: 'تعذر تحديث عداد الإشعارات',
            ),
            type: ToastType.error,
            actionLabel: appText(
              context,
              english: 'Try again',
              arabic: 'إعادة المحاولة',
            ),
            onAction: () => _markSeen(generation, accountId),
            duration: const Duration(seconds: 4),
          );
    }
  }

  bool get _inFront => mounted && ModalRoute.isCurrentOf(context) != false;

  Future<void> _act(AnimeWitcherNotification item, String action) async {
    // Menu callbacks can outlive a refresh or an account switch, even when
    // the replacement has the same document path.
    if (!_inFront ||
        _loading ||
        _selected != null ||
        _pending.contains(item.path) ||
        !_items.contains(item)) {
      return;
    }
    final generation = _generation.current;
    final accountId = _accountId;
    if (accountId == null) return;
    void changePending(VoidCallback change) {
      if (action == 'open') {
        // Opening a row has no feed mutation while its target is pending.
        // Menu writes still use their existing screen-level publication.
        change();
        _pendingChanges.value++;
      } else {
        setState(change);
      }
    }
    changePending(() => _pending.add(item.path));
    final navigator = Navigator.of(context);
    try {
      final service = ref.read(animeWitcherAccountServiceProvider);
      if (action == 'delete') {
        await service.deleteNotification(item.path);
        if (!_current(generation, accountId)) return;
        setState(
          () => _items = _items
              .where((value) => value.path != item.path)
              .toList(),
        );
      } else {
        final target = action == 'open'
            ? await service.loadNotificationTarget(item)
            : null;
        if (!_current(generation, accountId) || !_inFront) return;
        if (action == 'open' && target == null) {
          _showError(
            appText(
              context,
              english: 'This content is unavailable or has been deleted.',
              arabic: 'المحتوى غير متاح أو تم حذفه',
            ),
          );
          return;
        }
        if (!item.clicked) {
          await service.markNotificationClicked(item.path);
          if (!_current(generation, accountId)) return;
          setState(() {
            // Update in place without copying the entire paged feed.
            for (var index = 0; index < _items.length; index++) {
              final value = _items[index];
              if (value.path == item.path && !value.clicked) {
                _items[index] = value.copyWith(clicked: true);
              }
            }
          });
        }
        if (target != null && _inFront) {
          await navigator.push<void>(
            MaterialPageRoute<void>(
              builder: (_) => AnimeWitcherRepliesScreen(
                parentComment: target,
                showParent: true,
              ),
            ),
          );
        }
      }
    } catch (error) {
      if (_current(generation, accountId)) {
        final code = error is AnimeWitcherAccountException ? error.code : null;
        _showError(switch (code) {
          'notification-target-reference' => appText(
            context,
            english: 'The notification link is invalid or unsupported.',
            arabic: 'رابط الإشعار غير صالح أو غير مدعوم',
          ),
          'notification-target-hidden' => appText(
            context,
            english: 'This content is not available right now.',
            arabic: 'هذا المحتوى غير متاح للعرض حالياً',
          ),
          'notification-target-content' => appText(
            context,
            english: 'Could not read the comment or review.',
            arabic: 'تعذر قراءة محتوى التعليق أو المراجعة',
          ),
          _ => appText(
            context,
            english: 'Could not complete the action. Try again.',
            arabic: 'تعذر تنفيذ العملية، حاول مرة أخرى',
          ),
        });
      }
    } finally {
      if (_current(generation, accountId)) {
        changePending(() => _pending.remove(item.path));
      }
    }
  }

  bool _beginSelection(AnimeWitcherNotification item) {
    if (!_inFront ||
        _loading ||
        _selected != null ||
        _pending.isNotEmpty ||
        !_items.contains(item)) {
      return false;
    }
    setState(() => _selected = {item.path});
    return true;
  }

  void _endSelection() {
    if (_selected == null || _applyingSelection || _confirmingDelete) return;
    setState(() {
      _selected = null;
      _retrySelection = null;
    });
  }

  void _toggleSelection(AnimeWitcherNotification item) {
    final selected = _selected;
    if (selected == null ||
        !_inFront ||
        _applyingSelection ||
        !_items.contains(item)) {
      return;
    }
    if (!selected.add(item.path)) selected.remove(item.path);
    _retrySelection = null;
    _selectionChanges.value++;
  }

  void _toggleAllLoaded() {
    final selected = _selected;
    if (selected == null || !_inFront || _applyingSelection) return;
    if (selected.length == _items.length) {
      selected.clear();
    } else {
      selected.addAll(_items.map((item) => item.path));
    }
    _retrySelection = null;
    _selectionChanges.value++;
  }

  Future<void> _actOnSelection(_BulkInboxAction action) async {
    final selected = _selected;
    final generation = _generation.current;
    final accountId = _accountId;
    if (!_inFront ||
        selected == null ||
        selected.isEmpty ||
        accountId == null ||
        _confirmingDelete ||
        _applyingSelection ||
        _pending.isNotEmpty) {
      return;
    }
    final items = _items.where((item) => selected.contains(item.path)).toList();
    final deleting = action == _BulkInboxAction.delete;
    if (deleting) {
      _confirmingDelete = true;
      final confirm = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(
            appText(
              context,
              english: 'Delete selected notifications?',
              arabic: 'حذف الإشعارات المحددة؟',
            ),
          ),
          content: Text(
            appText(
              context,
              english: 'This deletion cannot be undone.',
              arabic: 'لا يمكن التراجع عن هذا الحذف.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(appText(context, english: 'Cancel', arabic: 'إلغاء')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.error,
              ),
              child: Text(
                appText(
                  context,
                  english: 'Delete selected',
                  arabic: 'حذف المحدد',
                ),
              ),
            ),
          ],
        ),
      );
      if (!_current(generation, accountId) || !identical(_selected, selected))
        return;
      _confirmingDelete = false;
      if (confirm != true || !_inFront) return;
    }
    setState(() {
      _applyingSelection = true;
      _retrySelection = null;
      _pending.addAll(items.map((item) => item.path));
    });
    final service = ref.read(animeWitcherAccountServiceProvider);
    final completed = <String>{};
    // Use existing owner-checked operations and bound concurrency to one.
    // A replacement owner retires the remaining requests immediately.
    for (final item in items) {
      if (!_current(generation, accountId)) return;
      if (!_inFront) break;
      try {
        if (deleting) {
          await service.deleteNotification(item.path);
        } else if (!item.clicked) {
          await service.markNotificationClicked(item.path);
        }
        completed.add(item.path);
      } catch (_) {
        // Only acknowledged operations change rows. Selection keeps failures
        // available to retry without resending the successful operations.
      }
    }
    if (!_current(generation, accountId)) return;
    setState(() {
      if (deleting) {
        _items.removeWhere((item) => completed.contains(item.path));
      } else {
        for (var index = 0; index < _items.length; index++) {
          final item = _items[index];
          if (!item.clicked && completed.contains(item.path)) {
            _items[index] = item.copyWith(clicked: true);
          }
        }
      }
      _pending.removeAll(items.map((item) => item.path));
      _applyingSelection = false;
      selected.removeAll(completed);
      if (selected.isEmpty) {
        _selected = null;
      } else {
        _retrySelection = action;
      }
    });
    if (_retrySelection == action) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_current(generation, accountId) ||
            !identical(_selected, selected) ||
            _retrySelection != action ||
            !_inFront) {
          return;
        }
        // The confirmation may have been opened while the compact action
        // area was scrolled. Show the start of the failure after it mounts.
        final notice = _selectionFailure.currentContext;
        if (notice != null && notice.mounted) Scrollable.ensureVisible(notice);
      });
    }
  }

  void _showError(String message) {
    if (_inFront) ref.read(notificationServiceProvider).showError(message);
  }

  @override
  Widget build(BuildContext context) {
    final account = ref.watch(_inboxAccount);
    ref.listen(_inboxAccount, (previous, next) {
      if (previous != next) {
        // Clear private rows immediately; fetch the replacement account next frame.
        _generation.begin();
        _cancelPageRead();
        _refresh = null;
        _cursor = null;
        _hasMore = false;
        _loadingMore = false;
        _error = null;
        _pending.clear();
        _selected = null;
        _confirmingDelete = false;
        _applyingSelection = false;
        _retrySelection = null;
        _items = [];
        _loading = true;
        _syncScrollObservation();
        _scheduleInitialLoad();
      }
    });
    // A filled, completed inbox only needs its trailing space. Leave status
    // and paging rows in the delegate when they can display actual content.
    final stale = _error == _InboxFailure.refresh && _items.isNotEmpty;
    final hasStatusRow =
        account == null ||
        _items.isEmpty ||
        (!_loading && !stale && (_loadingMore || _error != null || _hasMore));
    final insets = MediaQuery.paddingOf(context);
    final selected = _selected;
    final scaffold = Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppPageAppBar.adaptive(
        context,
        title: appText(context, english: 'Notifications', arabic: 'الإشعارات'),
        onBack: selected == null ? null : _endSelection,
        titleActionClearance: 56,
        actions: [
          if (selected != null)
            IconButton(
              tooltip: appText(
                context,
                english: 'Cancel selection',
                arabic: 'إلغاء التحديد',
              ),
              onPressed: _applyingSelection ? null : _endSelection,
              icon: const Icon(Icons.close_rounded),
            )
          else
            ValueListenableBuilder<int>(
              valueListenable: _pendingChanges,
              builder: (_, _, _) => IconButton(
              tooltip: appText(context, english: 'Refresh', arabic: 'تحديث'),
              onPressed: _loading || _pending.isNotEmpty ? null : () => _load(),
              icon: _loading && _items.isNotEmpty
                  ? SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        semanticsLabel: appText(
                          context,
                          english: 'Refreshing',
                          arabic: 'جارٍ التحديث',
                        ),
                      ),
                    )
                  : const Icon(Icons.refresh_rounded),
            ),
            ),
        ],
      ),
      bottomNavigationBar: selected != null
          ? ValueListenableBuilder<int>(
              valueListenable: _selectionChanges,
              builder: (_, _, _) => _InboxSelectionBar(
                count: selected.length,
                allLoaded: selected.length == _items.length,
                busy: _applyingSelection,
                retry: _retrySelection,
                retryNoticeKey: _selectionFailure,
                onSelectAll: _toggleAllLoaded,
                onAction: _actOnSelection,
              ),
            )
          : stale
          ? SafeArea(
              top: false,
              child: Semantics(
                liveRegion: true,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 4,
                  ),
                  child: Wrap(
                    alignment: WrapAlignment.spaceEvenly,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        appText(
                          context,
                          english: 'Could not refresh notifications.',
                          arabic: 'تعذّر تحديث الإشعارات',
                        ),
                      ),
                      ValueListenableBuilder<int>(
                        valueListenable: _pendingChanges,
                        builder: (_, _, _) => TextButton(
                        onPressed: _pending.isEmpty ? () => _load() : null,
                        child: Text(
                          appText(
                            context,
                            english: 'Try again',
                            arabic: 'إعادة المحاولة',
                          ),
                        ),
                      ),
                      ),
                    ],
                  ),
                ),
              ),
            )
          : null,
      body: Directionality(
        textDirection: appUsesEnglish(context)
            ? TextDirection.ltr
            : TextDirection.rtl,
        child: MouseDragRefreshIndicator(
          onRefresh: () => _load(),
          child: ListView.builder(
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(
              insets.left + 16,
              appPageAdaptiveHeaderContentTopInset(context) + 16,
              insets.right + 16,
              (stale || selected != null ? 0 : insets.bottom) +
                  (hasStatusRow ? 32 : 56),
            ),
            itemCount: _items.length + (hasStatusRow ? 1 : 0),
            itemBuilder: (context, index) {
              if (index < _items.length) return _row(_items[index]);
              if (account == null && !_loading) {
                return _status(
                  appText(
                    context,
                    english: 'Sign in to see notifications.',
                    arabic: 'سجل الدخول لعرض الإشعارات',
                  ),
                );
              }
              if (_loading || _loadingMore) {
                return const Padding(
                  padding: EdgeInsets.all(32),
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              if (_error != null) {
                return Column(
                  children: [
                    _status(
                      appText(
                        context,
                        english: 'Could not load notifications.',
                        arabic: 'تعذر تحميل الإشعارات',
                      ),
                    ),
                    TextButton(
                      onPressed: () =>
                          _load(more: _error == _InboxFailure.append),
                      child: Text(
                        appText(
                          context,
                          english: 'Try again',
                          arabic: 'إعادة المحاولة',
                        ),
                      ),
                    ),
                  ],
                );
              }
              if (_hasMore) {
                return TextButton(
                  onPressed: () => _load(more: true),
                  child: Text(
                    appText(
                      context,
                      english: 'Load more',
                      arabic: 'تحميل المزيد',
                    ),
                  ),
                );
              }
              return _status(
                appText(
                  context,
                  english: 'No notifications',
                  arabic: 'لا يوجد إشعارات',
                ),
              );
            },
          ),
        ),
      ),
    );
    return PopScope<void>(
      canPop: selected == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _endSelection();
      },
      child: CallbackShortcuts(
        bindings: {
          if (selected != null)
            const SingleActivator(
              LogicalKeyboardKey.escape,
              includeRepeats: false,
            ): _endSelection,
        },
        child: scaffold,
      ),
    );
  }

  Widget _status(String text) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 16),
    child: Center(child: Text(text, textAlign: TextAlign.center)),
  );

  Widget _row(AnimeWitcherNotification item) {
    final selected = _selected;
    return _NotificationRow(
      key: ValueKey(item.path),
      item: item,
      pendingPaths: _pending,
      pendingChanges: _pendingChanges,
      selectedPaths: selected,
      selectionChanges: selected == null ? null : _selectionChanges,
      onStartSelection: _loading || selected != null
          ? null
          : () => _beginSelection(item),
      onToggleSelection: selected == null || _applyingSelection
          ? null
          : () => _toggleSelection(item),
      onAction: _loading || selected != null
          ? null
          : (item, action) {
              if (action == 'select') {
                _beginSelection(item);
              } else {
                _act(item, action);
              }
            },
    );
  }
}

class _InboxSelectionBar extends StatelessWidget {
  const _InboxSelectionBar({
    required this.count,
    required this.allLoaded,
    required this.busy,
    required this.retry,
    required this.retryNoticeKey,
    required this.onSelectAll,
    required this.onAction,
  });

  final int count;
  final bool allLoaded;
  final bool busy;
  final _BulkInboxAction? retry;
  final Key retryNoticeKey;
  final VoidCallback onSelectAll;
  final ValueChanged<_BulkInboxAction> onAction;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerHigh,
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.38,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Column(
              children: [
                Semantics(
                  liveRegion: true,
                  child: Text(
                    appText(
                      context,
                      english: busy ? 'Applying changes…' : 'Selected: $count',
                      arabic: busy ? 'جارٍ تطبيق التغيير…' : 'المحددة: $count',
                    ),
                  ),
                ),
                if (retry != null)
                  Semantics(
                    key: retryNoticeKey,
                    liveRegion: true,
                    child: Text(
                      appText(
                        context,
                        english:
                            'Could not update the remaining notifications.',
                        arabic: 'تعذّر تنفيذ العملية على الإشعارات المتبقية.',
                      ),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: colors.error),
                    ),
                  ),
                Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  children: [
                    TextButton(
                      onPressed: busy ? null : onSelectAll,
                      child: Text(
                        appText(
                          context,
                          english: allLoaded
                              ? 'Deselect all loaded'
                              : 'Select all loaded',
                          arabic: allLoaded
                              ? 'إلغاء تحديد المعروض'
                              : 'تحديد المعروض',
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    TextButton(
                      onPressed: busy || count == 0
                          ? null
                          : () => onAction(_BulkInboxAction.markViewed),
                      child: Text(
                        appText(
                          context,
                          english: 'Mark as read',
                          arabic: 'تعيين كمقروء',
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    TextButton(
                      onPressed: busy || count == 0
                          ? null
                          : () => onAction(_BulkInboxAction.delete),
                      style: TextButton.styleFrom(
                        foregroundColor: colors.error,
                      ),
                      child: Text(
                        appText(context, english: 'Delete', arabic: 'حذف'),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    if (retry case final action?)
                      TextButton(
                        onPressed: () => onAction(action),
                        child: Text(
                          appText(
                            context,
                            english: 'Retry',
                            arabic: 'إعادة المحاولة',
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// The sliver owns this state; there is no separate inbox-wide row cache.
// The avatar and message do not depend on clicked or a pending write. Keep
// their widgets stable but recompute the relative time when the row builds.
class _NotificationRow extends StatefulWidget {
  const _NotificationRow({
    required super.key,
    required this.item,
    required this.pendingPaths,
    required this.pendingChanges,
    required this.selectedPaths,
    required this.selectionChanges,
    required this.onStartSelection,
    required this.onToggleSelection,
    required this.onAction,
  });

  final AnimeWitcherNotification item;
  final Set<String> pendingPaths;
  final Listenable pendingChanges;
  final Set<String>? selectedPaths;
  final Listenable? selectionChanges;
  final bool Function()? onStartSelection;
  final VoidCallback? onToggleSelection;
  final void Function(AnimeWitcherNotification item, String action)? onAction;

  @override
  State<_NotificationRow> createState() => _NotificationRowState();
}

class _NotificationRowState extends State<_NotificationRow> {
  late Widget _message;
  bool? _largeType;
  bool _english = false;
  bool? _selected;
  late bool _busy;
  Object? _renderedTimeBucket;

  bool get _currentBusy => widget.pendingPaths.contains(widget.item.path);

  bool? get _currentSelection => widget.selectedPaths?.contains(widget.item.path);

  @override
  void initState() {
    super.initState();
    _selected = _currentSelection;
    _busy = _currentBusy;
    widget.pendingChanges.addListener(_updatePending);
    widget.selectionChanges?.addListener(_updateSelection);
  }

  void _updatePending() {
    final busy = _currentBusy;
    // Preserve the incidental timestamp refresh of the old inbox build.
    // A stable bucket needs no string formatting or row reconstruction.
    if (busy != _busy ||
        relativeTimeBucket(widget.item.date) != _renderedTimeBucket) {
      setState(() => _busy = busy);
    }
  }

  void _updateSelection() {
    final selected = _currentSelection;
    if (selected != _selected) setState(() => _selected = selected);
  }

  @override
  void dispose() {
    widget.pendingChanges.removeListener(_updatePending);
    widget.selectionChanges?.removeListener(_updateSelection);
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final largeType = MediaQuery.textScalerOf(context).scale(14) > 18;
    final english = appUsesEnglish(context);
    if (_largeType != largeType || _english != english) {
      _largeType = largeType;
      _english = english;
      _message = _buildMessage(widget.item);
    }
  }

  late Widget _avatar = _NotificationAvatar(
    photoUrl: widget.item.actorPhotoUrl,
  );

  @override
  void didUpdateWidget(covariant _NotificationRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.pendingChanges, widget.pendingChanges)) {
      oldWidget.pendingChanges.removeListener(_updatePending);
      widget.pendingChanges.addListener(_updatePending);
    }
    _busy = _currentBusy;
    if (!identical(oldWidget.selectionChanges, widget.selectionChanges)) {
      oldWidget.selectionChanges?.removeListener(_updateSelection);
      widget.selectionChanges?.addListener(_updateSelection);
    }
    // Account replacement, mode boundaries and acknowledged bulk mutations
    // arrive as new row configurations, not as an in-mode selection tick.
    _selected = _currentSelection;
    final old = oldWidget.item;
    final item = widget.item;
    if (identical(old, item)) return;
    if (old.type != item.type ||
        old.actorName != item.actorName ||
        old.actorNameIsFallback != item.actorNameIsFallback ||
        old.contextName != item.contextName) {
      _message = _buildMessage(item);
    }
    if (old.actorPhotoUrl != item.actorPhotoUrl) {
      _avatar = _NotificationAvatar(photoUrl: item.actorPhotoUrl);
    }
  }

  Widget _buildMessage(AnimeWitcherNotification item) {
    final action = item.displayAction(english: _english);
    return Text.rich(
      TextSpan(
        children: action == null
            ? [
                TextSpan(
                  text: _english
                      ? 'Update the app to view this notification.'
                      : item.message,
                ),
              ]
            : [
                TextSpan(
                  text: item.displayActorName(english: _english),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                TextSpan(text: ' $action'),
                if (item.contextName != null)
                  TextSpan(
                    text: ' • ${item.contextName}',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
              ],
      ),
      maxLines: _largeType == true ? null : 3,
      overflow: _largeType == true ? TextOverflow.clip : TextOverflow.ellipsis,
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final busy = _busy;
    final now = DateTime.now();
    _renderedTimeBucket = relativeTimeBucket(item.date, now: now);
    final onAction = widget.onAction;
    final selected = _selected;
    final colors = Theme.of(context).colorScheme;
    final selectionInk = selected == true ? colors.onSecondaryContainer : null;
    final card = Card(
      margin: const EdgeInsets.only(bottom: 10),
      elevation: 0,
      color: selected == true
          ? colors.secondaryContainer
          : item.clicked
          ? colors.surfaceContainerLow
          : colors.primaryContainer.withValues(alpha: 0.25),
      clipBehavior: Clip.antiAlias,
      child: TouchLongPressInkWell(
        onTap: busy
            ? null
            : selected != null
            ? widget.onToggleSelection
            : onAction == null
            ? null
            : () => onAction(item, 'open'),
        onLongPress: busy ? null : widget.onStartSelection,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(6, 14, 14, 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AnimeWitcherProfileLink(
                profileId: item.actorProfileId,
                enabled: !busy && selected == null,
                child: Stack(
                  children: [
                    _avatar,
                    if (!item.clicked)
                      PositionedDirectional(
                        end: 0,
                        bottom: 0,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.surface,
                            shape: BoxShape.circle,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(2),
                            child: Icon(
                              Icons.circle,
                              size: 10,
                              color: colors.onSurface,
                              semanticLabel: appText(
                                context,
                                english: 'Unread',
                                arabic: 'غير مقروء',
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (selectionInk == null)
                      _message
                    else
                      DefaultTextStyle.merge(
                        style: TextStyle(color: selectionInk),
                        child: _message,
                      ),
                    if (item.date != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        formatRelativeTime(
                          item.date,
                          english: appUsesEnglish(context),
                          now: now,
                        ),
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: selectionInk ?? colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              SizedBox.square(
                dimension: kMinInteractiveDimension,
                child: selected != null
                    ? ExcludeSemantics(
                        child: Icon(
                          selected
                              ? Icons.check_box_rounded
                              : Icons.check_box_outline_blank_rounded,
                          color: selectionInk,
                        ),
                      )
                    : busy
                    ? const Center(
                        child: SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    : PopupMenuButton<String>(
                        tooltip: appText(
                          context,
                          english: 'Notification options',
                          arabic: 'خيارات الإشعار',
                        ),
                        icon: const Icon(Icons.more_vert_rounded),
                        enabled: onAction != null,
                        onSelected: (action) => onAction?.call(item, action),
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            value: 'select',
                            child: Text(
                              appText(
                                context,
                                english: 'Select',
                                arabic: 'تحديد',
                              ),
                            ),
                          ),
                          if (!item.clicked)
                            PopupMenuItem(
                              value: 'viewed',
                              child: Text(
                                appText(
                                  context,
                                  english: 'Mark as read',
                                  arabic: 'تمت المشاهدة',
                                ),
                              ),
                            ),
                          PopupMenuItem(
                            value: 'delete',
                            child: Text(
                              appText(
                                context,
                                english: 'Delete',
                                arabic: 'حذف',
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
    return selected == null ? card : Semantics(selected: selected, child: card);
  }
}

class _NotificationAvatar extends StatelessWidget {
  const _NotificationAvatar({required this.photoUrl});

  final String? photoUrl;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return CircleAvatar(
      radius: 23,
      backgroundColor: colors.surfaceContainerHighest,
      foregroundColor: colors.onSurfaceVariant,
      child: photoUrl == null
          ? const Icon(Icons.person_outline_rounded)
          : ClipOval(
              child: Image(
                image: avatarImage(context, photoUrl, radius: 23)!,
                width: 46,
                height: 46,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) =>
                    const Icon(Icons.person_outline_rounded),
              ),
            ),
    );
  }
}
