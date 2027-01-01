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
import '../../../../core/utils/catalog_text_direction.dart';
import '../../../../core/utils/layout_constants.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../core/utils/responsive_breakpoints.dart';
import '../../../../shared/widgets/animewitcher_profile_link.dart';
import '../../../comments/presentation/anime3rb_comments_screen.dart';
import '../../../comments/presentation/animewitcher_comments_screen.dart';
import '../../../comments/presentation/animewitcher_replies_screen.dart';
import '../../../comments/presentation/widgets/comment_list_skeleton.dart';
import '../../../home/presentation/widgets/home_section_header.dart';

import 'details_section_visibility.dart';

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
  final _reviewPaths = <String>{};
  final _pagePaths = <String>{};
  bool _active = true;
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
  bool _loadFailed = false;
  bool _loadMoreFailed = false;
  int _requestGeneration = 0;
  ScrollPosition? _watchedPosition;
  bool _listeningToPosition = false;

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
    if (!identical(position, _watchedPosition)) {
      if (_listeningToPosition) {
        _watchedPosition?.removeListener(_onPageScroll);
      }
      _listeningToPosition = false;
      _watchedPosition = position;
    }
    _syncPageScrollListener();
  }

  bool get _canAutomaticallyAppend =>
      !_loading &&
      !_loadingMore &&
      !_loadFailed &&
      !_loadMoreFailed &&
      _hasMore;

  void _syncPageScrollListener() {
    final position = _watchedPosition;
    // Retain the position for initial reveal geometry, but only subscribe
    // while a scroll could actually discover or request another page.
    final listen = position != null &&
        _active &&
        (!_startedLoading || _canAutomaticallyAppend);
    if (listen == _listeningToPosition) return;
    _listeningToPosition = listen;
    if (listen) {
      position!.addListener(_onPageScroll);
    } else {
      position?.removeListener(_onPageScroll);
    }
  }

  void _onPageScroll() {
    if (!mounted || !_active) return;
    if (!_startedLoading) {
      _scheduleInitialVisibility();
      return;
    }
    // Completed/loading pages cannot request more. Avoid rebuilding the
    // canonical review target on every pixel of a scroll in that state.
    if (!_canAutomaticallyAppend) return;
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
      if (!mounted || !_active || _startedLoading || !_isSectionOnScreen()) {
        return;
      }
      _startedLoading = true;
      _syncPageScrollListener();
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
    final inScrollViewport = detailsSectionIntersectsScrollViewport(
      object,
      viewport: RenderAbstractViewport.maybeOf(object),
      position: _watchedPosition,
    );
    if (inScrollViewport != null) return inScrollViewport;
    final section = object.localToGlobal(Offset.zero) & object.size;
    return !section.isEmpty &&
        section.overlaps(Offset.zero & MediaQuery.sizeOf(context));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _active = TickerMode.valuesOf(context).enabled;
    _watchPageScroll();
  }

  @override
  void dispose() {
    if (_listeningToPosition) {
      _watchedPosition?.removeListener(_onPageScroll);
    }
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant DetailsCommentsPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sliver != widget.sliver) {
      _reviewRows.clear();
      _nearbyRows.clear();
      if (!widget.sliver) _reviewRows.addAll(_reviews.map(_reviewRow));
    }
    final sourceChanged =
        oldWidget.item.url != widget.item.url ||
        oldWidget.item.provider != widget.item.provider;
    if (sourceChanged) {
      ++_requestGeneration;
      _startedLoading = false;
      _clearReviews();
      _loading = true;
      _loadingMore = false;
      _hasMore = true;
      _cursor = null;
      _loadFailed = false;
      _loadMoreFailed = false;
    }
    if (sourceChanged || oldWidget.item.title != widget.item.title) {
      _targetResolved = false;
      _cachedTarget = null;
    }
    _syncPageScrollListener();
  }

  bool _accepts(int generation) => mounted && _requestGeneration == generation;

  void _retry() {
    // The failed frame can receive two taps before the skeleton is painted.
    if (!_active || !_loadFailed || _loading) return;
    unawaited(_load());
  }

  Future<void> _load() async {
    final target = _target;
    if (target == null) return;
    final generation = ++_requestGeneration;
    setState(() {
      _startedLoading = true;
      _loading = true;
      _loadingMore = false;
      _loadFailed = false;
      _loadMoreFailed = false;
    });
    _syncPageScrollListener();
    try {
      final page = await ref
          .read(animeWitcherAccountServiceProvider)
          .loadComments(target, limit: kDetailsCommentsPageSize);
      if (!_accepts(generation)) return;
      setState(() {
        _clearReviews();
        _appendPage(page);
        _loading = false;
      });
      _syncPageScrollListener();
    } catch (_) {
      if (!_accepts(generation)) return;
      setState(() {
        _loadFailed = true;
        _loading = false;
      });
      _syncPageScrollListener();
    }
  }

  Future<void> _loadMore() async {
    final target = _target;
    if (target == null || !_active || _loading || _loadingMore || !_hasMore) {
      return;
    }
    final generation = _requestGeneration;
    final cursor = _cursor;
    setState(() {
      _loadingMore = true;
      _loadMoreFailed = false;
    });
    _syncPageScrollListener();
    try {
      final page = await ref
          .read(animeWitcherAccountServiceProvider)
          .loadComments(
            target,
            cursor: cursor,
            limit: kDetailsCommentsPageSize,
          );
      if (!_accepts(generation)) return;
      setState(() {
        _appendPage(page);
        _loadingMore = false;
      });
      _syncPageScrollListener();
    } catch (_) {
      if (!_accepts(generation)) return;
      setState(() {
        _loadMoreFailed = true;
        _loadingMore = false;
      });
      _syncPageScrollListener();
    }
  }

  Future<void> _openReplies(AnimeWitcherComment comment) async {
    final generation = _requestGeneration;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AnimeWitcherRepliesScreen(parentComment: comment),
      ),
    );
    // The count on the row is part of the comment as it was read, so it is
    // re-read rather than guessed at after a reply is left.
    if (_accepts(generation)) await _load();
  }

  Future<void> _openAll() async {
    final generation = _requestGeneration;
    final target = _target;
    if (target == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AnimeWitcherCommentsScreen(target: target),
      ),
    );
    if (_accepts(generation)) await _load();
  }

  void _clearReviews() {
    _cursor = null;
    _pagePaths.clear();
    _reviews.clear();
    _reviewPaths.clear();
    _reviewRows.clear();
    _nearbyRows.clear();
  }

  void _appendPage(AnimeWitcherCommentPage page) {
    final previousCount = _reviews.length;
    for (final review in page.items) {
      if (!_reviewPaths.add(review.path)) continue;
      _reviews.add(review);
      if (!widget.sliver) _reviewRows.add(_reviewRow(review));
    }

    // A real cursor may skip filtered reviews, but it must advance. Legacy
    // cursorless pages can continue only if they contributed visible rows.
    // Never return to page one after consuming a document cursor.
    final next = page.cursor;
    _hasMore =
        page.hasMore &&
        (next == null
            ? _cursor == null && _reviews.length > previousCount
            : next.path.isNotEmpty && _pagePaths.add(next.path));
    _cursor = next;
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
    if (_active && !_startedLoading) {
      _scheduleInitialVisibility();
    }

    final theme = Theme.of(context);
    final title = appText(context, english: 'Reviews', arabic: 'المراجعات');
    final viewAllEndInset = context.isDesktop
        ? LayoutConstants.dashboardContentPadding
        : LayoutConstants.spacingMd;
    final heading = Padding(
      padding: EdgeInsetsDirectional.only(end: viewAllEndInset),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          const SizedBox(width: 8),
          HomeViewAllButton(onTap: _openAll, section: title),
        ],
      ),
    );
    final Widget? notice;
    if (!_startedLoading) {
      notice = const SizedBox(height: 84);
    } else if (_reviews.isNotEmpty) {
      notice = null;
    } else if (_loading) {
      notice = CommentListSkeleton.reviewPreview(
        loadingLabel: appText(
          context,
          english: 'Loading reviews',
          arabic: 'جارٍ تحميل المراجعات',
        ),
      );
    } else if (_loadFailed) {
      notice = _PreviewNotice(
        text: appText(
          context,
          english: 'Reviews could not be loaded',
          arabic: 'تعذر تحميل المراجعات',
        ),
        onTap: _retry,
        retry: true,
      );
    } else if (_reviews.isEmpty && !_hasMore) {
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
    final footer = switch ((
      _loading || _loadingMore,
      _loadFailed,
      _loadMoreFailed,
    )) {
      (true, _, _) => CommentListSkeleton.reviewPreview(
        footer: true,
        loadingLabel: appText(
          context,
          english: 'Loading more reviews',
          arabic: 'جارٍ تحميل المزيد من المراجعات',
        ),
      ),
      (_, true, _) => _PreviewNotice(
        text: appText(
          context,
          english: 'Could not refresh reviews',
          arabic: 'تعذر تحديث المراجعات',
        ),
        onTap: _retry,
        retry: true,
      ),
      (_, _, true) => _PreviewNotice(
        text: appText(
          context,
          english: 'Could not load more reviews',
          arabic: 'تعذر تحميل المزيد من المراجعات',
        ),
        onTap: _loadMore,
        retry: true,
      ),
      // A filtered or short page may not leave enough content to scroll.
      _ when _hasMore => Center(
        child: TextButton(
          onPressed: _loadMore,
          child: Text(
            appText(context, english: 'Show more', arabic: 'عرض المزيد'),
          ),
        ),
      ),
      _ => null,
    };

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
                    itemCount: _reviews.length,
                    itemBuilder: (_, index) => _nearbyReview(index),
                  ),
                if (notice == null && footer != null)
                  SliverToBoxAdapter(child: footer),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                heading,
                const SizedBox(height: 12),
                if (notice != null) notice else ...[..._reviewRows, ?footer],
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
          child: LayoutBuilder(
            builder: (context, constraints) {
              final scaled = MediaQuery.textScalerOf(context).scale(14);
              final stack = stackReviewPreviewTallies(
                constraints.maxWidth,
                scaled,
              );
              final tallies = Wrap(
                spacing: 14,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _CommentTally(
                    icon: Icons.favorite_rounded,
                    count: comment.likes,
                    label: appText(
                      context,
                      english: 'Likes',
                      arabic: 'الإعجابات',
                    ),
                  ),
                  _CommentTally(
                    icon: Icons.mode_comment_outlined,
                    count: comment.replies,
                    onTap: comment.replies > 0 ? onReplies : null,
                    label: appText(
                      context,
                      english: 'Replies',
                      arabic: 'الردود',
                    ),
                  ),
                ],
              );
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AnimeWitcherProfileLink(
                    profileId: comment.userId,
                    child: CircleAvatar(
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
                          // The details page is for deciding what to watch.
                          comment.spoiler
                              ? appText(
                                  context,
                                  english: 'Spoiler — open to read',
                                  arabic: 'يحتوي على حرق — افتح للقراءة',
                                )
                              : comment.text,
                          textDirection: comment.spoiler
                              ? Directionality.of(context)
                              : catalogTextDirection(
                                  comment.text,
                                  fallback: Directionality.of(context),
                                ),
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
                        if (stack) ...[const SizedBox(height: 8), tallies],
                      ],
                    ),
                  ),
                  if (!stack) ...[
                    const SizedBox(width: 12),
                    // Even malformed counts shouldn't make a row wider than its card.
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: constraints.maxWidth * 0.45,
                      ),
                      child: tallies,
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _PreviewNotice extends StatelessWidget {
  const _PreviewNotice({
    required this.text,
    required this.onTap,
    this.retry = false,
  });

  final String text;
  final VoidCallback onTap;
  final bool retry;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerHighest.withValues(alpha: 0.35),
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: retry
          ? Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(text, style: TextStyle(color: colors.onSurfaceVariant)),
                  TextButton(
                    onPressed: onTap,
                    child: Text(
                      appText(
                        context,
                        english: 'Retry',
                        arabic: 'إعادة المحاولة',
                      ),
                    ),
                  ),
                ],
              ),
            )
          : InkWell(
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 20,
                ),
                child: Text(
                  text,
                  style: TextStyle(color: colors.onSurfaceVariant),
                ),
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
    required this.label,
  });

  final IconData icon;
  final int count;
  final VoidCallback? onTap;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final active = onTap != null;

    final display = count < 0 ? 0 : count;
    final content = Semantics(
      excludeSemantics: true,
      label: '$label، $display',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 15,
            color: colors.onSurfaceVariant.withValues(
              alpha: active ? 0.95 : 0.7,
            ),
          ),
          const SizedBox(width: 4),
          Text(
            '$display',
            style: theme.textTheme.labelMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );

    if (!active) return content;
    final tappable = Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Center(widthFactor: 1, heightFactor: 1, child: content),
        ),
      ),
    );
    return Tooltip(message: label, excludeFromSemantics: true, child: tappable);
  }
}
