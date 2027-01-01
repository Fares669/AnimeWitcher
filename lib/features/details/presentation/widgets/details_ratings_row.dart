import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:animewitcher/core/utils/localized_text.dart';

import '../../../../core/account/account_providers.dart';
import '../../../../core/account/anime3rb_account_service.dart';
import '../../../../core/account/anime3rb_comment_models.dart';
import '../../../../core/account/animewitcher_account_models.dart';
import '../../../../core/account/animewitcher_comment_models.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/extensions/providers/anime3rb_provider.dart';
import '../../../../core/services/notification_service.dart';
import '../../../../core/storage/anime3rb_library_service.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../comments/presentation/anime3rb_comments_screen.dart';
import '../../../comments/presentation/animewitcher_comments_screen.dart';
import '../details_ratings.dart';
// The two toast strings moved with the actions that show them. They are
// still part of this file's surface: the panel is what a caller looks at.
import 'details_rating_actions.dart';
export 'details_rating_actions.dart'
    show kRateLoginRequiredToast, kReviewsClosedToast;
import 'scale_rating_bar.dart';

const Key kDetailsRatingsRowKey = Key('details-ratings-row');
const Key kDetailsRatingsWitcherKey = Key('details-ratings-witcher');
const Key kDetailsRatingsMalKey = Key('details-ratings-mal');
const Key kDetailsRatingsImdbKey = Key('details-ratings-imdb');
const Key kDetailsRatingsRateButtonKey = Key('details-ratings-rate-button');
const Key kDetailsRatingsReviewsButtonKey = Key(
  'details-ratings-reviews-button',
);
const Key kDetailsRatingsUserStarsKey = Key('details-ratings-user-stars');
const Key kDetailsRatingsMalBadgeKey = Key('details-ratings-mal-badge');
const Key kDetailsRatingsMalStarKey = Key('details-ratings-mal-star');
const Key kDetailsRatingsImdbBadgeKey = Key('details-ratings-imdb-badge');
const Key kDetailsRatingsImdbStarKey = Key('details-ratings-imdb-star');
const Key kDetailsRatingsCompactKey = Key('details-ratings-compact');
const Key kDetailsRatingsCompactWitcherKey = Key(
  'details-ratings-compact-witcher',
);
const Key kDetailsRatingsCompactExternalKey = Key(
  'details-ratings-compact-external',
);
const Key kDetailsRatingsCompactExternalBadgeKey = Key(
  'details-ratings-compact-external-badge',
);

const Color kMalBadgeBlue = Color(0xFF2E51A2);
const Color kImdbBadgeYellow = Color(0xFFF5C518);

String _providerRatingLabel(BuildContext context, AnimeDetailsRatings ratings) {
  if (ratings.isAnime3rb)
    return appText(
      context,
      english: 'Anime3rb rating',
      arabic: 'تقييم أنمي عرب',
    );
  if (ratings.isWitanime)
    return appText(
      context,
      english: 'WitAnime rating',
      arabic: 'تقييم WitAnime',
    );
  return appText(
    context,
    english: 'AnimeWitcher rating',
    arabic: 'تقييم انمي ويتشر',
  );
}

bool hasDetailsRatingsSummary(MultimediaItem item) =>
    AnimeDetailsRatings.fromItem(item).hasSummary;

class DetailsRatingsSummary extends StatelessWidget {
  const DetailsRatingsSummary({
    super.key,
    required this.ratings,
    this.openLink,
    this.centered = false,
  });

  final AnimeDetailsRatings ratings;
  final Future<bool> Function(Uri)? openLink;
  final bool centered;

