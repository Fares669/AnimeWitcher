import 'dart:async';

import 'comment_edit_dialog.dart';
import 'comment_thread_state.dart';
import '../../../core/utils/relative_time.dart';
import '../../../shared/widgets/confirm_dialog.dart';

import 'package:flutter/material.dart';
import 'package:animewitcher/core/utils/catalog_text_direction.dart';
import 'package:animewitcher/core/utils/localized_text.dart';
import 'package:animewitcher/shared/widgets/mouse_drag_refresh_indicator.dart';
import 'package:animewitcher/shared/widgets/apple_liquid_glass.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';

import 'animewitcher_replies_screen.dart';
import 'widgets/animewitcher_comment_sort_control.dart';
import 'widgets/comment_list_skeleton.dart';
import 'widgets/comment_context_tag.dart';
import 'widgets/comment_reaction_button.dart';
import '../../../core/utils/avatar_image.dart';

class AnimeWitcherCommentsScreen extends ConsumerStatefulWidget {
  const AnimeWitcherCommentsScreen({
    super.key,
    required this.target,
    this.showMangaTag = true,
  });

  final AnimeWitcherCommentTarget target;

  /// Shows the work link where the manga is not already known from its page.
  final bool showMangaTag;

  @override
  ConsumerState<AnimeWitcherCommentsScreen> createState() =>
      _AnimeWitcherCommentsScreenState();
}

typedef _CommentMutationOwner = ({
  AnimeWitcherAccountService service,
  Object? session,
  String collectionPath,
});

typedef _CommentPublishFailure = ({
  _CommentMutationOwner owner,
  Object error,
  bool previousDraft,
});

