import 'package:flutter/material.dart';
import 'package:animewitcher/core/utils/localized_text.dart';

import 'comment_edit_dialog.dart';
import 'comment_pager.dart';
import 'comment_screen_messages.dart';

import 'package:animewitcher/shared/widgets/mouse_drag_refresh_indicator.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:animewitcher/shared/widgets/apple_liquid_glass.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/account/animewitcher_account_models.dart';
import '../../../core/account/animewitcher_comment_models.dart';
import '../../../core/account/firestore_rest_client.dart';
import '../../../core/utils/relative_time.dart';
import 'widgets/animewitcher_account_activity_card.dart';
import 'widgets/animewitcher_comment_sort_control.dart';
import 'widgets/animewitcher_own_comment_menu.dart';
import 'widgets/comment_list_skeleton.dart';

const Key kMyCommentsSortButtonKey = kAnimeWitcherCommentSortControlKey;
const Key kMyCommentsTitleKey = Key('my-comments-title');

typedef _ConfirmedCommentFields = ({
  String? text,
  bool? spoiler,
  bool? repliesClosed,
});

class AnimeWitcherMyCommentsScreen extends ConsumerStatefulWidget {
  const AnimeWitcherMyCommentsScreen({super.key, this.isReviews = false});

  final bool isReviews;

  @override
  ConsumerState<AnimeWitcherMyCommentsScreen> createState() =>
      _AnimeWitcherMyCommentsScreenState();
}

