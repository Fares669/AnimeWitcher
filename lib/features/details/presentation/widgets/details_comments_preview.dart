/// A preview of anime reviews at the foot of the details page.
///
/// Comments now live in the hero action row. Reviews take the lower section
/// that comments used to occupy, so both social actions stay easy to reach
/// without competing for the same top-row button.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../core/account/account_providers.dart';
import '../../../../core/account/firestore_rest_client.dart';
import '../../../../core/account/animewitcher_comment_models.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/extensions/providers/anime3rb_provider.dart';
import '../../../../core/utils/avatar_image.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../comments/presentation/anime3rb_comments_screen.dart';
import '../../../comments/presentation/animewitcher_comments_screen.dart';
import '../../../comments/presentation/animewitcher_replies_screen.dart';
import '../../../home/presentation/widgets/home_section_header.dart';

const Key kDetailsCommentsPreviewKey = Key('details-comments-preview');

/// How many arrive at a time as the page is scrolled.
const int kDetailsCommentsPageSize = 6;

/// How close to the foot of the page counts as asking for more.
const double kDetailsCommentsLoadMargin = 700;

class DetailsCommentsPreview extends ConsumerStatefulWidget {
  const DetailsCommentsPreview({
    super.key,
    required this.item,
    this.sliver = false,
  });

  final MultimediaItem item;

  /// Use the host viewport to mount only nearby review rows.
  final bool sliver;

  @override
  ConsumerState<DetailsCommentsPreview> createState() =>
      _DetailsCommentsPreviewState();
}

