import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/account/animewitcher_account_models.dart';
import '../../../core/account/animewitcher_notification_models.dart';
import '../../../core/account/firestore_rest_client.dart';
import '../../../core/services/notification_service.dart';
import '../../../core/utils/request_generation.dart';
import '../../../core/utils/avatar_image.dart';
import '../../../core/utils/relative_time.dart';
import '../../../shared/widgets/account_notifications_button.dart';
import '../../../shared/widgets/app_page_header.dart';
import '../../../shared/widgets/mouse_drag_refresh_indicator.dart';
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

class _NotificationsState
    extends ConsumerState<AnimeWitcherNotificationsScreen> {
  final _scroll = ScrollController();
  final _generation = RequestGeneration();
  final _pending = <String>{};
  List<AnimeWitcherNotification> _items = [];
  FirestoreDocument? _cursor;
  CancelToken? _pageRead;
  bool _loading = true;
  bool _initialLoadScheduled = false;
  bool _loadingMore = false;
  bool _hasMore = false;
  _InboxFailure? _error;
  Future<void>? _refresh;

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
    _scroll.addListener(_onScroll);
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
    _scroll.dispose();
    super.dispose();
  }

  void _cancelPageRead() {
    final retired = _pageRead;
    _pageRead = null;
    retired?.cancel('Inbox page read retired');
  }

  bool _current(int generation, String? accountId) =>
      mounted && _generation.isCurrent(generation) && _accountId == accountId;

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
    if (accountId == null) {
      setState(() => _loading = false);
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
            message: 'تعذر تحديث عداد الإشعارات',
            type: ToastType.error,
            actionLabel: 'إعادة المحاولة',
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
        _pending.contains(item.path) ||
        !_items.contains(item)) {
      return;
    }
    final generation = _generation.current;
    final accountId = _accountId;
    if (accountId == null) return;
    setState(() => _pending.add(item.path));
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
          _showError('المحتوى غير متاح أو تم حذفه');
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
          'notification-target-reference' =>
            'رابط الإشعار غير صالح أو غير مدعوم',
          'notification-target-hidden' => 'هذا المحتوى غير متاح للعرض حالياً',
          'notification-target-content' =>
            'تعذر قراءة محتوى التعليق أو المراجعة',
          _ => 'تعذر تنفيذ العملية، حاول مرة أخرى',
        });
      }
    } finally {
      if (_current(generation, accountId)) {
        setState(() => _pending.remove(item.path));
      }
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
        _items = [];
        _loading = true;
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
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppPageAppBar.adaptive(
        context,
        title: 'الإشعارات',
        titleActionClearance: 56,
        actions: [
          IconButton(
            tooltip: 'تحديث',
            onPressed: _loading || _pending.isNotEmpty ? null : () => _load(),
            icon: _loading && _items.isNotEmpty
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      semanticsLabel: 'جارٍ التحديث',
                    ),
                  )
                : const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      bottomNavigationBar: stale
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
                      const Text('تعذّر تحديث الإشعارات'),
                      TextButton(
                        onPressed: _pending.isEmpty ? () => _load() : null,
                        child: const Text('إعادة المحاولة'),
                      ),
                    ],
                  ),
                ),
              ),
            )
          : null,
      body: Directionality(
        textDirection: TextDirection.rtl,
        child: MouseDragRefreshIndicator(
          onRefresh: () => _load(),
          child: ListView.builder(
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(
              insets.left + 16,
              appPageAdaptiveHeaderContentTopInset(context) + 16,
              insets.right + 16,
              (stale ? 0 : insets.bottom) + (hasStatusRow ? 32 : 56),
            ),
            itemCount: _items.length + (hasStatusRow ? 1 : 0),
            itemBuilder: (context, index) {
              if (index < _items.length) return _row(_items[index]);
              if (account == null && !_loading) {
                return _status('سجل الدخول لعرض الإشعارات');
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
                    _status('تعذر تحميل الإشعارات'),
                    TextButton(
                      onPressed: () =>
                          _load(more: _error == _InboxFailure.append),
                      child: const Text('إعادة المحاولة'),
                    ),
                  ],
                );
              }
              if (_hasMore) {
                return TextButton(
                  onPressed: () => _load(more: true),
                  child: const Text('تحميل المزيد'),
                );
              }
              return _status('لا يوجد إشعارات');
            },
          ),
        ),
      ),
    );
  }

  Widget _status(String text) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 16),
    child: Center(child: Text(text, textAlign: TextAlign.center)),
  );

  Widget _row(AnimeWitcherNotification item) => _NotificationRow(
    key: ValueKey(item.path),
    item: item,
    busy: _pending.contains(item.path),
    onAction: _loading ? null : _act,
  );
}

// The sliver owns this state; there is no separate inbox-wide row cache.
// The avatar and message do not depend on clicked or a pending write. Keep
// their widgets stable but recompute the relative time when the row builds.
class _NotificationRow extends StatefulWidget {
  const _NotificationRow({
    required super.key,
    required this.item,
    required this.busy,
    required this.onAction,
  });

  final AnimeWitcherNotification item;
  final bool busy;
  final void Function(AnimeWitcherNotification item, String action)? onAction;

  @override
  State<_NotificationRow> createState() => _NotificationRowState();
}

class _NotificationRowState extends State<_NotificationRow> {
  late Widget _message;
  bool? _largeType;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final largeType = MediaQuery.textScalerOf(context).scale(14) > 18;
    if (_largeType != largeType) {
      _largeType = largeType;
      _message = _buildMessage(widget.item);
    }
  }

  late Widget _avatar = _NotificationAvatar(
    photoUrl: widget.item.actorPhotoUrl,
  );

  @override
  void didUpdateWidget(covariant _NotificationRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget.item;
    final item = widget.item;
    if (identical(old, item)) return;
    if (old.type != item.type ||
        old.actorName != item.actorName ||
        old.contextName != item.contextName) {
      _message = _buildMessage(item);
    }
    if (old.actorPhotoUrl != item.actorPhotoUrl) {
      _avatar = _NotificationAvatar(photoUrl: item.actorPhotoUrl);
    }
  }

  Widget _buildMessage(AnimeWitcherNotification item) {
    final action = item.actionText;
    return Text.rich(
      TextSpan(
        children: action == null
            ? [TextSpan(text: item.message)]
            : [
                TextSpan(
                  text: item.actorName,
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
    final busy = widget.busy;
    final onAction = widget.onAction;
    final colors = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      elevation: 0,
      color: item.clicked
          ? colors.surfaceContainerLow
          : colors.primaryContainer.withValues(alpha: 0.25),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: busy || onAction == null ? null : () => onAction(item, 'open'),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(6, 14, 14, 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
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
                            semanticLabel: 'غير مقروء',
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _message,
                    if (item.date != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        formatArabicRelativeTime(item.date),
                        style: Theme.of(context).textTheme.bodySmall
                            ?.copyWith(color: colors.onSurfaceVariant),
                      ),
                    ],
                  ],
                ),
              ),
              SizedBox.square(
                dimension: kMinInteractiveDimension,
                child: busy
                    ? const Center(
                        child: SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    : PopupMenuButton<String>(
                        tooltip: 'خيارات الإشعار',
                        icon: const Icon(Icons.more_vert_rounded),
                        enabled: onAction != null,
                        onSelected: (action) => onAction?.call(item, action),
                        itemBuilder: (_) => [
                          if (!item.clicked)
                            const PopupMenuItem(
                              value: 'viewed',
                              child: Text('تمت المشاهدة'),
                            ),
                          const PopupMenuItem(
                            value: 'delete',
                            child: Text('حذف'),
                          ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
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