  Future<void> _openReference(
    BuildContext context,
    Uri uri,
    String name,
  ) async {
    try {
      if (await (openLink?.call(uri) ??
          launchUrl(uri, mode: LaunchMode.externalApplication))) {
        return;
      }
    } on Exception {
      // Some devices don't have a browser that can handle the link.
    }
    if (context.mounted) {
      notificationServiceOf(context).showError(
        appText(
          context,
          english: 'Could not open $name',
          arabic: 'تعذّر فتح $name',
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!ratings.hasSummary) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final scoreStyle = theme.textTheme.bodyMedium?.copyWith(
      color: colors.onSurface.withValues(alpha: 0.76),
      fontWeight: FontWeight.w700,
      height: 1.2,
    );
    final fontSize = scoreStyle?.fontSize ?? 14;

    Widget external({
      required Key key,
      Key? badgeKey,
      required String label,
      required String name,
      required Color background,
      Color foreground = Colors.white,
      required String score,
      String? mangaHost,
      String? mangaId,
    }) {
      final id = mangaId == null
          ? null
          : int.tryParse(mangaId.trim(), radix: 10);
      final uri = mangaHost != null && id != null && id > 0
          ? Uri.https(mangaHost, '/manga/$id')
          : null;
      final badge = Row(
        mainAxisSize: MainAxisSize.min,
        textDirection: TextDirection.ltr,
        children: [
          Container(
            key: badgeKey,
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2.5),
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(5),
            ),
            child: Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(
                color: foreground,
                fontSize: (fontSize - 3).clamp(10.0, 12.0).toDouble(),
                fontWeight: FontWeight.w800,
                letterSpacing: 0.3,
                height: 1,
              ),
            ),
          ),
          const SizedBox(width: 4),
          Text(score, style: scoreStyle),
        ],
      );
      return Semantics(
        key: key,
        label: '$name: $score',
        excludeSemantics: true,
        link: uri != null,
        onTap: uri == null ? null : () => _openReference(context, uri, name),
        child: uri == null
            ? badge
            : Tooltip(
                message: appText(
                  context,
                  english: 'Open manga on $name',
                  arabic: 'فتح صفحة المانغا في $name',
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(5),
                  onTap: () => _openReference(context, uri, name),
                  child: badge,
                ),
              ),
      );
    }

