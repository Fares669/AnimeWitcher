part of '../animewitcher_profile_screen.dart';

String _retryLabel(BuildContext context) =>
    appText(context, english: 'Try again', arabic: 'حاول مجددًا');

String _moreLabel(BuildContext context) =>
    appText(context, english: 'Load more', arabic: 'عرض المزيد');

class _ProfileSurface extends StatelessWidget {
  const _ProfileSurface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.36)),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

class _ProfilePanel extends StatelessWidget {
  const _ProfilePanel({
    required this.title,
    required this.icon,
    required this.children,
    this.action,
  });

  final String title;
  final IconData icon;
  final List<Widget> children;
  final Widget? action;

  @override
  Widget build(BuildContext context) => _ProfileSurface(
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _PanelHeading(icon: icon, title: title, action: action),
          const SizedBox(height: 10),
          ...children,
        ],
      ),
    ),
  );
}

class _PanelHeading extends StatelessWidget {
  const _PanelHeading({required this.icon, required this.title, this.action});

  final IconData icon;
  final String title;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final heading = Row(
      children: [
        Icon(icon, size: 19, color: theme.colorScheme.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Semantics(
            header: true,
            child: Text(
              title,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ),
      ],
    );
    final trailing = action;
    if (trailing == null) return heading;
    return LayoutBuilder(
      builder: (context, bounds) {
        final scaled = MediaQuery.textScalerOf(context).scale(14);
        if (scaled > 22 && bounds.maxWidth < scaled * 12) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              heading,
              Align(alignment: AlignmentDirectional.centerEnd, child: trailing),
            ],
          );
        }
        return Row(children: [Expanded(child: heading), trailing]);
      },
    );
  }
}

String _privateLabel(BuildContext context) =>
    appText(context, english: 'Only visible to this member', arabic: 'خاصة بصاحب الحساب');

class _ProfileMessage extends StatelessWidget {
  const _ProfileMessage({required this.icon, required this.title, this.action});

  final IconData icon;
  final String title;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 26, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(height: 8),
          Text(
            title,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (action != null) action!,
        ],
      ),
    );
  }
}

/// Shared cursor reader for a single profile and viewer. Callers key it on
/// both identities. Guard disposal, reject a repeated cursor, and drop old
/// rows if any later read can't confirm the section is still readable.
typedef _ReadPage<T, C> = ({List<T> items, C? cursor, bool hasMore});

class _ProfilePages<T, C extends Object> extends StatefulWidget {
  const _ProfilePages({
    super.key,
    required this.fetch,
    required this.identity,
    required this.builder,
  });

  final Future<_ReadPage<T, C>> Function(C? cursor) fetch;
  final Object Function(T item) identity;
  final Widget Function(BuildContext context, _ProfilePagesState<T, C> page)
  builder;

  @override
  State<_ProfilePages<T, C>> createState() => _ProfilePagesState<T, C>();
}

class _ProfilePagesState<T, C extends Object> extends State<_ProfilePages<T, C>> {
  List<T> items = [];
  Set<Object>? _seen;
  C? _cursor;
  bool loading = true;
  bool hasMore = false;
  Object? error;
  int _generation = 0;

  bool get isPrivate => switch (error) {
    AnimeWitcherAccountException(:final code) => code == 'profile-section-private',
    _ => false,
  };

  @override
  void initState() {
    super.initState();
    unawaited(_load(reset: true));
  }

  Future<void> refresh() => _load(reset: true);

  /// A separate catalogue can discover that this still-mounted preview has
  /// lost access. Drop it before the back transition reveals the profile.
  void dropRows(Object failure) {
    if (!mounted) return;
    _generation++;
    setState(() {
      items = [];
      _seen = null;
      _cursor = null;
      hasMore = false;
      loading = false;
      error = failure;
    });
  }

  Future<void> more() async {
    if (loading || !hasMore) return;
    await _load(reset: false);
  }

  Future<void> _load({required bool reset}) async {
    final generation = ++_generation;
    final cursor = reset ? null : _cursor;
    setState(() {
      loading = true;
      if (reset) {
        items = [];
        _seen = null;
        hasMore = false;
        error = null;
      }
    });
    try {
      final page = await widget.fetch(cursor);
      if (!mounted || generation != _generation) return;
      final unique = _seen ?? <Object>{
        for (final item in items) widget.identity(item),
      };
      final newKeys = <Object>{};
      final additions = <T>[];
      for (final item in page.items) {
        final key = widget.identity(item);
        if (!unique.contains(key) && newKeys.add(key)) additions.add(item);
      }
      setState(() {
        loading = false;
        _cursor = page.cursor;
        hasMore = page.hasMore && page.cursor != null && page.cursor != cursor;
        if (additions.isNotEmpty) items = [...items, ...additions];
        if (hasMore) {
          unique.addAll(newKeys);
          _seen = unique;
        } else {
          _seen = null;
        }
      });
    } catch (failure) {
      if (!mounted || generation != _generation) return;
      setState(() {
        loading = false;
        error = failure;
        items = [];
        _seen = null;
        hasMore = false;
        _cursor = null;
      });
    }
  }