class _DetailsCommentsPreviewState
    extends ConsumerState<DetailsCommentsPreview> {
  final _reviews = <AnimeWitcherComment>[];
  // A desktop box still mounts every row. Handset slivers build on demand
  // and retain a bounded window of stable widget configs across pagination.
  final _reviewRows = <Widget>[];
  final _nearbyRows = <int, Widget>{};
  static const _nearbyLimit = 24;
  late final GlobalKey _sliverRevealKey = GlobalKey();
  bool _loading = true;
  bool _startedLoading = false;
  bool _initialCheckScheduled = false;
  bool _loadingMore = false;
  bool _hasMore = true;
  FirestoreDocument? _cursor;
  Object? _error;
  ScrollPosition? _watchedPosition;

  AnimeWitcherCommentTarget? _cachedTarget;
  bool _targetResolved = false;

  AnimeWitcherCommentTarget? get _target {
    if (!_targetResolved) {
      _cachedTarget = animeWitcherAnimeReviewTarget(widget.item);
      _targetResolved = true;
    }
    return _cachedTarget;
  }

  void _watchPageScroll() {
    if (!mounted) return;
    final position = Scrollable.maybeOf(context)?.position;
    if (identical(position, _watchedPosition)) return;
    _watchedPosition?.removeListener(_onPageScroll);
    _watchedPosition = position?..addListener(_onPageScroll);
  }

  void _onPageScroll() {
    if (!mounted) return;
    if (!_startedLoading) {
      _scheduleInitialVisibility();
      return;
    }
    // Completed/loading pages cannot request more. Avoid rebuilding the
    // canonical review target on every pixel of a scroll in that state.
    if (_loading || _loadingMore || !_hasMore) return;
    final position = _watchedPosition;
    if (position == null || !position.hasContentDimensions) return;
    final remaining = position.maxScrollExtent - position.pixels;
    if (remaining <= kDetailsCommentsLoadMargin) _loadMore();
  }

  void _scheduleInitialVisibility() {
    if (_initialCheckScheduled) return;
    _initialCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initialCheckScheduled = false;
      if (!mounted || _startedLoading || !_isSectionOnScreen()) return;
      _startedLoading = true;
      unawaited(_load());
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool _isSectionOnScreen() {
    final revealContext = widget.sliver
        ? _sliverRevealKey.currentContext
        : context;
    final object = revealContext?.findRenderObject();
    if (object is! RenderBox || !object.hasSize || !object.attached) {
      return false;
    }
    // Match the similar-anime section, including sliver scroll offsets.
    final viewport = RenderAbstractViewport.maybeOf(object);
    final position = _watchedPosition;
    if (viewport != null &&
        position != null &&
        position.hasPixels &&
        position.hasContentDimensions) {
      final leading = viewport.getOffsetToReveal(object, 0).offset;
      final trailing = leading + object.size.height;
      final viewStart = position.pixels;
      final viewEnd = viewStart + position.viewportDimension;
      return leading < viewEnd && trailing > viewStart;
    }
    final section = object.localToGlobal(Offset.zero) & object.size;
    return !section.isEmpty &&
        section.overlaps(Offset.zero & MediaQuery.sizeOf(context));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _watchPageScroll();
  }

  @override
  void dispose() {
    _watchedPosition?.removeListener(_onPageScroll);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant DetailsCommentsPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    final urlChanged = oldWidget.item.url != widget.item.url;
    if (oldWidget.sliver != widget.sliver) {
      _reviewRows.clear();
      _nearbyRows.clear();
      if (!widget.sliver) _reviewRows.addAll(_reviews.map(_reviewRow));
    }
    if (urlChanged ||
        oldWidget.item.title != widget.item.title ||
        oldWidget.item.provider != widget.item.provider) {
      _targetResolved = false;
      _cachedTarget = null;
    }
    if (urlChanged) {
      _startedLoading = false;
      _clearReviews();
      _loading = true;
      _loadingMore = false;
      _hasMore = true;
      _cursor = null;
      _error = null;
    }
  }

  Future<void> _load() async {
    final itemUrl = widget.item.url;
    final target = _target;
    if (target == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    setState(() {
      _clearReviews();
      _loading = true;
      _loadingMore = false;
      _hasMore = true;
      _cursor = null;
      _error = null;
    });
    try {
      final page = await ref
          .read(animeWitcherAccountServiceProvider)
          .loadComments(target, limit: kDetailsCommentsPageSize);
      if (!mounted || widget.item.url != itemUrl) return;
      setState(() {
        _clearReviews();
        _appendReviews(page.items);
        _cursor = page.cursor;
        _hasMore = page.hasMore;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || widget.item.url != itemUrl) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    final itemUrl = widget.item.url;
    final target = _target;
    if (target == null || _loading || _loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    try {
      final page = await ref
          .read(animeWitcherAccountServiceProvider)
          .loadComments(
            target,
            cursor: _cursor,
            limit: kDetailsCommentsPageSize,
          );
      if (!mounted || widget.item.url != itemUrl) return;
      setState(() {
        _appendReviews(page.items);
        _cursor = page.cursor;
        // A page that came back short is the end of them, whatever it says.
        _hasMore = page.hasMore && page.items.isNotEmpty;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted || widget.item.url != itemUrl) return;
      // The ones already read stay on the page; the next scroll tries again.
      setState(() => _loadingMore = false);
    }
  }

  Future<void> _openReplies(AnimeWitcherComment comment) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AnimeWitcherRepliesScreen(parentComment: comment),
      ),
    );
    // The count on the row is part of the comment as it was read, so it is
    // re-read rather than guessed at after a reply is left.
    if (mounted) _load();
  }

  Future<void> _openAll() async {
    final target = _target;
    if (target == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AnimeWitcherCommentsScreen(target: target),
      ),
    );
    if (mounted) _load();
  }

  void _clearReviews() {
    _reviews.clear();
    _reviewRows.clear();
    _nearbyRows.clear();
  }

  void _appendReviews(List<AnimeWitcherComment> page) {
    _reviews.addAll(page);
    if (!widget.sliver) _reviewRows.addAll(page.map(_reviewRow));
  }

  Widget _nearbyReview(int index) {
    final previous = _nearbyRows.remove(index);
    if (previous != null) return _nearbyRows[index] = previous;
    if (_nearbyRows.length >= _nearbyLimit) {
      _nearbyRows.remove(_nearbyRows.keys.first);
    }
    return _nearbyRows[index] = _reviewRow(_reviews[index]);
  }

  Widget _reviewRow(AnimeWitcherComment comment) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: _CommentRow(
      comment: comment,
      onTap: _openAll,
      onReplies: () => _openReplies(comment),
    ),
  );

  Widget _asCurrentLayout(Widget child) =>
      widget.sliver ? SliverToBoxAdapter(child: child) : child;

  @override
  Widget build(BuildContext context) {
    if (widget.item.provider == Anime3rbProvider.id) {
      return _asCurrentLayout(
        Anime3rbDetailsCommentsPreview(item: widget.item),
      );
    }
    if (_target == null) return _asCurrentLayout(const SizedBox.shrink());
    if (!_startedLoading) {
      _scheduleInitialVisibility();
    }

    final theme = Theme.of(context);
    final title = appText(context, english: 'Reviews', arabic: 'المراجعات');
    final heading = Row(
      children: [
        Text(
          title,
          style: theme.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.bold,
          ),
        ),
        const Spacer(),
        HomeViewAllButton(onTap: _openAll),
      ],
    );
    final Widget? notice;
    if (!_startedLoading) {
      notice = const SizedBox(height: 84);
    } else if (_loading) {
      notice = const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Center(child: CircularProgressIndicator()),
      );
    } else if (_error != null) {
      notice = _PreviewNotice(
        text: appText(
          context,
          english: 'Reviews could not be loaded',
          arabic: 'تعذر تحميل المراجعات',
        ),
        onTap: _load,
      );
    } else if (_reviews.isEmpty) {
      notice = _PreviewNotice(
        text: appText(
          context,
          english: 'No published reviews yet.',
          arabic: 'لا توجد مراجعات منشورة بعد.',
        ),
        onTap: _openAll,
      );
    } else {
      notice = null;
    }
    const progress = Padding(
      padding: EdgeInsets.symmetric(vertical: 16),
      child: Center(child: CircularProgressIndicator()),
    );

    return KeyedSubtree(
      key: kDetailsCommentsPreviewKey,
      child: widget.sliver
          ? SliverMainAxisGroup(
              slivers: [
                SliverToBoxAdapter(
                  child: Column(
                    key: _sliverRevealKey,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [heading, const SizedBox(height: 12), ?notice],
                  ),
                ),
                if (notice == null)
                  SliverList.builder(
                    itemCount: _reviews.length + (_loadingMore ? 1 : 0),
                    itemBuilder: (context, index) => index < _reviews.length
                        ? _nearbyReview(index)
                        : progress,
                  ),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                heading,
                const SizedBox(height: 12),
                if (notice != null)
                  notice
                else ...[
                  ..._reviewRows,
                  if (_loadingMore) progress,
                ],
              ],
            ),
    );
  }
}