class _AnimeWitcherCommentsScreenState
    extends CommentThreadState<AnimeWitcherCommentsScreen> {
  _AnimeWitcherCommentsScreenState()
    : super(AnimeWitcherCommentSort.commentsDefault, _commentErrorText);

  int get _pageSize => _isReviews ? kAnimeWitcherReviewsPageSize : 20;

  bool get _isReviews => widget.target.isReviews;

  String _screenTitle() => _isReviews
      ? appText(context, english: 'Reviews', arabic: 'المراجعات')
      : appText(context, english: 'Comments', arabic: 'التعليقات');

  String _sortTooltip() => _isReviews
      ? appText(context, english: 'Sort reviews', arabic: 'ترتيب المراجعات')
      : appText(context, english: 'Sort comments', arabic: 'ترتيب التعليقات');

  String _emptyListText() => _isReviews
      ? appText(
          context,
          english: 'No published reviews yet.',
          arabic: 'لا توجد مراجعات منشورة بعد.',
        )
      : appText(
          context,
          english: 'No published comments yet.',
          arabic: 'لا توجد تعليقات منشورة بعد.',
        );

  String _composerHint() => _isReviews
      ? appText(context, english: 'Write a review…', arabic: 'اكتب مراجعة...')
      : appText(
          context,
          english: 'Write a comment…',
          arabic: 'اكتب تعليقًا...',
        );

  String _signInComposerText() => _isReviews
      ? appText(
          context,
          english: 'Sign in to AnimeWitcher to write a review.',
          arabic: 'سجّل الدخول إلى حساب AnimeWitcher لإضافة مراجعة.',
        )
      : appText(
          context,
          english: 'Sign in to AnimeWitcher to leave a comment.',
          arabic: 'سجّل الدخول إلى حساب AnimeWitcher لإضافة تعليق.',
        );

  String _publishedMessage() => _isReviews
      ? appText(
          context,
          english: 'Submitted for review.',
          arabic: 'جاري مراجعته.',
        )
      : appText(
          context,
          english: 'Your comment was submitted for review.',
          arabic: 'تم نشر تعليقك وهو قيد المراجعة.',
        );

  String _editDialogTitle() => _isReviews
      ? appText(context, english: 'Edit review', arabic: 'تعديل المراجعة')
      : appText(context, english: 'Edit comment', arabic: 'تعديل التعليق');

  String _editHint() => _isReviews
      ? appText(context, english: 'Write a review…', arabic: 'اكتب مراجعة...')
      : appText(
          context,
          english: 'Write your comment…',
          arabic: 'اكتب التعليق...',
        );

  String _editedMessage() => _isReviews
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

  final TextEditingController _commentController = TextEditingController();
  final Set<String> _revealedSpoilers = <String>{};
  final Set<String> _pendingLikes = <String>{};
  final _replyCountRequests = <String, Object>{};
  final Set<String> _pendingCommentActions = <String>{};
  bool _spoiler = false;
  bool _publishing = false;
  _CommentPublishFailure? _publishFailure;

  @override
  void initState() {
    super.initState();
    initThreadScroll();
    loadThreadAfterFirstFrame();
  }

  @override
  void dispose() {
    applePersistentGlassHeaderController.hide(this);
    disposeThreadScroll();
    _commentController.dispose();
    super.dispose();
  }

  @override
  Future<AnimeWitcherCommentPage> fetchThreadPage(FirestoreDocument? cursor) {
    final sort = threadSort;
    return ref
        .read(animeWitcherAccountServiceProvider)
        .loadComments(
          widget.target,
          sort: sort,
          cursor: cursor,
          limit: _pageSize,
        );
  }

  _CommentMutationOwner _mutationOwner() {
    final service = ref.read(animeWitcherAccountServiceProvider);
    return (
      service: service,
      session: service.animeLibrarySessionIdentity,
      collectionPath: widget.target.collectionPath,
    );
  }

  Future<void> _publish() async {
    if (_publishing) return;
    final draft = _commentController.text;
    final spoiler = _spoiler;
    final text = draft.trim();
    if (text.isEmpty) return;

    final target = widget.target;
    final owner = _mutationOwner();
    final route = ModalRoute.of(context);
    // Replies can cover this still-live draft. A committed Back or account
    // change retires its UI effects, even before the old widget is disposed.
    bool ownsResult() =>
        mounted && route?.isActive != false && owner == _mutationOwner();
    bool sameDraft() => _commentController.text == draft && _spoiler == spoiler;
    setState(() {
      _publishing = true;
      _publishFailure = null;
    });
    try {
      await owner.service.publishComment(
        target,
        text,
        spoiler: target.isReviews ? false : spoiler,
      );
      if (!ownsResult()) return;
      // The composer remains editable during a slow post. Only clear the
      // payload that actually finished, never the viewer's next draft.
      if (sameDraft()) {
        _commentController.clear();
        setState(() => _spoiler = false);
      }
      if (route?.isCurrent != false) showCommentMessage(_publishedMessage());
      await reloadThread();
    } catch (error) {
      if (!ownsResult()) return;
      setState(() {
        _publishFailure = (
          owner: owner,
          error: error,
          previousDraft: !sameDraft(),
        );
      });
    } finally {
      if (mounted && route?.isActive != false) {
        setState(() => _publishing = false);
      }
    }
  }

  Future<void> _toggleLike(AnimeWitcherComment comment) async {
    if (_pendingLikes.contains(comment.path)) return;
    final owner = _mutationOwner();
    final service = owner.service;

    if (!service.isSignedIn) {
      showCommentMessage(
        appText(
          context,
          english: 'Sign in to continue.',
          arabic: 'يجب تسجيل الدخول',
        ),
        isInfo: true,
      );
      return;
    }
    if (service.ownsComment(comment)) {
      return;
    }

    final route = ModalRoute.of(context);
    bool stillOwnsReaction() =>
        route?.isActive != false && owner == _mutationOwner();
    setState(() => _pendingLikes.add(comment.path));
    try {
      final updated = await service.toggleCommentLike(comment);
      if (!mounted || !stillOwnsReaction()) return;
      final index = pager.items.indexWhere((item) => item.path == comment.path);
      if (index < 0) return;
      // The write only acknowledges our marker; its payload is based on the
      // tapped row. Keep the latest text/counts, and don't apply a second
      // delta if the refresh already loaded this same marker.
      final current = pager.items[index];
      final liked = updated.likedByMe;
      if (current.likedByMe == liked) return;
      final likes = liked
          ? current.likes + 1
          : (current.likes - 1).clamp(0, 1 << 31).toInt();
      setState(
        () => pager.replaceAt(
          index,
          current.copyWith(likedByMe: liked, likes: likes),
        ),
      );
    } catch (error) {
      if (mounted && stillOwnsReaction()) {
        showCommentMessage(_commentErrorText(context, error), isError: true);
      }
    } finally {
      if (mounted) setState(() => _pendingLikes.remove(comment.path));
    }
  }

  // Keep the list and scroll alive. An accepted send makes only the
  // originating row eligible for one authoritative read after returning.
  Future<void> _openReplies(AnimeWitcherComment comment) async {
    final owner = _mutationOwner();
    final route = ModalRoute.of(context);
    var published = false;
    await AnimeWitcherRepliesScreen.open(
      context,
      comment,
      onReplyPublished: () {
        published = true;
      },
    );
    if (published) await _refreshReplyCount(comment, owner, route);
  }

  Future<void> _refreshReplyCount(
    AnimeWitcherComment comment,
    _CommentMutationOwner owner,
    Route<dynamic>? route,
  ) async {
    bool stillOwnsParent() =>
        mounted && route?.isActive != false && owner == _mutationOwner();
    if (owner.session == null || !stillOwnsParent() || pager.loadingInitial) {
      return;
    }
    final page = pager.items;
    final path = comment.path;
    if (!page.any((item) => item.path == path)) return;
    final request = Object();
    _replyCountRequests[path] = request;
    try {
      final count = await owner.service.loadCommentReplyCount(comment);
      if (!stillOwnsParent() ||
          !identical(_replyCountRequests[path], request) ||
          pager.loadingInitial ||
          !identical(pager.items, page) ||
          count == null ||
          count < 0) {
        return;
      }
      final index = pager.items.indexWhere((item) => item.path == path);
      if (index < 0) return;
      final current = pager.items[index];
      if (current.replies == count) return;
      setState(() => pager.replaceAt(index, current.copyWith(replies: count)));
    } catch (_) {
      // The reply was already accepted. A failed count read must not claim
      // the send failed or trigger another write/reload.
    } finally {
      if (identical(_replyCountRequests[path], request)) {
        _replyCountRequests.remove(path);
      }
    }
  }

  Future<void> _handleOwnCommentAction(
    AnimeWitcherComment comment,
    _OwnCommentAction action,
  ) async {
    switch (action) {
      case _OwnCommentAction.edit:
        await _editOwnComment(comment);
        return;
      case _OwnCommentAction.delete:
        await _deleteOwnComment(comment);
        return;
      case _OwnCommentAction.closeReplies:
        await _closeOwnCommentReplies(comment);
        return;
    }
  }

  Future<void> _editOwnComment(AnimeWitcherComment comment) async {
    final draft = await showCommentEditDialog(
      context,
      title: _editDialogTitle(),
      hint: _editHint(),
      initialText: comment.text,
      initialSpoiler: comment.spoiler,
      isReview: _isReviews,
    );
    if (draft == null || !mounted) return;
    _setCommentActionPending(comment.path, true);
    try {
      final updated = await ref
          .read(animeWitcherAccountServiceProvider)
          .updateOwnComment(comment, draft.text, spoiler: draft.spoiler);
      if (!mounted) return;
      _replaceComment(updated);
      showCommentMessage(_editedMessage());
    } catch (error) {
      if (mounted) {
        showCommentMessage(_commentErrorText(context, error), isError: true);
      }
    } finally {
      if (mounted) _setCommentActionPending(comment.path, false);
    }
  }

  Future<void> _deleteOwnComment(AnimeWitcherComment comment) async {
    final confirmed = await showConfirmDialog(
      context,
      title: appText(
        context,
        english: 'Delete comment?',
        arabic: 'حذف التعليق؟',
      ),
      message: appText(
        context,
        english: 'This cannot be undone.',
        arabic: 'لا يمكن التراجع عن حذف التعليق.',
      ),
      cancelLabel: appText(context, english: 'Cancel', arabic: 'إلغاء'),
      confirmLabel: appText(context, english: 'Delete', arabic: 'حذف'),
    );
    if (!confirmed || !mounted) return;

    _setCommentActionPending(comment.path, true);
    try {
      await ref
          .read(animeWitcherAccountServiceProvider)
          .deleteOwnComment(comment);
      if (!mounted) return;
      setState(() {
        pager.removePath(comment.path);
      });
      showCommentMessage(
        appText(
          context,
          english: 'Comment deleted.',
          arabic: 'تم حذف التعليق.',
        ),
      );
    } catch (error) {
      if (mounted) {
        showCommentMessage(_commentErrorText(context, error), isError: true);
      }
    } finally {
      if (mounted) _setCommentActionPending(comment.path, false);
    }
  }

  Future<void> _closeOwnCommentReplies(AnimeWitcherComment comment) async {
    if (comment.repliesClosed) return;

    final confirmed = await showConfirmDialog(
      context,
      title: appText(
        context,
        english: 'Turn off replies?',
        arabic: 'منع الردود؟',
      ),
      message: appText(
        context,
        english: 'This comment will no longer accept new replies.',
        arabic: 'لن يقبل هذا التعليق ردودًا جديدة.',
      ),
      cancelLabel: appText(context, english: 'Cancel', arabic: 'إلغاء'),
      confirmLabel: appText(context, english: 'Turn off', arabic: 'منع'),
      destructive: false,
    );
    if (!confirmed || !mounted) return;

    _setCommentActionPending(comment.path, true);
    try {
      final updated = await ref
          .read(animeWitcherAccountServiceProvider)
          .closeOwnCommentReplies(comment);
      if (!mounted) return;
      _replaceComment(updated);
      showCommentMessage(
        appText(
          context,
          english: 'Replies turned off.',
          arabic: 'تم منع الردود.',
        ),
      );
    } catch (error) {
      if (mounted) {
        showCommentMessage(_commentErrorText(context, error), isError: true);
      }
    } finally {
      if (mounted) _setCommentActionPending(comment.path, false);
    }
  }

  void _replaceComment(AnimeWitcherComment updated) {
    final index = pager.items.indexWhere((item) => item.path == updated.path);
    if (index < 0) return;
    setState(() => pager.replaceAt(index, updated));
  }

  void _setCommentActionPending(String path, bool pending) {
    setState(() {
      if (pending) {
        _pendingCommentActions.add(path);
      } else {
        _pendingCommentActions.remove(path);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final accountState = ref.watch(animeWitcherAccountControllerProvider);
    final service = ref.read(animeWitcherAccountServiceProvider);
    final isSignedIn =
        accountState.asData?.value.isSignedIn ?? service.isSignedIn;

    if (appleUsesPersistentLiquidGlassHeader) {
      final colors = Theme.of(context).colorScheme;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
        applePersistentGlassHeaderController.show(
          ApplePersistentGlassHeaderConfig(
            owner: this,
            route: ModalRoute.of(context),
            onBack: () => Navigator.of(context).pop(),
            backForegroundColor: colors.onSurface,
            backFallbackColor: colors.surfaceContainerHigh,
            allowInstantBoundaryMorph: true,
            toolbarTrailingInset:
                AnimeWitcherCommentSortControl.persistentTrailingInset,
            trailingButtons: AnimeWitcherCommentSortControl.persistentButtons(
              context: context,
              tooltip: _sortTooltip(),
              sort: threadSort,
              onSelected: selectThreadSort,
            ),
          ),
        );
      });
    }

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppPageAppBar(
        title: _screenTitle(),
        onBack: () => Navigator.of(context).pop(),
        actions: appleUsesPersistentLiquidGlassHeader
            ? const <Widget>[]
            : AnimeWitcherCommentSortControl.appBarActions(
                tooltip: _sortTooltip(),
                selectedValue: threadSort.name,
                items: AnimeWitcherCommentSortControl.menuItems(
                  english: appUsesEnglish(context),
                ),
                onSelected: selectThreadSort,
              ),
      ),
      body: Column(
        children: [
          Expanded(child: _buildCommentsBody(context)),
          _buildComposer(context, isSignedIn),
        ],
      ),
    );
  }

  Widget _buildCommentsBody(BuildContext context) {
    final topInset = appPageHeaderContentTopInset(context);
    if (pager.loadingInitial) {
      return CommentListSkeleton(topInset: topInset);
    }
    if (pager.loadError != null && pager.items.isEmpty) {
      return _CommentsLoadError(isReviews: _isReviews, onRetry: reloadThread);
    }
    if (pager.items.isEmpty) {
      return MouseDragRefreshIndicator(
        onRefresh: reloadThread,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.only(top: topInset),
          children: [
            SizedBox(height: MediaQuery.sizeOf(context).height * 0.25),
            Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                _emptyListText(),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return MouseDragRefreshIndicator(
      onRefresh: reloadThread,
      child: ListView.separated(
        controller: threadScroll,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(12, topInset + 12, 12, 24),
        itemCount:
            pager.items.length + (pager.hasMore || pager.loadingMore ? 1 : 0),
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (context, index) {
          if (index >= pager.items.length) {
            // Keep the prefetch sentinel small while no request is running.
            if (!pager.loadingMore) return const SizedBox(height: 60);
            return const CommentListSkeleton.footer();
          }
          return _buildCommentCard(context, pager.items[index]);
        },
      ),
    );
  }

  Widget _buildCommentCard(BuildContext context, AnimeWitcherComment comment) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final photo = comment.userPhotoUrl?.trim() ?? '';
    final reveal =
        _isReviews ||
        !comment.spoiler ||
        _revealedSpoilers.contains(comment.path);
    final likePending = _pendingLikes.contains(comment.path);
    final actionPending = _pendingCommentActions.contains(comment.path);
    final ownsComment = ref
        .read(animeWitcherAccountServiceProvider)
        .ownsComment(comment);

    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Directionality(
              textDirection: appUsesEnglish(context)
                  ? TextDirection.ltr
                  : TextDirection.rtl,
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 20,
                    backgroundColor: colors.surfaceContainerHighest,
                    backgroundImage: avatarImage(context, photo, radius: 20),
                    child: photo.isEmpty
                        ? Icon(
                            Icons.person_rounded,
                            color: colors.onSurfaceVariant,
                          )
                        : null,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          comment.userName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          formatRelativeTime(
                            comment.date,
                            english: appUsesEnglish(context),
                          ),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (ownsComment)
                    actionPending
                        ? const Padding(
                            padding: EdgeInsets.all(12),
                            child: SizedBox.square(
                              dimension: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : PopupMenuButton<_OwnCommentAction>(
                            tooltip: appText(
                              context,
                              english: 'Manage comment',
                              arabic: 'إدارة التعليق',
                            ),
                            onSelected: (action) {
                              unawaited(
                                _handleOwnCommentAction(comment, action),
                              );
                            },
                            itemBuilder: (context) => [
                              PopupMenuItem<_OwnCommentAction>(
                                value: _OwnCommentAction.edit,
                                child: _commentActionRow(
                                  Icons.edit_rounded,
                                  appText(
                                    context,
                                    english: 'Edit',
                                    arabic: 'تعديل',
                                  ),
                                ),
                              ),
                              PopupMenuItem<_OwnCommentAction>(
                                value: _OwnCommentAction.delete,
                                child: _commentActionRow(
                                  Icons.delete_outline_rounded,
                                  appText(
                                    context,
                                    english: 'Delete',
                                    arabic: 'حذف',
                                  ),
                                ),
                              ),
                              PopupMenuItem<_OwnCommentAction>(
                                value: _OwnCommentAction.closeReplies,
                                enabled: !comment.repliesClosed,
                                child: _commentActionRow(
                                  Icons.block_rounded,
                                  comment.repliesClosed
                                      ? appText(
                                          context,
                                          english: 'Replies off',
                                          arabic: 'الردود متوقفة',
                                        )
                                      : appText(
                                          context,
                                          english: 'Turn off replies',
                                          arabic: 'منع الردود',
                                        ),
                                ),
                              ),
                            ],
                          ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            if (comment.mangaId case final id? when widget.showMangaTag) ...[
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: MangaCommentTag(id: id, name: comment.mangaName),
              ),
              const SizedBox(height: 8),
            ],
            if (reveal)
              Text(
                comment.text,
                textDirection: catalogTextDirection(
                  comment.text,
                  fallback: Directionality.of(context),
                ),
                textAlign: TextAlign.start,
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
              )
            else
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () {
                    setState(() => _revealedSpoilers.add(comment.path));
                  },
                  icon: const Icon(Icons.local_fire_department_rounded),
                  label: Text(
                    appText(
                      context,
                      english: 'Comment contains spoilers. Show comment',
                      arabic: 'تعليق يحتوي على حرق — إظهار',
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 8),
            Directionality(
              textDirection: appUsesEnglish(context)
                  ? TextDirection.ltr
                  : TextDirection.rtl,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  CommentReactionButton(
                    icon: comment.likedByMe
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    count: comment.likes,
                    selected: comment.likedByMe,
                    busy: likePending,
                    tooltip: comment.likedByMe
                        ? appText(
                            context,
                            english: 'Unlike',
                            arabic: 'إلغاء الإعجاب',
                          )
                        : appText(context, english: 'Like', arabic: 'إعجاب'),
                    onTap: () => _toggleLike(comment),
                  ),
                  const SizedBox(width: 14),
                  CommentReactionButton(
                    icon: Icons.chat_bubble_outline_rounded,
                    count: comment.replies,
                    tooltip: appText(
                      context,
                      english: 'Replies',
                      arabic: 'الردود',
                    ),
                    onTap: () => _openReplies(comment),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _commentActionRow(IconData icon, String label) {
    return Row(
      children: [Icon(icon, size: 20), const SizedBox(width: 10), Text(label)],
    );
  }

  String _publishFailureText(_CommentPublishFailure failure) {
    if (failure.previousDraft) {
      return _isReviews
          ? appText(
              context,
              english: 'Previous review not sent.',
              arabic: 'لم تُرسل المراجعة السابقة.',
            )
          : appText(
              context,
              english: 'Previous comment not sent.',
              arabic: 'لم يُرسل التعليق السابق.',
            );
    }
    final error = failure.error;
    if (error is AnimeWitcherAccountException) {
      return _commentErrorText(context, error);
    }
    return _isReviews
        ? appText(
            context,
            english: 'Review not sent. Try again.',
            arabic: 'لم تُرسل المراجعة. حاول مرة أخرى.',
          )
        : appText(
            context,
            english: 'Comment not sent. Try again.',
            arabic: 'لم يُرسل التعليق. حاول مرة أخرى.',
          );
  }

  Widget _buildComposer(BuildContext context, bool isSignedIn) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final failure = _publishFailure;
    final notice =
        isSignedIn && failure != null && failure.owner == _mutationOwner()
        ? _publishFailureText(failure)
        : null;
    return SafeArea(
      top: false,
      child: Container(
        decoration: BoxDecoration(
          color: colors.surface,
          border: Border(
            top: BorderSide(color: Theme.of(context).dividerColor),
          ),
        ),
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (notice != null)
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(12, 0, 12, 4),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    notice,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.error,
                    ),
                  ),
                ),
              ),
            if (isSignedIn)
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _commentController,
                      onChanged: (_) {
                        if (_publishFailure != null) {
                          setState(() => _publishFailure = null);
                        }
                      },
                      minLines: 1,
                      maxLines: 4,
                      maxLength: 500,
                      textDirection: appUsesEnglish(context)
                          ? TextDirection.ltr
                          : TextDirection.rtl,
                      decoration: InputDecoration(
                        hintText: _composerHint(),
                        counterText: '',
                        filled: true,
                        fillColor: colors.surfaceContainerLow,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(20),
                          borderSide: BorderSide.none,
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(20),
                          borderSide: BorderSide.none,
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(20),
                          borderSide: BorderSide(
                            color: colors.primary,
                            width: 1.5,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  if (!_isReviews)
                    IconButton(
                      tooltip: appText(
                        context,
                        english: 'Contains spoilers',
                        arabic: 'يحتوي على حرق',
                      ),
                      onPressed: () => setState(() {
                        _spoiler = !_spoiler;
                        _publishFailure = null;
                      }),
                      icon: Semantics(
                        toggled: _spoiler,
                        child: Icon(
                          Icons.local_fire_department_rounded,
                          color: _spoiler
                              ? colors.primary
                              : colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                  IconButton.filled(
                    tooltip: appText(context, english: 'Post', arabic: 'نشر'),
                    onPressed: _publishing ? null : _publish,
                    icon: _publishing
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.send_rounded),
                  ),
                ],
              )
            else
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.lock_outline_rounded,
                      size: 18,
                      color: colors.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        _signInComposerText(),
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodyMedium
                            ?.copyWith(color: colors.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _CommentsLoadError extends StatelessWidget {
  const _CommentsLoadError({required this.onRetry, this.isReviews = false});

  final bool isReviews;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_rounded, size: 40),
            const SizedBox(height: 10),
            Text(
              isReviews
                  ? appText(
                      context,
                      english: 'Could not load reviews.',
                      arabic: 'تعذر تحميل المراجعات.',
                    )
                  : appText(
                      context,
                      english: 'Could not load comments.',
                      arabic: 'تعذر تحميل التعليقات.',
                    ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 10),
            FilledButton.tonalIcon(
              onPressed: onRetry,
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
        ),
      ),
    );
  }
}

enum _OwnCommentAction { edit, delete, closeReplies }

String _commentErrorText(BuildContext context, Object error) {
  if (error is AnimeWitcherAccountException) {
    return switch (error.code) {
      'not-signed-in' => appText(
        context,
        english: 'Sign in to continue.',
        arabic: 'سجّل الدخول أولًا.',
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
        english: 'You can comment 7 days after creating your account.',
        arabic: 'يمكنك التعليق بعد 7 أيام من إنشاء حسابك.',
      ),
      'comment-cooldown' => appText(
        context,
        english: 'Wait a moment before posting another comment.',
        arabic: 'انتظر قليلًا قبل التعليق مجددًا.',
      ),
      'comment-limit' => appText(
        context,
        english: 'You have reached the comment limit for this item.',
        arabic: 'بلغت حدّ التعليقات على هذا المحتوى.',
      ),
      'comments-closed' => appText(
        context,
        english: 'Comments are turned off for this item.',
        arabic: 'تم إيقاف التعليقات على هذا المحتوى.',
      ),
      'reviews-closed' => appText(
        context,
        english: 'Reviews are closed for this anime.',
        arabic: 'المراجعات مغلقة لهذا الأنمي.',
      ),
      'review-exists' => appText(
        context,
        english: 'You can only leave one review for this anime.',
        arabic: 'لديك مراجعة واحدة فقط على هذا الأنمي.',
      ),
      'replies-closed' => appText(
        context,
        english: 'Replies are turned off for this comment.',
        arabic: 'تم إيقاف الردود على هذا التعليق.',
      ),
      'permission-denied' => appText(
        context,
        english: 'This comment cannot be edited.',
        arabic: 'لا يمكن تعديل هذا التعليق.',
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
