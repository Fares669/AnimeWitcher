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
  });

  final String title;
  final IconData icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => _ProfileSurface(
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _PanelHeading(icon: icon, title: title),
          const SizedBox(height: 10),
          ...children,
        ],
      ),
    ),
  );
}

class _PanelHeading extends StatelessWidget {
  const _PanelHeading({required this.icon, required this.title});

  final IconData icon;
  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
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
        hasMore = false;
        error = null;
      }
    });
    try {
      final page = await widget.fetch(cursor);
      if (!mounted || generation != _generation) return;
      final unique = <Object>{
        for (final item in items) widget.identity(item),
      };
      setState(() {
        loading = false;
        _cursor = page.cursor;
        hasMore = page.hasMore && page.cursor != null && page.cursor != cursor;
        items = [
          ...items,
          for (final item in page.items)
            if (unique.add(widget.identity(item))) item,
        ];
      });
    } catch (failure) {
      if (!mounted || generation != _generation) return;
      setState(() {
        loading = false;
        error = failure;
        items = [];
        hasMore = false;
        _cursor = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, this);
}

class _ProfileFavorites extends ConsumerWidget {
  const _ProfileFavorites({
    required this.profileId,
    required this.isVisible,
  });

  final String profileId;
  final bool isVisible;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final title = appText(context, english: 'Favorites', arabic: 'المفضلة');
    if (!isVisible) return _privateFavorites(context, title);

    return _ProfilePages<MultimediaItem, FirestoreDocument>(
      key: ValueKey(profileId),
      fetch: (cursor) async {
        final page = await ref
            .read(animeWitcherAccountServiceProvider)
            .loadPublicProfileFavorites(profileId, cursor: cursor);
        return (items: page.items, cursor: page.cursor, hasMore: page.hasMore);
      },
      identity: multimediaCardFlightIdentity,
      builder: (context, page) {
        if (page.isPrivate) return _privateFavorites(context, title);

        return _ProfilePanel(
          title: title,
          icon: Icons.favorite_border_rounded,
          children: [
            if (page.items.isNotEmpty)
              _FavoritesRail(profileId: profileId, items: page.items)
            else if (!page.loading && !page.hasMore && page.error == null)
              _ProfileMessage(
                icon: Icons.bookmark_border_rounded,
                title: appText(
                  context,
                  english: 'No favorite titles yet',
                  arabic: 'لا توجد أعمال في المفضلة',
                ),
              ),
            if (page.loading) const _ProfileProgress(),
            if (page.error != null)
              _ProfileMessage(
                icon: Icons.cloud_off_outlined,
                title: appText(
                  context,
                  english: 'Could not load favorites',
                  arabic: 'تعذر تحميل المفضلة',
                ),
                action: TextButton(
                  onPressed: () => unawaited(page.refresh()),
                  child: Text(_retryLabel(context)),
                ),
              ),
            if (page.hasMore && !page.loading)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  onPressed: () => unawaited(page.more()),
                  child: Text(_moreLabel(context)),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _privateFavorites(BuildContext context, String title) =>
      _ProfileSurface(
        child: ListTile(
          leading: Icon(
            Icons.lock_outline_rounded,
            color: Theme.of(context).colorScheme.primary,
          ),
          title: Text(title),
          subtitle: Text(_privateLabel(context)),
        ),
      );
}

class _FavoritesRail extends StatelessWidget {
  const _FavoritesRail({required this.profileId, required this.items});

  final String profileId;
  final List<MultimediaItem> items;

  @override
  Widget build(BuildContext context) {
    final width = MultimediaCardLayout.cardWidth(context, isPortrait: true);
    const gap = 10.0;
    return SizedBox(
      height: width * 1.5 + MultimediaCardLayout.animeCaptionExtent(context) + 8,
      child: HomeShelfRail<MultimediaItem>(
        items: items,
        identity: multimediaCardFlightIdentity,
        stride: width + gap,
        gap: gap,
        inset: 0,
        itemBuilder: (context, index) {
          final item = items[index];
          return Padding(
            padding: const EdgeInsetsDirectional.only(end: gap),
            child: MultimediaCard.fromItem(
              item: item,
              heroTag: heroTagWithUrl('user-favorites/$profileId', item, index),
              onTap: () => unawaited(item.openCatalogDetails(context)),
            ),
          );
        },
      ),
    );
  }
}

class _ProfileProgress extends StatelessWidget {
  const _ProfileProgress();

  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.all(14),
    child: Center(
      child: SizedBox.square(
        dimension: 22,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
    ),
  );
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

class _PublicActivityScreen extends ConsumerWidget {
  const _PublicActivityScreen({required this.profileId, required this.kind});

  final String profileId;
  final AnimeWitcherSocialKind kind;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final viewer = ref.watch(
      animeWitcherAccountControllerProvider.select((value) {
        final profile = value.asData?.value.profile;
        return (profile?.uid, profile?.documentId, value.isLoading);
      }),
    );
    return Scaffold(
      appBar: AppPageAppBar.adaptive(
        context,
        title: _activityTitle(context, kind),
      ),
      body: viewer.$3
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              top: false,
              bottom: false,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 780),
                  child: _ProfilePages<AnimeWitcherComment, AnimeWitcherPublicActivityCursor>(
                    key: ValueKey((profileId, kind, viewer)),
                    fetch: (cursor) async {
                      final page = await ref.read(animeWitcherAccountServiceProvider)
                          .loadPublicProfileActivity(profileId, kind: kind, cursor: cursor);
                      return (
                        items: page.items.where((item) => item.published).toList(growable: false),
                        cursor: page.cursor,
                        hasMore: page.hasMore,
                      );
                    },
                    identity: (item) => item.path,
                    builder: (context, page) => MouseDragRefreshIndicator(
                      onRefresh: page.refresh,
                      child: ListView.builder(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: EdgeInsets.fromLTRB(
                          16, 12, 16, 20 + MediaQuery.paddingOf(context).bottom,
                        ),
                        itemCount: page.items.length + 1,
                        itemBuilder: (context, index) {
                          if (index < page.items.length) {
                            final comment = page.items[index];
                            return Padding(
                              key: ValueKey(comment.path),
                              padding: const EdgeInsets.only(bottom: 10),
                              child: _ProfilePost(comment: comment),
                            );
                          }
                          if (page.loading) return const _ProfileProgress();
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
                              title: kind == AnimeWitcherSocialKind.reviews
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
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}

class _ProfilePost extends StatefulWidget {
  const _ProfilePost({required this.comment});

  final AnimeWitcherComment comment;

  @override
  State<_ProfilePost> createState() => _ProfilePostState();
}

class _ProfilePostState extends State<_ProfilePost> {
  bool revealed = false;

  @override
  Widget build(BuildContext context) {
    final comment = widget.comment;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final animeId = comment.animeId?.trim() ?? '';
    final mangaId = comment.mangaId?.trim() ?? '';
    final time = formatRelativeTime(comment.date, english: appUsesEnglish(context));

    return _ProfileSurface(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    time,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
                AnimeWitcherDiscussionReportAction(comment: comment),
              ],
            ),
            if (comment.spoiler && !revealed)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  icon: const Icon(Icons.visibility_outlined),
                  onPressed: () => setState(() => revealed = true),
                  label: Text(
                    appText(context, english: 'Reveal spoiler', arabic: 'إظهار الحرق'),
                  ),
                ),
              )
            else
              SelectableText(comment.text),
            const SizedBox(height: 4),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                if (mangaId.isNotEmpty)
                  MangaCommentTag(id: mangaId, name: comment.mangaName)
                else if (animeId.isNotEmpty)
                  CommentContextTag(
                    Icons.movie_outlined,
                    animeId,
                    onTap: () => unawaited(
                      MultimediaItem(
                        title: animeId,
                        url: AnimeWitcherSyncIds.mainUrl(animeId),
                        posterUrl: '',
                        contentType: MultimediaContentType.anime,
                        provider: animeWitcherNativeProviderId,
                      ).openCatalogDetails(context),
                    ),
                  ),
                TextButton.icon(
                  icon: const Icon(Icons.chat_bubble_outline_rounded, size: 17),
                  onPressed: () => unawaited(
                    AnimeWitcherRepliesScreen.open(context, comment),
                  ),
                  label: Text(
                    comment.replies > 0
                        ? appText(
                            context,
                            english: 'Replies (${comment.replies})',
                            arabic: 'الردود (${comment.replies})',
                          )
                        : appText(context, english: 'Replies', arabic: 'الردود'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