class _CommentRow extends StatelessWidget {
  const _CommentRow({
    required this.comment,
    required this.onTap,
    required this.onReplies,
  });

  final AnimeWitcherComment comment;
  final VoidCallback onTap;
  final VoidCallback onReplies;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Material(
      color: colors.surfaceContainerHighest.withValues(alpha: 0.35),
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: colors.surfaceContainerHighest,
                backgroundImage: avatarImage(
                  context,
                  comment.userPhotoUrl,
                  radius: 18,
                ),
                child:
                    (comment.userPhotoUrl == null ||
                        comment.userPhotoUrl!.isEmpty)
                    ? Icon(
                        Icons.person,
                        size: 18,
                        color: colors.onSurfaceVariant,
                      )
                    : null,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      comment.userName,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      // A comment marked as a spoiler stays covered here:
                      // this is a page for deciding what to watch.
                      comment.spoiler
                          ? appText(
                              context,
                              english: 'Spoiler — open to read',
                              arabic: 'يحتوي على حرق — افتح للقراءة',
                            )
                          : comment.text,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: comment.spoiler
                            ? colors.onSurfaceVariant
                            : colors.onSurface.withValues(alpha: 0.86),
                        fontStyle: comment.spoiler
                            ? FontStyle.italic
                            : FontStyle.normal,
                        height: 1.45,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _CommentTally(
                    icon: Icons.favorite_rounded,
                    count: comment.likes,
                  ),
                  const SizedBox(width: 14),
                  // The replies are their own conversation, so the count is
                  // the way into it rather than a number beside the text.
                  _CommentTally(
                    icon: Icons.mode_comment_outlined,
                    count: comment.replies,
                    onTap: comment.replies > 0 ? onReplies : null,
                    tooltip: appText(
                      context,
                      english: 'Replies',
                      arabic: 'الردود',
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PreviewNotice extends StatelessWidget {
  const _PreviewNotice({required this.text, required this.onTap});

  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerHighest.withValues(alpha: 0.35),
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          child: Text(text, style: TextStyle(color: colors.onSurfaceVariant)),
        ),
      ),
    );
  }
}

/// A count with its mark, tappable when it leads somewhere.
class _CommentTally extends StatelessWidget {
  const _CommentTally({
    required this.icon,
    required this.count,
    this.onTap,
    this.tooltip,
  });

  final IconData icon;
  final int count;
  final VoidCallback? onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final active = onTap != null;

    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          icon,
          size: 15,
          color: colors.onSurfaceVariant.withValues(alpha: active ? 0.95 : 0.7),
        ),
        const SizedBox(width: 4),
        Text(
          '$count',
          style: theme.textTheme.labelMedium?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
      ],
    );

    if (!active) return content;
    final tappable = Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: content,
        ),
      ),
    );
    return tooltip == null
        ? tappable
        : Tooltip(message: tooltip!, child: tappable);
  }
}
