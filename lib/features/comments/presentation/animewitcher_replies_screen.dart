import 'package:flutter/material.dart';

import 'comment_thread_state.dart';
import '../../../core/utils/relative_time.dart';

import 'package:animewitcher/shared/widgets/mouse_drag_refresh_indicator.dart';
import 'package:animewitcher/shared/widgets/apple_liquid_glass.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/animewitcher_reply_mention.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';

import 'widgets/animewitcher_comment_sort_control.dart';
import 'widgets/comment_context_tag.dart';
import '../../../core/utils/avatar_image.dart';

class AnimeWitcherRepliesScreen extends ConsumerStatefulWidget {
  const AnimeWitcherRepliesScreen({
    super.key,
    required this.parentComment,
    this.showParent = false,
  });

  final AnimeWitcherComment parentComment;
  final bool showParent;

  static Future<void> open(BuildContext context, AnimeWitcherComment comment) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => AnimeWitcherRepliesScreen(parentComment: comment),
      ),
    );
  }

  @override
  ConsumerState<AnimeWitcherRepliesScreen> createState() =>
      _AnimeWitcherRepliesScreenState();
}

class _AnimeWitcherRepliesScreenState
    extends CommentThreadState<AnimeWitcherRepliesScreen> {
  _AnimeWitcherRepliesScreenState()
    : super(AnimeWitcherCommentSort.repliesDefault, _replyErrorText);

  static const int _pageSize = 20;

  final TextEditingController _replyController = TextEditingController();
  final FocusNode _replyFocusNode = FocusNode();
  final Set<String> _pendingLikes = <String>{};
  bool _publishing = false;
  bool _parentRevealed = false;
  String? _userTagId;

  @override
  void initState() {
    super.initState();
    initThreadScroll();
    _replyController.addListener(_onReplyTextChanged);
    loadThreadAfterFirstFrame();
  }

  @override
  void dispose() {
    applePersistentGlassHeaderController.hide(this);
    disposeThreadScroll();
    _replyController
      ..removeListener(_onReplyTextChanged)
      ..dispose();
    _replyFocusNode.dispose();
    super.dispose();
  }

  @override
  Future<AnimeWitcherCommentPage> fetchThreadPage(FirestoreDocument? cursor) {
    final sort = threadSort;
    return ref
        .read(animeWitcherAccountServiceProvider)
        .loadReplies(
          widget.parentComment,
          sort: sort,
          cursor: cursor,
          limit: _pageSize,
        );
  }

  Future<void> _toggleLike(AnimeWitcherComment reply) async {
    if (_pendingLikes.contains(reply.path)) return;
    final service = ref.read(animeWitcherAccountServiceProvider);

    if (!service.isSignedIn) {
      showCommentMessage('يجب تسجيل الدخول', isInfo: true);
      return;
    }
    if (reply.userId == service.snapshot.profile?.documentId) return;

    setState(() => _pendingLikes.add(reply.path));
    try {
      final updated = await service.toggleCommentLike(reply);
      if (!mounted) return;
      final index = pager.items.indexWhere((item) => item.path == reply.path);
      if (index >= 0) setState(() => pager.replaceAt(index, updated));
    } catch (error) {
      if (mounted) {
        showCommentMessage(_replyErrorText(error), isError: true);
      }
    } finally {
      if (mounted) setState(() => _pendingLikes.remove(reply.path));
    }
  }

  Future<void> _publishReply() async {
    if (_publishing) return;
    final text = _replyController.text.trim();
    if (text.isEmpty) return;

    final userTagId = _userTagId;
    setState(() => _publishing = true);
    try {
      await ref
          .read(animeWitcherAccountServiceProvider)
          .publishReply(widget.parentComment, text, userTagId: userTagId);
      if (!mounted) return;
      _replyController.clear();
      setState(() => _userTagId = null);
      showCommentMessage('تم إرسال الرد.');
      await reloadThread();
    } catch (error) {
      if (mounted) {
        showCommentMessage(_replyErrorText(error), isError: true);
      }
    } finally {
      if (mounted) setState(() => _publishing = false);
    }
  }

  void _onReplyTextChanged() {
    if (!mounted) return;
    final nextTagId = animeWitcherReplyUserTagIdAfterTextChange(
      text: _replyController.text,
      currentUserTagId: _userTagId,
    );
    if (nextTagId == _userTagId) return;
    setState(() => _userTagId = nextTagId);
  }

  void _mentionReply(AnimeWitcherComment reply) {
    final service = ref.read(animeWitcherAccountServiceProvider);

    if (!service.isSignedIn) {
      showCommentMessage('يجب تسجيل الدخول', isInfo: true);
      return;
    }
    if (widget.parentComment.repliesClosed) return;

    final outcome = applyAnimeWitcherReplyMention(
      currentText: _replyController.text,
      currentUserTagId: _userTagId,
      replyUserId: reply.userId,
      replyUserName: reply.userName,
      isOwnReply: service.ownsComment(reply),
    );
    switch (outcome.status) {
      case AnimeWitcherReplyMentionStatus.ownReply:
        return;
      case AnimeWitcherReplyMentionStatus.alreadyTagged:
        showCommentMessage(
          animeWitcherReplyAlreadyTaggedMessage(),
          isInfo: true,
        );
        return;
      case AnimeWitcherReplyMentionStatus.applied:
        _replyController.value = TextEditingValue(
          text: outcome.text,
          selection: TextSelection.collapsed(offset: outcome.text.length),
        );
        setState(() => _userTagId = outcome.userTagId);
        _replyFocusNode.requestFocus();
    }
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
            trailingButtons: AnimeWitcherCommentSortControl.persistentButtons(
              context: context,
              tooltip: 'ترتيب الردود',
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
        title: 'الردود',
        onBack: () => Navigator.of(context).pop(),
        actions: appleUsesPersistentLiquidGlassHeader
            ? const <Widget>[]
            : AnimeWitcherCommentSortControl.appBarActions(
                tooltip: 'ترتيب الردود',
                selectedValue: threadSort.name,
                items: AnimeWitcherCommentSortControl.menuItems(),
                onSelected: selectThreadSort,
              ),
      ),
      body: Column(
        children: [
          Expanded(child: _buildRepliesBody(context)),
          _buildComposer(context, isSignedIn),
        ],
      ),
    );
  }

  Widget _buildRepliesBody(BuildContext context) {
    if (widget.showParent) return _buildNotificationThread(context);
    if (pager.loadingInitial) {
      return const Center(child: CircularProgressIndicator());
    }
    if (pager.loadError != null && pager.items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off_rounded, size: 40),
              const SizedBox(height: 10),
              Text('تعذر تحميل الردود.'),
              const SizedBox(height: 10),
              FilledButton.tonalIcon(
                onPressed: reloadThread,
                icon: const Icon(Icons.refresh_rounded),
                label: Text('إعادة المحاولة'),
              ),
            ],
          ),
        ),
      );
    }
    if (pager.items.isEmpty) {
      return MouseDragRefreshIndicator(
        onRefresh: reloadThread,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.only(top: appPageHeaderContentTopInset(context)),
          children: [
            SizedBox(height: MediaQuery.sizeOf(context).height * 0.24),
            Text(
              'لا توجد ردود بعد.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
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
        padding: EdgeInsets.fromLTRB(
          12,
          appPageHeaderContentTopInset(context) + 12,
          12,
          24,
        ),
        itemCount:
            pager.items.length + (pager.hasMore || pager.loadingMore ? 1 : 0),
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (context, index) {
          if (index >= pager.items.length) {
            return const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: Center(
                child: SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.2),
                ),
              ),
            );
          }
          return _buildReplyCard(context, pager.items[index]);
        },
      ),
    );
  }

  Widget _buildNotificationThread(BuildContext context) {
    final parent = widget.parentComment;
    final showText = !parent.spoiler || _parentRevealed;
    final header = <Widget>[
      Text(
        parent.isReview ? 'المراجعة' : 'التعليق الأصلي',
        textAlign: TextAlign.right,
        style: Theme.of(context).textTheme.titleSmall,
      ),
      const SizedBox(height: 8),
      if (parent.mangaId case final id?) ...[
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: MangaCommentTag(id: id, name: parent.mangaName),
        ),
        const SizedBox(height: 8),
      ],
      if (showText)
        _buildReplyCard(context, parent, showActions: false)
      else
        TextButton.icon(
          onPressed: () => setState(() => _parentRevealed = true),
          icon: const Icon(Icons.visibility_off_outlined),
          label: const Text('تعليق يحتوي على حرق — اضغط للعرض'),
        ),
      const SizedBox(height: 16),
      if (pager.loadingInitial)
        const Center(child: CircularProgressIndicator())
      else if (pager.loadError != null)
        TextButton(
          onPressed: reloadThread,
          child: const Text('تعذر تحميل الردود. إعادة المحاولة'),
        )
      else if (pager.items.isEmpty)
        const Text('لا توجد ردود بعد.', textAlign: TextAlign.center),
    ];
    final replies = pager.items;
    // Keep the same individual sliver children (including the final gap),
    // without building offscreen reply cards whenever the thread changes.
    final replySlots = pager.loadingInitial ? 0 : replies.length * 2;
    final hasFooter = !pager.loadingInitial && pager.loadingMore;
    return MouseDragRefreshIndicator(
      onRefresh: reloadThread,
      child: ListView.builder(
        controller: threadScroll,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          12,
          appPageHeaderContentTopInset(context) + 12,
          12,
          24,
        ),
        itemCount: header.length + replySlots + (hasFooter ? 1 : 0),
        itemBuilder: (context, index) {
          if (index < header.length) return header[index];
          final slot = index - header.length;
          if (slot >= replySlots) {
            return const Center(child: CircularProgressIndicator());
          }
          if (slot.isOdd) return const SizedBox(height: 8);
          return _buildReplyCard(context, replies[slot ~/ 2]);
        },
      ),
    );
  }

  Widget _buildReplyCard(
    BuildContext context,
    AnimeWitcherComment reply, {
    bool showActions = true,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final photo = reply.userPhotoUrl?.trim() ?? '';
    final pending = _pendingLikes.contains(reply.path);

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
              textDirection: TextDirection.rtl,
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
                          reply.userName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          formatArabicRelativeTime(reply.date),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Directionality(
              textDirection: TextDirection.rtl,
              child: Text(
                reply.text,
                textAlign: TextAlign.start,
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
              ),
            ),
            if (showActions) const SizedBox(height: 8),
            if (showActions)
              Directionality(
                textDirection: TextDirection.rtl,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Tooltip(
                      message: 'رد',
                      child: InkWell(
                        key: ValueKey<String>('reply-mention-${reply.path}'),
                        onTap: () => _mentionReply(reply),
                        borderRadius: BorderRadius.circular(20),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 5,
                          ),
                          child: Icon(
                            Icons.reply_rounded,
                            size: 19,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    InkWell(
                      onTap: pending ? null : () => _toggleLike(reply),
                      borderRadius: BorderRadius.circular(20),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 5,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (pending)
                              SizedBox(
                                width: 17,
                                height: 17,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: reply.likedByMe
                                      ? colors.primary
                                      : colors.onSurfaceVariant,
                                ),
                              )
                            else
                              Icon(
                                reply.likedByMe
                                    ? Icons.favorite_rounded
                                    : Icons.favorite_border_rounded,
                                size: 19,
                                color: reply.likedByMe
                                    ? colors.primary
                                    : colors.onSurfaceVariant,
                              ),
                            const SizedBox(width: 5),
                            Text('${reply.likes}'),
                          ],
                        ),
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

  Widget _buildComposer(BuildContext context, bool isSignedIn) {
    final colors = Theme.of(context).colorScheme;
    if (widget.parentComment.repliesClosed) {
      return SafeArea(
        top: false,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: colors.surface,
            border: Border(
              top: BorderSide(color: Theme.of(context).dividerColor),
            ),
          ),
          child: Text(
            'تم إيقاف الردود على هذا التعليق.',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium
                ?.copyWith(color: colors.onSurfaceVariant),
          ),
        ),
      );
    }

    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        decoration: BoxDecoration(
          color: colors.surface,
          border: Border(
            top: BorderSide(color: Theme.of(context).dividerColor),
          ),
        ),
        child: isSignedIn
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _replyController,
                      focusNode: _replyFocusNode,
                      minLines: 1,
                      maxLines: 4,
                      maxLength: 500,
                      textDirection: TextDirection.rtl,
                      decoration: InputDecoration(
                        hintText: 'اكتب رداً...',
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
                  const SizedBox(width: 8),
                  IconButton.filled(
                    tooltip: 'إرسال',
                    onPressed: _publishing ? null : _publishReply,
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
            : Padding(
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
                        'سجّل الدخول إلى حساب AnimeWitcher لإضافة رد.',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodyMedium
                            ?.copyWith(color: colors.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}

String _replyErrorText(Object error) {
  if (error is AnimeWitcherAccountException) {
    return switch (error.code) {
      'not-signed-in' => 'يجب تسجيل الدخول',
      'comment-empty' => 'يرجى إدخال نص.',
      'comment-too-long' => 'الحد الأعلى للنص 500 حرف.',
      'comment-banned' => 'تم حظرك من التعليق.',
      'comment-account-too-new' =>
        'يجب أن يمر على إنشاء حسابك 7 أيام قبل أن تتمكن من كتابة الردود.',
      'comment-cooldown' => 'انتظر قليلاً حتى يمكنك الرد مرة أخرى.',
      'replies-closed' => 'تم إيقاف الردود على هذا التعليق.',
      _ => error.message,
    };
  }
  return 'حدث خطأ. حاول مرة أخرى.';
}