class _AnimeWitcherMyCommentsScreenState
    extends ConsumerState<AnimeWitcherMyCommentsScreen>
    with CommentScreenMessages<AnimeWitcherMyCommentsScreen> {
  int get _pageSize => widget.isReviews ? kAnimeWitcherReviewsPageSize : 20;

  bool get _isReviews => widget.isReviews;

  late final ScrollController _scrollController;
  final Set<String> _busyComments = <String>{};

  CommentPager _pager = CommentPager();
  AnimeWitcherCommentSort _sort = AnimeWitcherCommentSort.newest;
  Future<bool>? _activePageRead;
  Set<String>? _deletedDuringPageRead;
  Map<String, _ConfirmedCommentFields>? _updatedDuringPageRead;

  String get _editDialogTitle => _isReviews
      ? appText(context, english: 'Edit review', arabic: 'تعديل المراجعة')
      : appText(context, english: 'Edit comment', arabic: 'تعديل التعليق');

  String get _editHint => _isReviews
      ? appText(context, english: 'Write a review…', arabic: 'اكتب مراجعة...')
      : appText(
          context,
          english: 'Write your comment…',
          arabic: 'اكتب التعليق...',
        );

  String get _editedMessage => _isReviews
      ? appText(
          context,
          english: 'Review updated.',
          arabic: 'تم تعديل المراجعة.',
        )
      : appText(
          context,
          english: 'Comment updated.',
          arabic: 'تم تعديل التعليق.',
        );

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController()..addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadInitial();
    });
  }

  @override
  void dispose() {
    _clearPageRead();
    _scrollController
      ..removeListener(_onScroll)
      ..dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_pager.shouldLoadMore(_scrollController)) _loadMore();
  }

  Future<AnimeWitcherCommentPage> _fetchPage(FirestoreDocument? cursor) {
    final sort = _sort;
    final service = ref.read(animeWitcherAccountServiceProvider);
    return _isReviews
        ? service.loadMyReviews(sort: sort, cursor: cursor, limit: _pageSize)
        : service.loadMyComments(sort: sort, cursor: cursor, limit: _pageSize);
  }

  Future<void> _loadInitial() async {
    if (!mounted) return;
    final pager = _pager;
    final future = pager.loadInitial(_fetchPage);
    await _publishPageRead(pager, future);
  }

  Future<void> _loadMore() async {
    if (_pager.loadingInitial || _pager.loadingMore || !_pager.hasMore) {
      return;
    }
    final pager = _pager;
    final future = pager.loadMore(
      _fetchPage,
      onError: (error) {
        if (_currentPager(pager)) {
          showCommentMessage(_errorText(error), isError: true);
        }
      },
    );
    await _publishPageRead(pager, future);
  }

  Future<void> _publishPageRead(CommentPager pager, Future<bool> read) async {
    _clearPageRead();
    _activePageRead = read;
    setState(() {});
    final applied = await read;
    if (!identical(_activePageRead, read)) return;
    final deleted = _deletedDuringPageRead;
    final updated = _updatedDuringPageRead;
    _clearPageRead();
    if (!applied || !_currentPager(pager)) return;

    // A held response can predate an already confirmed write. Reconcile
    // matching rows before painting, keeping the page's order and cursor.
    setState(() {
      if (deleted != null) {
        for (final path in deleted) {
          pager.removePath(path);
        }
      }
      if (updated != null) {
        for (final entry in updated.entries) {
          _patchCommentFields(pager, entry.key, entry.value);
        }
      }
    });
  }

  void _clearPageRead() {
    _activePageRead = null;
    _deletedDuringPageRead = null;
    _updatedDuringPageRead = null;
  }

  Future<void> _changeSort(String value) async {
    final sort = AnimeWitcherCommentSort.fromNameOr(value, _sort);
    if (sort == _sort) return;
    setState(() => _sort = sort);
    // Retire the old cursor before the jump notifies the pagination listener.
    final load = _loadInitial();
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
    await load;
  }

  Future<void> _handleAction(
    AnimeWitcherComment comment,
    AnimeWitcherOwnCommentMenuAction action,
  ) async {
    if (!mounted || _busyComments.contains(comment.path)) return;
    switch (action) {
      case AnimeWitcherOwnCommentMenuAction.edit:
        await _editComment(comment);
        return;
      case AnimeWitcherOwnCommentMenuAction.delete:
        await _deleteComment(comment);
        return;
      case AnimeWitcherOwnCommentMenuAction.closeReplies:
        await _closeReplies(comment);
        return;
    }
  }

  bool _currentPager(CommentPager pager) => mounted && identical(pager, _pager);

  Future<void> _editComment(AnimeWitcherComment comment) async {
    final pager = _pager;
    final draft = await showCommentEditDialog(
      context,
      title: _editDialogTitle,
      hint: _editHint,
      initialText: comment.text,
      initialSpoiler: comment.spoiler,
      isReview: _isReviews,
    );
    if (draft == null || !_beginCommentUpdate(pager, comment.path)) return;
    try {
      final updated = await ref
          .read(animeWitcherAccountServiceProvider)
          .updateOwnComment(comment, draft.text, spoiler: draft.spoiler);
      if (!_currentPager(pager)) return;
      _commitCommentFields(
        updated.path,
        text: updated.text,
        spoiler: comment.isReview ? null : updated.spoiler,
      );
      showCommentMessage(_editedMessage);
    } catch (error) {
      if (_currentPager(pager))
        showCommentMessage(_errorText(error), isError: true);
    } finally {
      _endCommentUpdate(pager, comment.path);
    }
  }

  Future<void> _deleteComment(AnimeWitcherComment comment) async {
    final pager = _pager;
    final confirmed = await confirmAnimeWitcherOwnCommentDeletion(context);
    if (!confirmed || !_beginCommentUpdate(pager, comment.path)) return;
    try {
      await ref
          .read(animeWitcherAccountServiceProvider)
          .deleteOwnComment(comment);
      if (!_currentPager(pager)) return;
      setState(() {
        pager.removePath(comment.path);
        if (_activePageRead != null) {
          (_deletedDuringPageRead ??= <String>{}).add(comment.path);
        }
      });
      showCommentMessage(
        appText(
          context,
          english: 'Comment deleted.',
          arabic: 'تم حذف التعليق.',
        ),
      );
    } catch (error) {
      if (_currentPager(pager))
        showCommentMessage(_errorText(error), isError: true);
    } finally {
      _endCommentUpdate(pager, comment.path);
    }
  }

  Future<void> _closeReplies(AnimeWitcherComment comment) async {
    final pager = _pager;
    if (comment.repliesClosed) return;
    final confirmed = await confirmAnimeWitcherOwnCommentRepliesOff(context);
    if (!confirmed || !_beginCommentUpdate(pager, comment.path)) return;
    try {
      final updated = await ref
          .read(animeWitcherAccountServiceProvider)
          .closeOwnCommentReplies(comment);
      if (!_currentPager(pager)) return;
      _commitCommentFields(updated.path, repliesClosed: updated.repliesClosed);
      showCommentMessage(
        appText(
          context,
          english: 'Replies turned off.',
          arabic: 'تم منع الردود.',
        ),
      );
    } catch (error) {
      if (_currentPager(pager))
        showCommentMessage(_errorText(error), isError: true);
    } finally {
      _endCommentUpdate(pager, comment.path);
    }
  }

  void _commitCommentFields(
    String path, {
    String? text,
    bool? spoiler,
    bool? repliesClosed,
  }) {
    setState(() {
      _patchCommentFields(_pager, path, (
        text: text,
        spoiler: spoiler,
        repliesClosed: repliesClosed,
      ));
      if (_activePageRead == null) return;
      // A newer read started after this write does not need this overlay.
      final changes = _updatedDuringPageRead ??= {};
      final previous = changes[path];
      changes[path] = (
        text: text ?? previous?.text,
        spoiler: spoiler ?? previous?.spoiler,
        repliesClosed: repliesClosed ?? previous?.repliesClosed,
      );
    });
  }

  void _patchCommentFields(
    CommentPager pager,
    String path,
    _ConfirmedCommentFields fields,
  ) {
    final items = pager.items;
    final index = items.indexWhere((item) => item.path == path);
    if (index < 0) return;
    // The mutation result otherwise carries the old action row. Keep the
    // current page's counters, ownership and other unchanged fields.
    pager.replaceAt(
      index,
      items[index].copyWith(
        text: fields.text,
        spoiler: fields.spoiler,
        repliesClosed: fields.repliesClosed,
      ),
    );
  }

  bool _beginCommentUpdate(CommentPager pager, String path) {
    // Recheck after the dialog: a stale choice must not start another write
    // or clear the busy state owned by the request already on this path.
    if (!_currentPager(pager) || _busyComments.contains(path)) return false;
    setState(() => _busyComments.add(path));
    return true;
  }

  void _endCommentUpdate(CommentPager pager, String path) {
    if (_currentPager(pager)) setState(() => _busyComments.remove(path));
  }

  String _sortTooltip() => _isReviews
      ? appText(context, english: 'Sort reviews', arabic: 'ترتيب المراجعات')
      : appText(context, english: 'Sort comments', arabic: 'ترتيب التعليقات');

  String _screenTitle() => ((_isReviews
      ? appText(context, english: 'My reviews', arabic: 'مراجعاتي')
      : appText(context, english: 'My comments', arabic: 'تعليقاتي')));

  @override
  Widget build(BuildContext context) {
    ref.listen(
      animeWitcherAccountControllerProvider.select(
        (account) => account.asData?.value.profile?.documentId,
      ),
      (previous, next) {
        if (previous == next) return;
        _pager = CommentPager();
        _clearPageRead();
        _busyComments.clear();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _loadInitial();
        });
      },
    );
    ref.watch(animeWitcherAccountControllerProvider);

    final usePersistentGlass = appleUsesPersistentLiquidGlassHeader;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppPageAppBar(
        title: _screenTitle(),
        titleKey: kMyCommentsTitleKey,
        onBack: () => Navigator.of(context).maybePop(),
        actions: usePersistentGlass
            ? const <Widget>[]
            : AnimeWitcherCommentSortControl.appBarActions(
                tooltip: _sortTooltip(),
                selectedValue: _sort.name,
                items: AnimeWitcherCommentSortControl.menuItems(
                  english: appUsesEnglish(context),
                ),
                onSelected: _changeSort,
              ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: _buildBody(),
        ),
      ),
    );
  }

  Widget _buildBody() {
    final topInset = appPageHeaderContentTopInset(context);
    if (_pager.loadingInitial) {
      return CommentListSkeleton(topInset: topInset, mine: true);
    }
    if (_pager.loadError != null && _pager.items.isEmpty) {
      return _MyCommentsError(
        message: _errorText(_pager.loadError!),
        retryLabel: appText(
          context,
          english: 'Try again',
          arabic: 'إعادة المحاولة',
        ),
        onRetry: _loadInitial,
      );
    }
    if (_pager.items.isEmpty) {
      return MouseDragRefreshIndicator(
        onRefresh: _loadInitial,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.only(top: topInset),
          children: [
            SizedBox(height: MediaQuery.sizeOf(context).height * 0.26),
            const Icon(Icons.forum_outlined, size: 46),
            const SizedBox(height: 12),
            Text(
              ((_isReviews
                  ? appText(
                      context,
                      english: 'You haven’t written any reviews yet.',
                      arabic: 'لم تكتب أي مراجعات بعد.',
                    )
                  : appText(
                      context,
                      english: 'You haven’t written any comments yet.',
                      arabic: 'لم تكتب أي تعليقات بعد.',
                    ))),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    return MouseDragRefreshIndicator(
      onRefresh: _loadInitial,
      child: ListView.separated(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(12, topInset + 12, 12, 28),
        itemCount:
            _pager.items.length +
            (_pager.hasMore || _pager.loadingMore ? 1 : 0),
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (context, index) {
          if (index >= _pager.items.length) {
            // Keep the prefetch sentinel small while no request is running.
            if (!_pager.loadingMore) return const SizedBox(height: 60);
            return const CommentListSkeleton.footer(mine: true);
          }
          final comment = _pager.items[index];
          return _OwnActivityRow(
            key: ValueKey(comment.path),
            comment: comment,
            isReviews: _isReviews,
            busy: _busyComments.contains(comment.path),
            pager: _pager,
            onAction: _handleAction,
          );
        },
      ),
    );
  }

  String _errorText(Object error) {
    if (error is AnimeWitcherAccountException) {
      return switch (error.code) {
        'not-signed-in' => appText(
          context,
          english: 'Sign in to continue.',
          arabic: 'يجب تسجيل الدخول.',
        ),
        'comment-empty' => appText(
          context,
          english: 'Enter some text.',
          arabic: 'اكتب نصًا.',
        ),
        'comment-too-long' => appText(
          context,
          english: 'Use no more than 500 characters.',
          arabic: 'الحد الأعلى للنص 500 حرف.',
        ),
        'comment-banned' => appText(
          context,
          english: 'You are blocked from posting comments.',
          arabic: 'تم حظرك من التعليق.',
        ),
        'comment-account-too-new' => appText(
          context,
          english: 'Your account must be at least 7 days old.',
          arabic: 'يجب أن يمر 7 أيام على إنشاء الحساب.',
        ),
        'permission-denied' => appText(
          context,
          english: 'This comment cannot be edited.',
          arabic: 'لا يمكن تعديل هذا التعليق.',
        ),
        'review-exists' => appText(
          context,
          english: 'You can only leave one review for this anime.',
          arabic: 'لديك مراجعة واحدة فقط على هذا الأنمي.',
        ),
        _ =>
          appUsesEnglish(context)
              ? 'Something went wrong. Try again.'
              : error.message,
      };
    }
    return appText(
      context,
      english: 'Something went wrong. Try again.',
      arabic: 'حدث خطأ. حاول مرة أخرى.',
    );
  }
}

/// A sliver update still reconciles its viewport when the footer or another
/// row changes. Retain just this mounted row's unchanged card configuration
/// rather than rebuilding its whole interactive activity subtree. No cache of
/// offscreen/account data is kept outside the existing list elements.
class _OwnActivityRow extends StatefulWidget {
  const _OwnActivityRow({
    super.key,
    required this.comment,
    required this.isReviews,
    required this.busy,
    required this.pager,
    required this.onAction,
  });

  final AnimeWitcherComment comment;
  final bool isReviews;
  final bool busy;
  final CommentPager pager;
  final Future<void> Function(
    AnimeWitcherComment,
    AnimeWitcherOwnCommentMenuAction,
  ) onAction;

  @override
  State<_OwnActivityRow> createState() => _OwnActivityRowState();
}

class _OwnActivityRowState extends State<_OwnActivityRow> {
  AnimeWitcherAccountActivityCard? _card;
  Object? _timeBucket;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The menu is configured with localized copy here; the actual card
    // continues to react to all of its own inherited dependencies too.
    _card = null;
  }

  @override
  void didUpdateWidget(covariant _OwnActivityRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.pager, widget.pager) ||
        oldWidget.onAction != widget.onAction) {
      _card = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final comment = widget.comment;
    // Only stock, final-field models are safe to reuse by identity. Keep
    // virtual/custom comment reads and builds on their existing eager path.
    final immutable = comment.runtimeType == AnimeWitcherComment;
    final timeBucket = immutable ? relativeTimeBucket(comment.date) : null;
    final cached = _card;
    if (immutable &&
        cached != null &&
        identical(cached.comment, comment) &&
        cached.busy == widget.busy &&
        cached.isReviews == widget.isReviews &&
        _timeBucket == timeBucket) {
      return cached;
    }

    final onAction = widget.onAction;
    final card = AnimeWitcherAccountActivityCard(
      comment: comment,
      isReviews: widget.isReviews,
      busy: widget.busy,
      menu: buildAnimeWitcherOwnCommentMenu(
        context,
        repliesClosed: comment.repliesClosed,
        onSelected: (action) => onAction(comment, action),
      ),
    );
    _card = immutable ? card : null;
    _timeBucket = timeBucket;
    return card;
  }
}

class _MyCommentsError extends StatelessWidget {
  const _MyCommentsError({
    required this.message,
    required this.retryLabel,
    required this.onRetry,
  });

  final String message;
  final String retryLabel;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_rounded, size: 42),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded),
              label: Text(retryLabel),
            ),
          ],
        ),
      ),
    );
  }
}