  @override
  void dispose() {
    _generation++;
    _seen = null;
    items = [];
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, this);
}

class _ProfileActivity extends StatelessWidget {
  const _ProfileActivity({required this.profile, required this.owner});

  final AnimeWitcherPublicProfile profile;
  final AnimeWitcherProfile? owner;

  @override
  Widget build(BuildContext context) => _ProfileSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 6),
          child: _PanelHeading(
            icon: Icons.forum_outlined,
            title: appText(context, english: 'Activity', arabic: 'النشاط'),
          ),
        ),
        _activityTile(context, AnimeWitcherSocialKind.reviews),
        const Divider(height: 1, indent: 14, endIndent: 14),
        _activityTile(context, AnimeWitcherSocialKind.comments),
      ],
    ),
  );

  Widget _activityTile(BuildContext context, AnimeWitcherSocialKind kind) {
    final reviews = kind == AnimeWitcherSocialKind.reviews;
    final isOwn = owner != null;
    final colors = Theme.of(context).colorScheme;
    final visible = isOwn || (reviews ? profile.showReviews : profile.showComments);
    final count = reviews ? profile.reviewCount : profile.commentCount;
    final title = _activityTitle(context, kind, own: isOwn);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return ListTile(
      key: ValueKey('profile-${kind.name}'),
      leading: Icon(
        reviews ? Icons.rate_review_outlined : Icons.chat_bubble_outline_rounded,
        color: colors.onSurfaceVariant,
        size: 21,
      ),
      title: Text(title),
      subtitle: visible ? null : Text(_privateLabel(context)),
      trailing: visible
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (count != null)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(20),
                      color: colors.surfaceContainerHighest,
                    ),
                    child: Text(
                      '$count',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                const SizedBox(width: 6),
                Icon(
                  rtl ? Icons.chevron_left_rounded : Icons.chevron_right_rounded,
                  // Material chevrons mirror themselves in RTL. We have
                  // already chosen the physical direction, so do not flip it.
                  textDirection: TextDirection.ltr,
                  color: colors.onSurfaceVariant,
                ),
              ],
            )
          : Icon(Icons.lock_outline_rounded, color: colors.onSurfaceVariant),
      onTap: !visible
          ? null
          : () => unawaited(
              Navigator.of(context).push<void>(
                MaterialPageRoute<void>(
                  builder: (_) => isOwn
                      ? AnimeWitcherMyCommentsScreen(isReviews: reviews)
                      : _PublicActivityScreen(
                          profileId: profile.documentId,
                          kind: kind,
                        ),
                ),
              ),
            ),
    );
  }
}

String _activityTitle(
  BuildContext context,
  AnimeWitcherSocialKind kind, {
  bool own = false,
}) => switch ((kind, own)) {
  (AnimeWitcherSocialKind.reviews, true) =>
    appText(context, english: 'My reviews', arabic: 'مراجعاتي'),
  (AnimeWitcherSocialKind.reviews, false) =>
    appText(context, english: 'Reviews', arabic: 'المراجعات'),
  (AnimeWitcherSocialKind.comments, true) =>
    appText(context, english: 'My comments', arabic: 'تعليقاتي'),
  (AnimeWitcherSocialKind.comments, false) =>
    appText(context, english: 'Comments', arabic: 'التعليقات'),
};

class _PublicActivityScreen extends ConsumerStatefulWidget {
  const _PublicActivityScreen({required this.profileId, required this.kind});

  final String profileId;
  final AnimeWitcherSocialKind kind;

  @override
  ConsumerState<_PublicActivityScreen> createState() =>
      _PublicActivityScreenState();
}

class _PublicActivityScreenState extends ConsumerState<_PublicActivityScreen> {
  AnimeWitcherCommentSort _sort = AnimeWitcherCommentSort.newest;

  void _changeSort(String selected) {
    final next = AnimeWitcherCommentSort.fromNameOr(selected, _sort);
    if (next == _sort) return;
    // The page subtree is keyed by sort, so its cursor and any in-flight
    // response are retired before the new ordering starts.
    setState(() => _sort = next);
  }