    final isImdb = ratings.showImdbColumn;
    final scores = [
      if (ratings.witcherScore case final score?)
        Semantics(
          key: kDetailsRatingsCompactWitcherKey,
          label: _providerRatingLabel(context, ratings),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.star_rounded,
                size: fontSize + 3,
                color: AppTheme.animeWitcherAccent,
              ),
              const SizedBox(width: 4),
              Text(formatRatingScore(score), style: scoreStyle),
            ],
          ),
        ),
      if (ratings.externalScore case final score?)
        external(
          key: ratings.isManga
              ? const ValueKey('manga-rating-mal')
              : kDetailsRatingsCompactExternalKey,
          badgeKey: kDetailsRatingsCompactExternalBadgeKey,
          label: isImdb ? 'IMDb' : 'MAL',
          name: isImdb ? 'IMDb' : 'MyAnimeList',
          background: isImdb ? kImdbBadgeYellow : kMalBadgeBlue,
          foreground: isImdb ? Colors.black : Colors.white,
          score: formatRatingScore(score),
          mangaHost: ratings.isManga ? 'myanimelist.net' : null,
          mangaId: ratings.isManga ? ratings.malId : null,
        ),
      if (ratings.aniListScore case final score?)
        external(
          key: const ValueKey('manga-rating-anilist'),
          label: 'AniList',
          name: 'AniList',
          background: const Color(0xFF126B98),
          score: '${formatRatingScore(score)}%',
          mangaHost: 'anilist.co',
          mangaId: ratings.aniListId,
        ),
    ];
    // Align to the title in the page direction. Only the individual score
    // labels read left-to-right. Three manga scores can wrap between sources
    // on small phones instead of shrinking the whole row to unreadable text.
    final alignment = centered
        ? Alignment.center
        : AlignmentDirectional.centerStart.resolve(Directionality.of(context));
    return Align(
      alignment: alignment,
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
            if (ratings.isManga ||
                (scores.length > 1 && constraints.maxWidth < 150 * scale)) {
              return Wrap(
                key: kDetailsRatingsCompactKey,
                alignment: centered
                    ? WrapAlignment.center
                    : alignment.x > 0
                    ? WrapAlignment.end
                    : WrapAlignment.start,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final score in scores)
                    FittedBox(fit: BoxFit.scaleDown, child: score),
                ],
              );
            }
            return FittedBox(
              key: kDetailsRatingsCompactKey,
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < scores.length; i++) ...[
                    if (i != 0)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 5),
                        child: Text(
                          '•',
                          style: scoreStyle?.copyWith(
                            color: colors.onSurfaceVariant.withValues(
                              alpha: 0.55,
                            ),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    scores[i],
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class DetailsRatingsRow extends ConsumerStatefulWidget {
  const DetailsRatingsRow({
    super.key,
    required this.item,
    this.showSummary = true,
  });

  final MultimediaItem item;
  final bool showSummary;

  @override
  ConsumerState<DetailsRatingsRow> createState() => _DetailsRatingsRowState();
}

class _DetailsRatingsRowState extends ConsumerState<DetailsRatingsRow> {
  int? _userRating;
  bool _loadingRating = false;
  bool _loadedRating = false;
  bool _ratingLoadScheduled = false;
  String? _loadedAnimeId;
  int _routeGeneration = 0;
  int _loadGeneration = 0;
  Object? _openingReviewsTicket;

  AnimeDetailsRatings get _ratings => AnimeDetailsRatings.fromItem(widget.item);

  @override
  void initState() {
    super.initState();
    _scheduleUserRatingLoad();
  }

  void _scheduleUserRatingLoad() {
    // initState and the first signed-in build can both request the same
    // initial read before post-frame callbacks run.
    if (_ratingLoadScheduled) return;
    _ratingLoadScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _ratingLoadScheduled = false;
      if (mounted && !_loadingRating) _loadUserRating();
    });
  }

  @override
  void didUpdateWidget(covariant DetailsRatingsRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.url != widget.item.url ||
        oldWidget.item.provider != widget.item.provider) {
      ++_routeGeneration;
      _openingReviewsTicket = null;
      _userRating = null;
      _loadedRating = false;
      _loadUserRating();
    }
  }

  bool _isCurrent(int generation) => mounted && _routeGeneration == generation;

  Future<void> _loadUserRating() async {
    final generation = ++_loadGeneration;
    final item = widget.item;
    final isAnime3rb = item.provider == Anime3rbProvider.id;
    final nativeService = isAnime3rb
        ? null
        : ref.read(animeWitcherAccountServiceProvider);
    final id = isAnime3rb ? item.url : animeWitcherAnimeIdFromItem(item);
    final signedIn = isAnime3rb
        ? ref.read(anime3rbAccountServiceProvider).isSignedIn
        : nativeService!.isSignedIn;
    if (!signedIn || id.isEmpty) {
      setState(() {
        _userRating = null;
        _loadingRating = false;
        _loadedRating = false;
        _loadedAnimeId = id;
      });
      return;
    }
    setState(() {
      _loadingRating = true;
      _loadedAnimeId = id;
    });
    try {
      final rating = isAnime3rb
          ? await ref.read(anime3rbLibraryServiceProvider).loadUserRating(item)
          : await nativeService!.loadAnimeUserRating(id);
      if (!mounted || _loadGeneration != generation) return;
      setState(() {
        _userRating = rating;
        _loadingRating = false;
        _loadedRating = true;
      });
    } catch (_) {
      if (!mounted || _loadGeneration != generation) return;
      setState(() {
        _loadingRating = false;
        _loadedRating = true;
      });
    }
  }

  void _setRating(int? value) {
    ++_loadGeneration;
    setState(() {
      _userRating = value;
      _loadingRating = false;
      _loadedRating = true;
    });
  }

  void _toast(String message, {bool info = true}) {
    final notifications = ref.read(notificationServiceProvider);
    if (info) {
      notifications.showInfo(message);
    } else {
      notifications.showError(message);
    }
  }

  Future<void> _onRatePressed() async {
    final generation = _routeGeneration;
    final ratings = _ratings;
    if (widget.item.provider == Anime3rbProvider.id) {
      final outcome = await openAnimeRatingDialog(
        context,
        ref,
        ratings: ratings,
        item: widget.item,
        initialRating: _userRating ?? 0,
      );
      if (!_isCurrent(generation) || !outcome.changed) return;
      _setRating(outcome.rating);
      return;
    }

    final service = ref.read(animeWitcherAccountServiceProvider);
    if (!service.isSignedIn) {
      _toast(
        appText(
          context,
          english: 'Sign in required',
          arabic: kRateLoginRequiredToast,
        ),
      );
      return;
    }
    if (!ratings.canRate) return;
    final selected = await showAnimeRatingDialog(
      context,
      initialRating: _userRating ?? 0,
    );
    if (!_isCurrent(generation) || selected == null) return;
    try {
      if (selected == 0) {
        await service.clearAnimeUserRating(ratings.animeId);
        if (!_isCurrent(generation)) return;
        _setRating(null);
      } else {
        final saved = await service.saveAnimeUserRating(
          ratings.animeId,
          selected,
        );
        if (!_isCurrent(generation)) return;
        _setRating(saved);
      }
    } catch (error) {
      if (!_isCurrent(generation)) return;
      if (error is AnimeWitcherAccountException &&
          error.code == 'not-signed-in') {
        _toast(
          appText(
            context,
            english: 'Sign in required',
            arabic: kRateLoginRequiredToast,
          ),
        );
      } else {
        _toast(
          appUsesEnglish(context)
              ? 'Could not save your rating'
              : error.toString(),
          info: false,
        );
      }
    }
  }

  bool _isCurrentReviewOrigin(int generation) =>
      _isCurrent(generation) && ModalRoute.of(context)?.isCurrent != false;

  Future<void> _onReviewsPressed() async {
    final generation = _routeGeneration;
    if (_openingReviewsTicket != null || !_isCurrentReviewOrigin(generation)) {
      return;
    }
    final ticket = _openingReviewsTicket = Object();
    try {
      await _openReviewsFrom(generation);
    } finally {
      if (identical(_openingReviewsTicket, ticket)) {
        _openingReviewsTicket = null;
      }
    }
  }

  Future<void> _openReviewsFrom(int generation) async {
    if (widget.item.provider == Anime3rbProvider.id) {
      final a3Target = Anime3rbCommentTarget.fromAnime(widget.item);
      if (a3Target == null || !_isCurrentReviewOrigin(generation)) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => Anime3rbCommentsScreen(target: a3Target),
        ),
      );
      return;
    }
    final ratings = _ratings;
    if (ratings.reviewsClosed) {
      _toast(
        appText(
          context,
          english: 'Reviews are closed for this anime',
          arabic: kReviewsClosedToast,
        ),
      );
      return;
    }
    final service = ref.read(animeWitcherAccountServiceProvider);
    if (service.isSignedIn && ratings.animeId.isNotEmpty) {
      try {
        final closed = await service.isAnimeReviewsClosed(ratings.animeId);
        if (!_isCurrentReviewOrigin(generation)) return;
        if (closed) {
          _toast(
            appText(
              context,
              english: 'Reviews are closed for this anime',
              arabic: kReviewsClosedToast,
            ),
          );
          return;
        }
      } catch (_) {
        // Keep the local details flag as the fallback.
      }
    }
    final target = animeWitcherAnimeReviewTarget(widget.item);
    if (target == null || !_isCurrentReviewOrigin(generation)) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AnimeWitcherCommentsScreen(target: target),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isAnime3rb = widget.item.provider == Anime3rbProvider.id;
    late final bool signedIn;
    if (isAnime3rb) {
      ref.watch(anime3rbAccountRevisionProvider);
      signedIn = ref.read(anime3rbAccountServiceProvider).isSignedIn;
    } else {
      final account = ref.watch(animeWitcherAccountControllerProvider);
      signedIn =
          account.asData?.value.isSignedIn ??
          ref.read(animeWitcherAccountServiceProvider).isSignedIn;
    }
    final ratings = _ratings;
    final animeId = isAnime3rb ? widget.item.url : ratings.animeId;
    if (signedIn &&
        animeId.isNotEmpty &&
        !_loadingRating &&
        (!_loadedRating || _loadedAnimeId != animeId)) {
      _scheduleUserRatingLoad();
    }

    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final showExternal = ratings.showExternalColumn;
    final shownRating = signedIn ? _userRating ?? 0 : 0;

    return DecoratedBox(
      key: kDetailsRatingsRowKey,
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: colors.outlineVariant.withValues(alpha: 0.38),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 14, 12, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.showSummary)
              Directionality(
                textDirection: TextDirection.ltr,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: _witcherColumn(context, ratings, shownRating),
                    ),
                    if (showExternal) ...[
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: SizedBox(
                          height: 72,
                          child: VerticalDivider(
                            width: 1,
                            thickness: 1,
                            color: colors.outlineVariant.withValues(
                              alpha: 0.55,
                            ),
                          ),
                        ),
                      ),
                      Expanded(child: _externalColumn(context, ratings)),
                    ],
                  ],
                ),
              ),
            if (widget.showSummary) const SizedBox(height: 12),
            Directionality(
              textDirection: TextDirection.ltr,
              child: Row(
                children: [
                  if (ratings.canRate) ...[
                    Expanded(
                      child: _RatingsActionButton(
                        key: kDetailsRatingsRateButtonKey,
                        icon: shownRating > 0
                            ? Icons.star_rounded
                            : Icons.star_outline_rounded,
                        iconColor: shownRating > 0
                            ? AppTheme.animeWitcherAccent
                            : null,
                        label: shownRating > 0
                            ? '$shownRating/10'
                            : appText(
                                context,
                                english: 'Rate this',
                                arabic: 'قيّم',
                              ),
                        onPressed: _onRatePressed,
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: _RatingsActionButton(
                      key: kDetailsRatingsReviewsButtonKey,
                      icon: Icons.rate_review_outlined,
                      label: ratings.isAnime3rb
                          ? appText(
                              context,
                              english: 'Comments',
                              arabic: 'التعليقات',
                            )
                          : appText(
                              context,
                              english: 'Reviews',
                              arabic: 'المراجعات',
                            ),
                      onPressed: _onReviewsPressed,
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

  Widget _witcherColumn(
    BuildContext context,
    AnimeDetailsRatings ratings,
    int shownRating,
  ) {
    final theme = Theme.of(context);
    final score = ratings.witcherScore;
    return KeyedSubtree(
      key: kDetailsRatingsWitcherKey,
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Column(
          children: [
            Text(
              _providerRatingLabel(context, ratings),
              textAlign: TextAlign.center,
              style: theme.textTheme.labelLarge?.copyWith(
                color: AppTheme.animeWitcherAccent,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              textDirection: TextDirection.ltr,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(
                  Icons.star_rounded,
                  size: 26,
                  color: AppTheme.animeWitcherAccent,
                ),
                const SizedBox(width: 6),
                Text(
                  score == null ? '—' : formatRatingScore(score),
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                    height: 1,
                  ),
                ),
              ],
            ),
            if (ratings.witcherVoteCount case final count?) ...[
              const SizedBox(height: 4),
              Text(
                appText(
                  context,
                  english:
                      "${MaterialLocalizations.of(context).formatDecimal(count)} ${count == 1 ? 'vote' : 'votes'}",
                  arabic: '$count تصويت',
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 8),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: ScaleRatingBar(
                key: kDetailsRatingsUserStarsKey,
                rating: shownRating,
                enabled: ratings.canRate,
                starSize: 18,
                padding: const EdgeInsets.symmetric(horizontal: 1),
                onChanged: ratings.canRate ? (_) => _onRatePressed() : null,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _externalColumn(BuildContext context, AnimeDetailsRatings ratings) {
    final theme = Theme.of(context);
    final source = ratings.externalSource;
    final isImdb = source == ExternalRatingSource.imdb;
    final score = ratings.externalScore;
    final users = ratings.displayedExternalScoringUsers;
    final badgeColor = isImdb ? kImdbBadgeYellow : kMalBadgeBlue;
    final badgeTextColor = isImdb ? Colors.black : Colors.white;
    final columnKey = isImdb ? kDetailsRatingsImdbKey : kDetailsRatingsMalKey;
    final badgeKey = isImdb
        ? kDetailsRatingsImdbBadgeKey
        : kDetailsRatingsMalBadgeKey;
    final starKey = isImdb
        ? kDetailsRatingsImdbStarKey
        : kDetailsRatingsMalStarKey;

    return KeyedSubtree(
      key: columnKey,
      child: Column(
        children: [
          Container(
            key: badgeKey,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: badgeColor,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              isImdb ? 'IMDb' : 'MAL',
              style: theme.textTheme.labelSmall?.copyWith(
                color: badgeTextColor,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.6,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            textDirection: TextDirection.ltr,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                key: starKey,
                Icons.star_rounded,
                size: 26,
                color: badgeColor,
              ),
              const SizedBox(width: 6),
              Text(
                score == null ? '—' : formatRatingScore(score),
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                  height: 1,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            isImdb
                ? 'IMDb Score'
                : users == null
                ? 'MAL Score'
                : '($users)',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _RatingsActionButton extends StatelessWidget {
  const _RatingsActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.iconColor,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final foreground = colors.onSurface;
    return Material(
      color: colors.surfaceContainerHigh.withValues(alpha: 0.92),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 18, color: iconColor ?? foreground),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      color: foreground,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Future<int?> showAnimeRatingDialog(
  BuildContext context, {
  required int initialRating,
}) {
  var rating = initialRating.clamp(0, 10);
  return showDialog<int>(
    context: context,
    builder: (dialogContext) {
      return StatefulBuilder(
        builder: (context, setDialogState) {
          final parts = buildAnimeRatingDialogParts(
            context,
            dialogContext: dialogContext,
            initialRating: initialRating,
            rating: rating,
            onConfirm: () => Navigator.pop(dialogContext, rating),
            onChanged: (value) => setDialogState(() => rating = value),
          );
          // Fixed actions can occupy the entire dialog on short screens
          // with large text. Scroll them together with the stars only then.
          final media = MediaQuery.of(context);
          final availableHeight =
              media.size.height -
              media.viewInsets.vertical -
              media.padding.vertical;
          final scrollActions =
              availableHeight < 150 + media.textScaler.scale(56);
          return AlertDialog(
            scrollable: true,
            title: Text(appText(context, english: 'Rate this', arabic: 'قيّم')),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ...parts.inputs,
                  if (scrollActions) ...[
                    const SizedBox(height: 16),
                    Wrap(
                      alignment: WrapAlignment.start,
                      spacing: 4,
                      runSpacing: 4,
                      children: parts.buttons,
                    ),
                  ],
                ],
              ),
            ),
            actionsAlignment: MainAxisAlignment.spaceBetween,
            actions: scrollActions ? null : parts.buttons,
          );
        },
      );
    },
  );
}