  @override
  Widget build(BuildContext context) {
    final viewer = ref.watch(
      animeWitcherAccountControllerProvider.select((value) {
        final profile = value.asData?.value.profile;
        return (profile?.uid, profile?.documentId, value.isLoading);
      }),
    );
    final profileId = widget.profileId;
    final kind = widget.kind;
    final sort = _sort;
    final isReviews = kind == AnimeWitcherSocialKind.reviews;
    // Resolve the inset before Scaffold adds the overlaid app bar to its
    // body's MediaQuery. Resolving it in the page builder counts the toolbar
    // twice and leaves a full extra bar of empty space above the first card.
    final topInset = appPageHeaderContentTopInset(context);
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppPageAppBar(
        title: _activityTitle(context, kind),
        onBack: () => Navigator.of(context).maybePop(),
        actions: appleUsesPersistentLiquidGlassHeader
            ? const <Widget>[]
            : AnimeWitcherCommentSortControl.appBarActions(
                tooltip: isReviews
                    ? appText(context, english: 'Sort reviews', arabic: 'ترتيب المراجعات')
                    : appText(context, english: 'Sort comments', arabic: 'ترتيب التعليقات'),
                selectedValue: sort.name,
                items: AnimeWitcherCommentSortControl.menuItems(
                  english: appUsesEnglish(context),
                ),
                onSelected: _changeSort,
              ),
      ),
      body: viewer.$3
          ? const Center(child: CircularProgressIndicator())
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: _ProfilePages<AnimeWitcherComment, AnimeWitcherPublicActivityCursor>(
                  key: ValueKey((profileId, kind, viewer, sort)),
                  fetch: (cursor) async {
                    final page = await ref.read(animeWitcherAccountServiceProvider)
                        .loadPublicProfileActivity(
                          profileId,
                          kind: kind,
                          sort: sort,
                          cursor: cursor,
                        );
                    return (
                      items: page.items.where((item) => item.published).toList(growable: false),
                      cursor: page.cursor,
                      hasMore: page.hasMore,
                    );
                  },
                  identity: (item) => item.path,
                  builder: (context, page) {
                    if (page.loading && page.items.isEmpty) {
                      return CommentListSkeleton(topInset: topInset, mine: true);
                    }
                    return MouseDragRefreshIndicator(
                      onRefresh: page.refresh,
                      child: ListView.separated(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: EdgeInsets.fromLTRB(12, topInset + 12, 12, 28),
                        itemCount: page.items.length + 1,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (context, index) {
                          if (index < page.items.length) {
                            final comment = page.items[index];
                            return AnimeWitcherAccountActivityCard(
                              key: ValueKey(comment.path),
                              comment: comment,
                              isReviews: isReviews,
                              hideSpoilers: true,
                              menu: AnimeWitcherDiscussionReportAction(
                                comment: comment,
                              ),
                              // This feed was opened from the same author's
                              // profile. Avatar tap returns there directly.
                              onViewProfile: comment.userId == profileId
                                  ? () => Navigator.of(context).maybePop()
                                  : null,
                            );
                          }
                          if (page.loading) {
                            return const CommentListSkeleton.footer(mine: true);
                          }
                          if (page.isPrivate) {
                            return _ProfileMessage(
                              icon: Icons.lock_outline_rounded,
                              title: _privateLabel(context),
                            );
                          }
                          if (page.error != null) {
                            return _ProfileMessage(
                              icon: Icons.cloud_off_outlined,
                              title: appText(
                                context,
                                english: 'Could not load activity',
                                arabic: 'تعذر تحميل النشاط',
                              ),
                              action: TextButton(
                                onPressed: () => unawaited(page.refresh()),
                                child: Text(_retryLabel(context)),
                              ),
                            );
                          }
                          if (page.hasMore) {
                            return Center(
                              child: TextButton(
                                onPressed: () => unawaited(page.more()),
                                child: Text(_moreLabel(context)),
                              ),
                            );
                          }
                          if (page.items.isEmpty) {
                            return _ProfileMessage(
                              icon: Icons.forum_outlined,
                              title: isReviews
                                  ? appText(
                                      context,
                                      english: 'No published reviews',
                                      arabic: 'لا توجد مراجعات منشورة',
                                    )
                                  : appText(
                                      context,
                                      english: 'No published comments',
                                      arabic: 'لا توجد تعليقات منشورة',
                                    ),
                            );
                          }
                          return const SizedBox.shrink();
                        },
                      ),
                    );
                  },
                ),
              ),
            ),
    );
  }
}
