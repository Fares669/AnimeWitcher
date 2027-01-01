import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../shared/widgets/card_flight.dart';
import '../../../core/router/app_router.dart';
import '../../../core/extensions/item_provider_resolution.dart';
import '../../../core/extensions/base_provider.dart';
import '../../home/presentation/view_all_screen.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/account/animewitcher_comment_models.dart';
import '../../../core/account/anime3rb_account_service.dart';
import '../../../core/account/anime3rb_comment_models.dart';
import '../../../core/account/animewitcher_account_service.dart';
import '../../../core/account/witanime_account_service.dart';
import '../../../core/extensions/providers/anime3rb_provider.dart';
import '../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../core/extensions/providers/witanime_provider.dart';
import '../../../core/storage/anime3rb_library_service.dart';
import '../../../core/storage/witanime_library_service.dart';
import '../../characters/presentation/anime_characters_screen.dart';
import '../../characters/presentation/character_details_screen.dart';
import 'related_anime_screen.dart';
import '../../comments/presentation/anime3rb_comments_screen.dart';
import '../../comments/presentation/animewitcher_comments_screen.dart';
import '../../../core/utils/resume_episode.dart';
import '../../../core/utils/franchise_works.dart';
import '../../../core/theme/app_theme.dart';
import 'details_item_merge.dart';
import 'details_library_membership.dart';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:animewitcher/core/utils/responsive_breakpoints.dart';

import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:animewitcher/shared/widgets/apple_liquid_glass.dart';
import 'package:animewitcher/shared/widgets/recoverable_network_state.dart';

import '../../library/presentation/library_provider.dart';
import '../../library/presentation/library_auth.dart';
import '../../../core/storage/library_category.dart';
import '../../../core/account/account_providers.dart';
import '../../../shared/widgets/account_avatar_button.dart';
import '../../settings/presentation/general_settings_provider.dart';
import '../../../core/services/artwork_fallback_service.dart';

import 'details_controller.dart';
import 'download_launcher.dart';
import "widgets/details_layout_widgets.dart";
import "widgets/episode_browse.dart";
import "widgets/details_desktop_hero.dart";
import "widgets/details_extra_tabs.dart";
import "widgets/details_poster_grid.dart";
import "widgets/anime_information_section.dart";
import "widgets/witanime_report_dialog.dart";
import "widgets/animewitcher_report_dialog.dart";
import "../../../core/account/animewitcher_title_report.dart";
import "adult_content_warning.dart";

import 'package:animewitcher/l10n/generated/app_localizations.dart';

import 'package:animewitcher/core/utils/localized_text.dart';
import 'package:animewitcher/core/services/notification_service.dart';

import 'widgets/details_hero_actions.dart';
import 'widgets/anime_overview_sheet.dart';
import 'widgets/cinematic_anime_details_hero.dart';
import 'widgets/details_hero_library_actions.dart';
import 'widgets/details_hero_synopsis.dart';
import 'widgets/details_expandable_section_header.dart';
import 'widgets/next_airing_chip.dart';
import 'widgets/details_comments_preview.dart';
import 'widgets/details_artwork_viewer.dart';
import 'widgets/details_anime_news.dart';
import 'widgets/desktop_episode_loading.dart';
import 'widgets/episode_card.dart';
import 'widgets/episode_selection_dock.dart';
import 'details_ratings.dart';
import 'widgets/details_rating_actions.dart';

import 'package:url_launcher/url_launcher.dart';
import 'package:animewitcher/core/utils/catalog_title.dart';
import 'package:animewitcher/core/utils/catalog_vocabulary.dart';

class _SliverStageGate extends StatelessWidget {
  const _SliverStageGate({
    required this.stage,
    required this.minStage,
    required this.builder,
    this.placeholderHeight = 0,
  });

  final ValueListenable<int> stage;
  final int minStage;
  final WidgetBuilder builder;
  final double placeholderHeight;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: stage,
      builder: (context, value, _) {
        if (value >= minStage) return builder(context);
        return SliverToBoxAdapter(
          child: placeholderHeight > 0
              ? SizedBox(height: placeholderHeight)
              : const SizedBox.shrink(),
        );
      },
    );
  }
}

class _DetailsLoadFailure extends StatefulWidget {
  const _DetailsLoadFailure({
    required this.onRetry,
    required this.title,
    required this.message,
  });

  final Future<void> Function() onRetry;
  final String title;
  final String message;

  @override
  State<_DetailsLoadFailure> createState() => _DetailsLoadFailureState();
}

class _DetailsLoadFailureState extends State<_DetailsLoadFailure>
    with NetworkRetryState<_DetailsLoadFailure> {
  @override
  Future<void> Function() get onRetry => widget.onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      liveRegion: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.wifi_off_rounded,
            size: 68,
            color: theme.colorScheme.error,
          ),
          const SizedBox(height: 18),
          Text(
            widget.title,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            widget.message,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 22),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 12,
            runSpacing: 12,
            children: [
              buildRetryButton(context),
              OutlinedButton.icon(
                onPressed: () {
                  if (GoRouter.maybeOf(context) == null) return;
                  const DownloadsRoute().go(context);
                },
                icon: const Icon(Icons.download_for_offline_rounded),
                label: Text(
                  appText(context, english: 'Downloads', arabic: 'التنزيلات'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class DetailsScreen extends ConsumerStatefulWidget {
  final MultimediaItem item;
  final bool autoPlay;
  final String? resumeEpisodeUrl;
  final int? resumeEpisodeNumber;
  final int? resumeSeason;

  const DetailsScreen({
    super.key,
    required this.item,
    this.autoPlay = false,
    this.resumeEpisodeUrl,
    this.resumeEpisodeNumber,
    this.resumeSeason,
  });

  @override
  ConsumerState<DetailsScreen> createState() => _DetailsScreenState();
}

// Domain equality is for list membership and omits artwork. Watch exact
// identities, except for the controller's confirmed empty-section copies.
class _DetailsPageItem {
  _DetailsPageItem(DetailsState state, {required MultimediaItem fallback})
    : details = state.beforeEmptySections?.details ?? state.details,
      item = state.beforeEmptySections?.item ?? state.item ?? fallback;

  final AsyncValue<MultimediaItem?> details;
  final MultimediaItem item;

  @override
  bool operator ==(Object other) =>
      other is _DetailsPageItem &&
      identical(details, other.details) &&
      identical(item, other.item);

  @override
  int get hashCode =>
      Object.hash(identityHashCode(details), identityHashCode(item));
}

class _DetailsScreenState extends ConsumerState<DetailsScreen>
    with TickerProviderStateMixin, DetailsLibraryMembership<DetailsScreen> {
  bool _didTriggerAutoPlay = false;
  bool _episodesExpanded = false;
  bool _episodesVisible = false;
  bool? _episodesLayoutMode;
  bool _legacyEpisodesExpanded = false;
  bool _cinematicEpisodesExpanded = true;
  int _episodesLayoutRevision = 0;
  bool _cinematicEpisodeLoadQueued = false;
  bool _cinematicEpisodeLoadRequested = false;
  static const _episodeLoadingRowCount = 10;
  static const int _maxBelowFoldStage = 3;
  final ValueNotifier<int> _belowFoldStage = ValueNotifier<int>(
    _maxBelowFoldStage,
  );
  Animation<double>? _routeAnimation;
  late final AnimationController _episodesRevealController;
  late final Animation<double> _episodesReveal;
  final GlobalKey _extraTabsKey = GlobalKey();
  final _routeItemMerge = DetailsRouteItemMerge();
  final _episodeSearch = ValueNotifier<String>('');
  final _episodeBrowse = EpisodeBrowseState();
  int? _userRating;
  bool _loadingUserRating = false;
  Future<void>? _heroRatingLoad;
  bool _heroRatingDialogOpen = false;
  bool _cinematicOverviewOpen = false;
  bool _loadedUserRatingSignedIn = false;
  String? _loadedUserRatingAnimeId;
  late MultimediaItem _openingItem;

  static const String _removeLibraryAction = '__remove_from_library__';
  @override
  MultimediaItem get libraryItem => widget.item;

  bool get _libraryLookupLoading =>
      libraryReadState == DetailsLibraryReadState.loading;

  bool get _libraryLookupUnavailable =>
      libraryReadState == DetailsLibraryReadState.unavailable;

  // Empty and absent sections render alike but serialize differently. If the
  // hero stayed mounted, save the resolved lists rather than its old nulls.
  MultimediaItem _libraryItemForWrite(MultimediaItem visible) {
    if (!mounted) return visible;
    final state = ref.read(
      detailsControllerProvider(detailsControllerKey(widget.item)),
    );
    final latest = state.item;
    if (state.beforeEmptySections == null ||
        latest == null ||
        latest.url != visible.url ||
        latest.provider != visible.provider) {
      return visible;
    }
    return visible.copyWith(
      trailers: latest.trailers,
      recommendations: latest.recommendations,
    );
  }

  Future<void> _toggleFavorite(MultimediaItem item) async {
    if (!await _ensureSignedInForLibrary(context)) return;
    if (!mounted || _libraryLookupLoading) return;
    if (_libraryLookupUnavailable) {
      retryLibraryRead();
      return;
    }
    final current = libraryMembership;
    try {
      await editLibrary(
        (category: current.category, favorite: !current.favorite),
        () => ref
            .read(libraryProvider.notifier)
            .setFavorite(item, !current.favorite, membership: current),
        favorite: true,
      );
    } on WitanimePermanentRejectionException catch (error) {
      if (!mounted) return;
      ref
          .read(notificationServiceProvider)
          .showError(
            appText(
              context,
              english: error.statusCode == 401 || error.statusCode == 403
                  ? 'Sign in to WitAnime again.'
                  : 'Could not update your WitAnime list.',
              arabic: error.message,
            ),
          );
    }
  }

  /// Library and utility actions belong to the scrolling hero beneath the title.
  Widget _buildDesktopHeroActionRow(
    BuildContext context,
    MultimediaItem item, {
    required Color foregroundColor,
    Color? fallbackColor,
  }) {
    const menu = DetailsLibraryMenuPresentation.anime;
    final readableMembership = isAnimeWitcherAccountItem(item);
    final addToList = appText(
      context,
      english: 'Add to list',
      arabic: 'أضف لقائمة',
    );
    final loading = _libraryLookupLoading;
    final membership = libraryMembership;
    final category = membership.category;
    final pending =
        (item.provider == WitanimeProvider.id &&
            ref.read(witanimeLibraryServiceProvider).isItemPending(item.url)) ||
        (item.provider == Anime3rbProvider.id &&
            ref.read(anime3rbLibraryServiceProvider).isItemPending(item.url));
    return DetailsHeroActionRow(
      readablePrimaryLabels: readableMembership
          ? [
              addToList,
              for (final category in LibraryCategory.values)
                if (category != LibraryCategory.favorite)
                  menu.labelFor(context, category),
            ]
          : const [],
      children: [
        DetailsHeroLibraryMenu(
          readableLabel: readableMembership,
          label: category == null
              ? addToList
              : '${menu.labelFor(context, category)}${pending ? appText(context, english: ' · Pending', arabic: ' · معلّق') : ''}',
          icon: category == null
              ? Icons.bookmark_border_rounded
              : menu.iconFor(category),
          selectedList: category?.storageKey,
          menuItems: () => menu.items(
            context,
            LibraryCategory.assignmentValuesFor(item),
            current: category,
            removeValue: _removeLibraryAction,
          ),
          onPick: loading
              ? null
              : (value) => _handleLibraryMenuSelection(
                  _libraryItemForWrite(item),
                  value,
                ),
          foregroundColor: foregroundColor,
          fallbackColor: fallbackColor,
        ),
        DetailsHeroFavoriteButton(
          favorite: membership.favorite,
          foregroundColor: foregroundColor,
          fallbackColor: fallbackColor,
          onPressed: loading
              ? null
              : () => _toggleFavorite(_libraryItemForWrite(item)),
        ),
        if (animeWitcherAnimeCommentTarget(item) case final target?)
          DetailsHeroIconButton(
            icon: Icons.chat_bubble_outline_rounded,
            tooltip: appText(context, english: 'Comments', arabic: 'التعليقات'),
            foregroundColor: foregroundColor,
            fallbackColor: fallbackColor,
            onPressed: () => _openAnimeComments(context, target),
          )
        else if (Anime3rbCommentTarget.fromAnime(item) case final a3Target?)
          DetailsHeroIconButton(
            icon: Icons.chat_bubble_outline_rounded,
            tooltip: appText(context, english: 'Comments', arabic: 'التعليقات'),
            foregroundColor: foregroundColor,
            fallbackColor: fallbackColor,
            onPressed: () => _openAnime3rbComments(context, a3Target),
          ),
        if (isAnimeWitcherAccountItem(item) ||
            item.provider == Anime3rbProvider.id)
          DetailsHeroIconButton(
            icon: (_userRating ?? 0) > 0
                ? Icons.star_rounded
                : Icons.star_outline_rounded,
            tooltip: appText(context, english: 'Rate this', arabic: 'قيّم'),
            foregroundColor: (_userRating ?? 0) > 0
                ? AppTheme.animeWitcherAccent
                : foregroundColor,
            fallbackColor: fallbackColor,
            ratingCaption: _userRating == null ? null : '${_userRating!}/10',
            onPressed: () async => _rateAnimeFromHero(item),
          ),
        if (_firstTrailerUrl(item) != null)
          DetailsHeroIconButton(
            icon: Icons.movie_outlined,
            tooltip: appText(
              context,
              english: 'Watch trailer',
              arabic: 'العرض الدعائي',
            ),
            foregroundColor: foregroundColor,
            fallbackColor: fallbackColor,
            onPressed: () => _openTrailer(context, item),
          ),
      ],
    );
  }

  Widget? _buildTopReportAction(
    BuildContext context,
    MultimediaItem item, {
    required Color foregroundColor,
  }) {
    VoidCallback? onPressed;
    String? tooltip;
    if (item.provider == WitanimeProvider.id) {
      tooltip = appText(
        context,
        english: 'Report an issue',
        arabic: 'الإبلاغ عن مشكلة',
      );
      onPressed = () => showWitanimeReportDialog(
        context,
        ref,
        title: catalogDisplayTitle(context, item),
        targetUrl: item.url,
      );
    } else if (AnimeWitcherTitleReportTarget.fromItem(item)
        case final report?) {
      tooltip = appText(
        context,
        english: 'Report an issue',
        arabic: animeWitcherReportLabel,
      );
      onPressed = () => showAnimeWitcherReportDialog(
        context,
        ref,
        target: report,
        title: catalogDisplayTitle(context, item),
      );
    }
    if (onPressed == null || tooltip == null) return null;
    return buildDetailsTopReportButton(
      tooltip: tooltip,
      foregroundColor: foregroundColor,
      onPressed: onPressed,
    );
  }

  /// The trailer this anime leads with, if it has one.
  String? _firstTrailerUrl(MultimediaItem item) {
    final trailers = ref.watch(
      detailsControllerProvider(detailsControllerKey(widget.item))
          .select((state) {
            final list = state.trailers.asData?.value ?? item.trailers;
            return list == null || list.isEmpty ? null : list;
          }),
    );
    if (trailers == null) return null;
    for (final trailer in trailers) {
      final url = trailer.url.trim();
      if (url.isNotEmpty) return url;
    }
    return null;
  }

  Future<void> _openTrailer(BuildContext context, MultimediaItem item) async {
    final url = _firstTrailerUrl(item);
    if (url == null) return;
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _openAnime3rbComments(
    BuildContext context,
    Anime3rbCommentTarget target,
  ) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Anime3rbCommentsScreen(target: target),
      ),
    );
    if (!mounted || !appleUsesPersistentLiquidGlassHeader) return;
    setState(() {});
  }

  Future<void> _openAnimeComments(
    BuildContext context,
    AnimeWitcherCommentTarget target,
  ) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AnimeWitcherCommentsScreen(target: target),
      ),
    );
    if (!mounted || !appleUsesPersistentLiquidGlassHeader) return;
    setState(() {});
  }

  Future<void> _handleLibraryMenuSelection(
    MultimediaItem item,
    String value,
  ) async {
    if (!await _ensureSignedInForLibrary(context)) return;
    if (!mounted || _libraryLookupLoading) return;
    final notifier = ref.read(libraryProvider.notifier);
    final current = libraryMembership;
    if (value == _removeLibraryAction) {
      try {
        await editLibrary(
          (category: null, favorite: current.favorite),
          () => notifier.clearItemCategory(
            item.url,
            providerId: item.provider,
            previousCategory: current.category,
          ),
          favorite: false,
        );
      } on WitanimePermanentRejectionException catch (error) {
        if (!mounted) return;
        ref
            .read(notificationServiceProvider)
            .showError(
              appText(
                context,
                english: error.statusCode == 401 || error.statusCode == 403
                    ? 'Sign in to WitAnime again.'
                    : 'Could not update your WitAnime list.',
                arabic: error.message,
              ),
            );
      }
      return;
    }
    LibraryCategory? category;
    for (final candidate in LibraryCategory.assignmentValuesFor(item)) {
      if (candidate.storageKey == value) {
        category = candidate;
        break;
      }
    }
    if (category != null) {
      try {
        await editLibrary(
          (category: category, favorite: current.favorite),
          () => notifier.addItem(item, category: category, membership: current),
          favorite: false,
        );
      } on WitanimePermanentRejectionException catch (error) {
        if (!mounted) return;
        ref
            .read(notificationServiceProvider)
            .showError(
              appText(
                context,
                english: error.statusCode == 401 || error.statusCode == 403
                    ? 'Sign in to WitAnime again.'
                    : 'Could not update your WitAnime list.',
                arabic: error.message,
              ),
            );
      }
    }
  }

  Future<bool> _ensureSignedInForLibrary(BuildContext context) async {
    if (ref.read(animeWitcherAccountServiceProvider).isSignedIn ||
        (widget.item.provider == WitanimeProvider.id &&
            ref.read(witanimeAccountServiceProvider).isSignedIn) ||
        (widget.item.provider == Anime3rbProvider.id &&
            ref.read(anime3rbAccountServiceProvider).isSignedIn)) {
      return true;
    }

    ref
        .read(notificationServiceProvider)
        .showInfo(
          appText(
            context,
            english: 'Sign in to add titles to favorites and lists.',
            arabic: librarySignInRequiredMessage(),
          ),
          icon: Icons.lock_outline_rounded,
          duration: const Duration(seconds: 3),
        );
    if (!context.mounted) return false;
    await openAccountScreen(context);
    return ref.read(animeWitcherAccountServiceProvider).isSignedIn ||
        (widget.item.provider == WitanimeProvider.id &&
            ref.read(witanimeAccountServiceProvider).isSignedIn) ||
        (widget.item.provider == Anime3rbProvider.id &&
            ref.read(anime3rbAccountServiceProvider).isSignedIn);
  }

  Future<void> _showPosterViewer(BuildContext context, MultimediaItem item) =>
      showDetailsArtworkViewer(context, item);

  Episode? _resumeEpisodeFrom(List<Episode> episodes) {
    return matchResumeEpisode(
      episodes,
      resumeEpisodeUrl: widget.resumeEpisodeUrl,
      resumeEpisodeNumber: widget.resumeEpisodeNumber,
      resumeSeason: widget.resumeSeason,
    );
  }

  @override
  void initState() {
    super.initState();
    _openingItem = _openingDetailsItem(widget.item);
    scheduleLibraryRead(
      startPageRead: (item) => ref
          .read(detailsControllerProvider(detailsControllerKey(item)).notifier)
          .prepareAnimePageRead(item),
    );
    _episodesRevealController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
      reverseDuration: const Duration(milliseconds: 190),
    );
    _episodesReveal = CurvedAnimation(
      parent: _episodesRevealController,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final controller = ref.read(
        detailsControllerProvider(detailsControllerKey(widget.item)).notifier,
      );
      await controller.loadDetails(_openingItem, autoPlay: widget.autoPlay);
      final target = widget.resumeEpisodeUrl;
      if (!mounted || widget.autoPlay || target == null) return;
      setState(() {
        _episodesExpanded = true;
        _episodesVisible = true;
        _legacyEpisodesExpanded = true;
        _cinematicEpisodesExpanded = true;
      });
      unawaited(_episodesRevealController.forward());
      await controller.loadLinkedEpisode(target);
    });
  }

  /// Only read memory here; a card tap is never gated on metadata I/O.
  MultimediaItem _openingDetailsItem(MultimediaItem item) {
    if (item.provider == 'Local' || item.provider == 'Remote') return item;
    try {
      final provider = ref.read(itemSourceProvider(item.provider));
      if (provider is AnimeWitcherNativeProvider) {
        return provider.cachedDetailsSeed(item) ?? item;
      }
    } catch (_) {
      // Even when source resolution fails, existing card metadata remains
      // usable and the normal details request owns the inline retry.
    }
    return item;
  }

  @override
  void didUpdateWidget(covariant DetailsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.url != widget.item.url ||
        oldWidget.item.provider != widget.item.provider ||
        oldWidget.item.contentType != widget.item.contentType) {
      _openingItem = _openingDetailsItem(widget.item);
      _episodeSearch.value = '';
      _episodeBrowse.reset();
      _episodesLayoutRevision++;
      _cinematicEpisodeLoadRequested = false;
      if (_episodesLayoutMode != true) {
        _legacyEpisodesExpanded = _episodesExpanded;
      } else {
        _legacyEpisodesExpanded = false;
      }
      _episodesLayoutMode = null;
      _cinematicEpisodesExpanded = true;
      scheduleLibraryRead();
    }
  }

  AnimeWitcherAccountService? _accountServiceOrNull() {
    try {
      return ref.read(animeWitcherAccountServiceProvider);
    } catch (_) {
      return null;
    }
  }

  Future<void> _loadUserRatingFor(MultimediaItem item) {
    return _heroRatingLoad ??= _readUserRatingFor(item).whenComplete(() {
      _heroRatingLoad = null;
    });
  }

  // The hero draws the score, not the request or its bookkeeping. A signed-out
  // visit should not rebuild the whole page just to record an empty result.
  void _clearUserRating(String animeId, {required bool signedIn}) {
    if (!mounted) return;
    _loadedUserRatingAnimeId = animeId;
    _loadedUserRatingSignedIn = signedIn;
    _loadingUserRating = false;
    if (_userRating != null) setState(() => _userRating = null);
  }

  Future<void> _readUserRatingFor(MultimediaItem item) async {
    if (item.provider == Anime3rbProvider.id) {
      final a3Account = ref.read(anime3rbAccountServiceProvider);
      if (!a3Account.isSignedIn) {
        _clearUserRating(item.url, signedIn: false);
        return;
      }
      if (_loadingUserRating ||
          (_loadedUserRatingAnimeId == item.url && _loadedUserRatingSignedIn)) {
        return;
      }
      _loadingUserRating = true;
      try {
        final rating = await ref
            .read(anime3rbLibraryServiceProvider)
            .loadUserRating(item);
        if (!mounted) return;
        setState(() {
          _userRating = rating;
          _loadedUserRatingAnimeId = item.url;
          _loadedUserRatingSignedIn = true;
          _loadingUserRating = false;
        });
      } catch (_) {
        if (!mounted) return;
        setState(() {
          _loadedUserRatingAnimeId = item.url;
          _loadedUserRatingSignedIn = true;
          _loadingUserRating = false;
        });
      }
      return;
    }

    final service = _accountServiceOrNull();
    final animeId = animeWitcherAnimeIdFromItem(item);
    if (service == null || animeId.isEmpty || !service.isSignedIn) {
      _clearUserRating(animeId, signedIn: service?.isSignedIn ?? false);
      return;
    }
    if (_loadingUserRating ||
        (_loadedUserRatingAnimeId == animeId &&
            _loadedUserRatingSignedIn == service.isSignedIn)) {
      return;
    }

    _loadingUserRating = true;
    try {
      final rating = await service.loadAnimeUserRating(animeId);
      if (!mounted) return;
      setState(() {
        _userRating = rating;
        _loadedUserRatingAnimeId = animeId;
        _loadedUserRatingSignedIn = true;
        _loadingUserRating = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadedUserRatingAnimeId = animeId;
        _loadedUserRatingSignedIn = service.isSignedIn;
        _loadingUserRating = false;
      });
    }
  }

  void _ensureUserRatingLoaded(MultimediaItem item) {
    final isAnime3rb = item.provider == Anime3rbProvider.id;
    final animeId = isAnime3rb ? item.url : animeWitcherAnimeIdFromItem(item);
    final signedIn = isAnime3rb
        ? ref.read(anime3rbAccountServiceProvider).isSignedIn
        : (_accountServiceOrNull()?.isSignedIn ?? false);
    if (_loadingUserRating ||
        (_loadedUserRatingAnimeId == animeId &&
            _loadedUserRatingSignedIn == signedIn)) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadUserRatingFor(item);
    });
  }

  Future<void> _rateAnimeFromHero(MultimediaItem item) async {
    if (_heroRatingDialogOpen || ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    _heroRatingDialogOpen = true;
    final origin = widget.item;
    bool ownsOrigin() =>
        mounted &&
        widget.item.url == origin.url &&
        widget.item.provider == origin.provider &&
        widget.item.contentType == origin.contentType;

    try {
      final isAnime3rb = item.provider == Anime3rbProvider.id;
      final animeId = isAnime3rb ? item.url : animeWitcherAnimeIdFromItem(item);
      if (_loadedUserRatingAnimeId != animeId || !_loadedUserRatingSignedIn) {
        // Join the read started while painting the page. A duplicate request
        // or a default zero here would hide the saved rating's clear action.
        await _loadUserRatingFor(item);
      }
      if (!ownsOrigin() || ModalRoute.of(context)?.isCurrent == false) return;
      final outcome = await openAnimeRatingDialog(
        context,
        ref,
        ratings: AnimeDetailsRatings.fromItem(item),
        item: item,
        initialRating: _loadedUserRatingAnimeId == animeId
            ? _userRating ?? 0
            : 0,
      );
      if (!ownsOrigin() || !outcome.changed) return;
      setState(() {
        _userRating = outcome.rating;
        _loadedUserRatingAnimeId = animeId;
        _loadedUserRatingSignedIn = isAnime3rb
            ? ref.read(anime3rbAccountServiceProvider).isSignedIn
            : (_accountServiceOrNull()?.isSignedIn ?? false);
      });
    } finally {
      _heroRatingDialogOpen = false;
    }
  }

  Future<void> _refreshDetails() {
    return ref
        .read(detailsControllerProvider(widget.item.url).notifier)
        .refreshDetails();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncRouteAnimation();
  }

  void _syncRouteAnimation() {
    final route = ModalRoute.of(context);
    final isFlight = CardFlight.isFlightRoute(route);
    final animation = isFlight ? route?.animation : null;
    final reduced =
        MediaQuery.disableAnimationsOf(context) ||
        (route != null && route.transitionDuration == Duration.zero);
    final enteringOffstage =
        isFlight && route != null && route.offstage && !reduced;
    final enteringActive =
        isFlight &&
        !reduced &&
        animation != null &&
        !animation.isCompleted &&
        (animation.status == AnimationStatus.dismissed ||
            animation.status == AnimationStatus.forward);

    if (!identical(animation, _routeAnimation)) {
      _routeAnimation
        ?..removeStatusListener(_onRouteAnimationStatus)
        ..removeListener(_onRouteAnimationTick);
      _routeAnimation = animation;
      animation
        ?..addStatusListener(_onRouteAnimationStatus)
        ..addListener(_onRouteAnimationTick);
    }

    if (enteringOffstage || enteringActive) {
      if (_belowFoldStage.value == _maxBelowFoldStage) {
        _belowFoldStage.value = 0;
      }
      return;
    }

    if (_belowFoldStage.value < _maxBelowFoldStage) {
      _belowFoldStage.value = _maxBelowFoldStage;
    }
    _queueCinematicEpisodeLoad();
  }

  void _onRouteAnimationTick() {
    final animation = _routeAnimation;
    if (!mounted ||
        animation == null ||
        animation.status != AnimationStatus.forward) {
      return;
    }
    final progress = animation.value;
    // Stage below-the-fold sections across separate quiet tail frames once
    // peak-velocity expansion is over, so frame 0 stays lean and all sections
    // are ready by completion without a single post-animation spike.
    if (progress >= 0.95 && _belowFoldStage.value < 2) {
      _belowFoldStage.value = 2;
    } else if (progress >= 0.85 && _belowFoldStage.value < 1) {
      _belowFoldStage.value = 1;
    }
  }

  void _onRouteAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed &&
        _belowFoldStage.value < _maxBelowFoldStage) {
      _belowFoldStage.value = _maxBelowFoldStage;
    }
    if (status == AnimationStatus.completed) _queueCinematicEpisodeLoad();
  }

  void _revealBelowFoldImmediately() {
    if (_belowFoldStage.value < _maxBelowFoldStage) {
      _belowFoldStage.value = _maxBelowFoldStage;
    }
    _queueCinematicEpisodeLoad();
  }

  @override
  void dispose() {
    _routeAnimation
      ?..removeStatusListener(_onRouteAnimationStatus)
      ..removeListener(_onRouteAnimationTick);
    _belowFoldStage.dispose();
    applePersistentGlassHeaderController.hide(this);
    _episodesRevealController.dispose();
    _episodeSearch.dispose();
    _episodeBrowse.dispose();
    super.dispose();
  }

  void _syncPersistentGlassHeader({
    required BuildContext context,
    required Color foregroundColor,
    required Color fallbackColor,
  }) {
    if (!appleUsesPersistentLiquidGlassHeader) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
      applePersistentGlassHeaderController.show(
        ApplePersistentGlassHeaderConfig(
          owner: this,
          route: ModalRoute.of(context),
          onBack: () => Navigator.of(context).maybePop(),
          backForegroundColor: foregroundColor,
          backFallbackColor: fallbackColor,
          trailingButtons: const <AppleLiquidGlassToolbarButton>[],
          instantRouteBoundary: true,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(detailsControllerProvider(detailsControllerKey(widget.item)), (
      prev,
      next,
    ) {
      if (!widget.autoPlay || _didTriggerAutoPlay) return;
      final prevState = prev ?? const DetailsState();
      final nextState = next;
      final wasReady =
          prevState.episodes.hasValue &&
          (prevState.episodes.value?.isNotEmpty ?? false);
      final isReady =
          nextState.episodes.hasValue &&
          (nextState.episodes.value?.isNotEmpty ?? false);

      if (wasReady || !isReady) {
        return;
      }

      final item = nextState.item ?? nextState.details.value ?? widget.item;
      final episodes = nextState.episodes.value ?? const <Episode>[];
      final resumeEpisode = _resumeEpisodeFrom(episodes);
      final resumeUrl = widget.resumeEpisodeUrl?.trim();
      final fallbackResumeUrl =
          resumeEpisode == null && resumeUrl != null && resumeUrl.isNotEmpty
          ? resumeUrl
          : null;
      _didTriggerAutoPlay = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) return;
        ref
            .read(
              detailsControllerProvider(detailsControllerKey(widget.item))
                  .notifier,
            )
            .handlePlayPress(
              context,
              item,
              specificEpisode: resumeEpisode,
              overrideUrl: fallbackResumeUrl,
            );
      });
    });
    // The cloud-backed details page must not initialize or read the shelf.
    // Local-only items still react to changes from the local library.
    if (libraryReadState == DetailsLibraryReadState.local) {
      ref.watch(libraryProvider);
    }
    listenToLibraryAccount();
    final isLarge = context.isTabletOrLarger;

    final provider = detailsControllerProvider(
      detailsControllerKey(widget.item),
    );
    ref.watch(
      provider.select((s) => _DetailsPageItem(s, fallback: _openingItem)),
    );
    // Only the notification is filtered. A rebuild from the theme, account,
    // or any new metadata must still read the canonical item.
    final pageItem = ref.read(provider);
    final detailsAsync = pageItem.details;
    final refreshFailed = ref.watch(
      provider.select((state) => state.detailsRefreshFailed),
    );
    final details = detailsAsync.value;
    final currentItem = pageItem.item;
    final cinematic =
        supportsCinematicAnimeArtwork(currentItem ?? details ?? _openingItem) &&
        ref.watch(
          generalSettingsProvider.select((s) => s.cinematicAnimeDetails),
        );
    _syncEpisodesLayout(cinematic);
    final episodesAsync = (_episodesVisible || isLarge)
        ? ref.watch(provider.select((s) => s.episodes))
        : pageItem.episodes;
    // Movies and one-episode anime share the exact same mobile layout, so
    // iPhone/iPad-small pages must not rebuild just because isMovie resolves.
    // Desktop still uses the flag for hero-specific playback presentation.
    final isMovie = isLarge
        ? (pageItem.item == null
              ? _openingItem.contentType == MultimediaContentType.movie
              : ref.watch(provider.select((s) => s.isMovie)))
        : false;
    final item = _routeItemMerge.resolve(
      fallback: _openingItem,
      incoming: currentItem ?? details ?? _openingItem,
      episodes: episodesAsync.asData?.value,
    );
    _ensureUserRatingLoaded(item);

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final textColor = theme.colorScheme.onSurface;
    _syncPersistentGlassHeader(
      context: context,
      foregroundColor: cinematic ? Colors.white : textColor,
      fallbackColor: cinematic || (isLarge && isDark)
          ? Colors.black45
          : theme.colorScheme.surfaceContainerHigh,
    );

    if (cinematic) {
      final catalogDeferred = _episodesVisible &&
          ref.watch(provider.select((state) => state.episodeCatalogDeferred));
      final cinematicEpisodes = catalogDeferred
          ? const AsyncLoading<List<Episode>>()
          : episodesAsync;
      return _buildSelectionScaffold(
        appBar: buildDesktopArtworkBackBar(context, overDarkArtwork: true),
        body: CinematicAnimeDetailsHero(
          key: const ValueKey('cinematic-anime-details-hero'),
          item: item,
          baseItem: widget.item,
          compact: !isLarge,
          detailsLoading: detailsAsync.isLoading,
          provisional: !detailsAsync.hasValue,
          onRefresh: _refreshDetails,
          reportAction: _buildTopReportAction(
            context,
            item,
            foregroundColor: Colors.white,
          ),
          actions: RepaintBoundary(
            child: _buildDesktopHeroActionRow(
              context,
              item,
              foregroundColor: textColor,
              fallbackColor: isDark ? Colors.black45 : Colors.white54,
            ),
          ),
          synopsis: DetailsHeroSynopsis(
            original: item.description,
            resolved: detailsAsync.asData?.value,
            mode: DetailsHeroSynopsisMode.excerpt,
            isLoading: detailsAsync.isLoading,
            onMore: () => _openCinematicOverview(context, item),
          ),
          nextAiring: NextAiringChip.forSchedule(item.nextAiring),
          slivers: [
            if (shouldShowAdultContentWarning(item))
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.only(bottom: 16),
                  child: AdultContentWarningBanner(),
                ),
              ),
            if (refreshFailed)
              SliverToBoxAdapter(child: _buildRefreshFailureNotice(context)),
            if (isLarge)
              SliverToBoxAdapter(
                child: _buildDesktopEpisodesContent(
                  context,
                  item,
                  cinematicEpisodes,
                ),
              )
            else
              ..._buildPhoneEpisodeSlivers(context, item, cinematicEpisodes),
            if (detailsAsync.hasError)
              SliverToBoxAdapter(child: _buildDetailsErrorPanel(context)),
          ],
        ),
      );
    }

    return _buildSelectionScaffold(
      appBar: buildDesktopArtworkBackBar(context),
      body: DetailsDesktopHero(
        compact: !isLarge,
        showPoster:
            !isLarge ||
            (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows),
        displayItem: item,
        baseItem: widget.item,
        details: item,
        detailsState: detailsAsync,
        deferBackdrop: true,
        isMovie: isMovie,
        itemUrl: detailsControllerKey(widget.item),
        onRefresh: _refreshDetails,
        onPosterTap: () => _showPosterViewer(context, item),
        topTrailingAction: _buildTopReportAction(
          context,
          item,
          foregroundColor: textColor,
        ),
        heroActions: _buildDesktopHeroActionRow(
          context,
          item,
          foregroundColor: textColor,
          fallbackColor: isDark ? Colors.black45 : Colors.white54,
        ),
        story: _buildHeroStory(
          context,
          item,
          detailsAsync.asData?.value,
          loading: detailsAsync.isLoading,
          unavailable: detailsAsync.hasError,
        ),
        nextAiring: NextAiringChip.forSchedule(item.nextAiring),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (shouldShowAdultContentWarning(item)) ...[
              const AdultContentWarningBanner(),
              isLarge ? const SizedBox(height: 20) : const SizedBox(height: 16),
            ],
            if (refreshFailed)
              _buildRefreshFailureNotice(context),
            if (isLarge)
              ..._buildDesktopDetailsContent(
                context,
                item,
                detailsAsync,
                episodesAsync,
              ),
          ],
        ),
        slivers: isLarge
            ? null
            : _buildPhoneDetailsSlivers(
                context,
                item,
                detailsAsync,
                episodesAsync,
              ),
      ),
    );
  }

  Widget _buildRefreshFailureNotice(BuildContext context) => Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  children: [
                    Text(
                      appText(
                        context,
                        english: 'Could not refresh. Showing saved details.',
                        arabic: 'تعذر تحديث البيانات. تُعرض التفاصيل المحفوظة.',
                      ),
                    ),
                    TextButton(
                      onPressed: () => unawaited(_refreshDetails()),
                      child: Text(appText(context, english: 'Retry', arabic: 'إعادة المحاولة')),
                    ),
                  ],
                ),
              );

  /// Each layout remembers the user's explicit expansion choice. Cinematic
  /// starts open, while returning to the traditional layout preserves its old
  /// collapsed default (or the user's previous explicit action there).
  void _syncEpisodesLayout(bool cinematic) {
    final previous = _episodesLayoutMode;
    if (previous == cinematic) return;
    if (previous == true) {
      _cinematicEpisodesExpanded = _episodesExpanded;
    } else if (previous == false) {
      _legacyEpisodesExpanded = _episodesExpanded;
    }
    final revision = ++_episodesLayoutRevision;
    _episodesLayoutMode = cinematic;
    final expanded = cinematic
        ? _cinematicEpisodesExpanded
        : _legacyEpisodesExpanded;
    _episodesExpanded = expanded;
    _episodesVisible = expanded;
    // This updates the descendant reveal before it is built. Switching
    // layouts must not briefly render a collapsed/transparent episode list.
    final reveal = expanded ? 1.0 : 0.0;
    if (_episodesRevealController.value != reveal ||
        _episodesRevealController.isAnimating) {
      // Only descendants subscribe to this transition. The active build is
      // their ancestor and the destination subtree gets the correct initial
      // opacity; no unrelated controller/provider state is changed here.
      _episodesRevealController.value = reveal;
    }
    if (cinematic && expanded) {
      _queueCinematicEpisodeLoad();
    } else if (previous != null && !expanded) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            revision != _episodesLayoutRevision ||
            _episodesExpanded) {
          return;
        }
        final provider = detailsControllerProvider(
          detailsControllerKey(widget.item),
        );
        if (ref.read(provider).selectedEpisodeKeys.isNotEmpty) {
          ref.read(provider.notifier).clearEpisodeSelection();
        }
      });
    }
  }

  /// Preserve the light CardFlight opening frames; their destination can
  /// paint an expanded section immediately but only starts the optional
  /// catalogue fetch once the route has reached its settled stage.
  void _queueCinematicEpisodeLoad() {
    if (_episodesLayoutMode != true ||
        !_episodesExpanded ||
        _cinematicEpisodeLoadQueued ||
        _cinematicEpisodeLoadRequested ||
        _belowFoldStage.value < _maxBelowFoldStage) {
      return;
    }
    _cinematicEpisodeLoadQueued = true;
    final revision = _episodesLayoutRevision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _cinematicEpisodeLoadQueued = false;
      if (!mounted) return;
      if (revision != _episodesLayoutRevision) {
        _queueCinematicEpisodeLoad();
        return;
      }
      if (_episodesLayoutMode != true || !_episodesExpanded) return;
      _cinematicEpisodeLoadRequested = true;
      unawaited(
        ref
            .read(
              detailsControllerProvider(detailsControllerKey(widget.item))
                  .notifier,
            )
            .loadEpisodesOnDemand(),
      );
    });
  }

  Future<void> _openCinematicOverview(
    BuildContext context,
    MultimediaItem item,
  ) async {
    if (_cinematicOverviewOpen || ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    _cinematicOverviewOpen = true;
    try {
      await showAnimeOverviewSheet(
        context: context,
        item: item,
        entryItem: widget.item,
        onGenreTap: _openGenreResults,
        extraTabsBuilder: (sheetContext, currentItem) => mounted
            ? _buildDetailsExtraTabs(
                currentItem,
                overview: true,
                navigationContext: sheetContext,
              )
            : const SizedBox.shrink(),
      );
    } finally {
      _cinematicOverviewOpen = false;
      if (mounted && appleUsesPersistentLiquidGlassHeader) setState(() {});
    }
  }

  /// Keep phone sections lazy and mount them in the existing flight stages.
  List<Widget> _buildPhoneDetailsSlivers(
    BuildContext context,
    MultimediaItem item,
    AsyncValue<MultimediaItem?> detailsAsync,
    AsyncValue<List<Episode>> episodesAsync,
  ) {
    return <Widget>[
      ..._buildPhoneEpisodeSlivers(context, item, episodesAsync),
      if (detailsAsync.hasError)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 32, bottom: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AnimeInformationSection(item: item),
                _buildDetailsErrorPanel(context),
              ],
            ),
          ),
        )
      else ...[
        _SliverStageGate(
          stage: _belowFoldStage,
          minStage: 1,
          placeholderHeight: 640,
          builder: (_) => SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: 32),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AnimeInformationSection(
                    item: item,
                    isLoading: detailsAsync.isLoading,
                  ),
                  if (!detailsAsync.isLoading) DetailsAnimeNews(item: item),
                ],
              ),
            ),
          ),
        ),
        if (!detailsAsync.isLoading)
          _SliverStageGate(
            stage: _belowFoldStage,
            minStage: 2,
            builder: (_) => SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(top: 24, bottom: 24),
                child: _buildDetailsExtraTabs(item),
              ),
            ),
          ),
        if (!detailsAsync.isLoading)
          _SliverStageGate(
            stage: _belowFoldStage,
            minStage: 3,
            builder: (_) => DetailsCommentsPreview(item: item, sliver: true),
          ),
      ],
    ];
  }

  void _toggleEpisodes() {
    final controller = ref.read(
      detailsControllerProvider(detailsControllerKey(widget.item)).notifier,
    );
    if (!_episodesExpanded) {
      setState(() {
        _episodesExpanded = true;
        _episodesVisible = true;
      });
      if (_episodesLayoutMode == true) _cinematicEpisodeLoadRequested = true;
      unawaited(controller.loadEpisodesOnDemand());
      unawaited(_episodesRevealController.forward());
      return;
    }

    // Selection controls belong to the episode section and disappear with it.
    controller.clearEpisodeSelection();
    setState(() => _episodesExpanded = false);
    unawaited(
      _episodesRevealController.reverse().then((_) {
        if (!mounted || _episodesExpanded) return;
        setState(() => _episodesVisible = false);
      }),
    );
  }

  Widget _episodeReveal(Widget child) {
    return FadeTransition(
      key: const ValueKey<String>('details-episodes-reveal'),
      opacity: _episodesReveal,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, -0.045),
          end: Offset.zero,
        ).animate(_episodesReveal),
        child: child,
      ),
    );
  }

  Widget _episodesSectionHeader(BuildContext context) {
    final theme = Theme.of(context);
    return buildDetailsExpandableSectionHeader(
      toggleKey: const ValueKey<String>('details-episodes-toggle'),
      title: AppLocalizations.of(context)!.episodes,
      titleStyle: theme.textTheme.headlineSmall?.copyWith(
        fontWeight: FontWeight.bold,
      ),
      expanded: _episodesExpanded,
      onTap: _toggleEpisodes,
    );
  }

  /// The legacy episode catalog stays collapsed and unfetched until requested.
  List<Widget> _buildPhoneEpisodeSlivers(
    BuildContext context,
    MultimediaItem item,
    AsyncValue<List<Episode>> episodesState,
  ) {
    final header = SliverToBoxAdapter(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _episodesSectionHeader(context),
          const SizedBox(height: 8),
        ],
      ),
    );
    if (!_episodesVisible) return <Widget>[header];

    final ready =
        episodesState.hasValue && (episodesState.value?.isNotEmpty ?? false);
    final itemUrl = detailsControllerKey(widget.item);
    return <Widget>[
      header,
      SliverDetailsEpisodeList(
        parentItem: item,
        itemUrl: itemUrl,
        isMovie: false,
        browseState: _episodeBrowse,
        search: _episodeSearch,
        showRangeMenu: false,
        seasonSelector: ready
            ? _episodeReveal(
                DetailsSeasonListWrapper(itemUrl: itemUrl, bottomInset: 12),
              )
            : null,
        bodyPlaceholder: ready
            ? null
            : episodesState.isLoading
            ? SliverSemantics(
                container: true,
                liveRegion: true,
                excludeSemantics: true,
                label: AppLocalizations.of(context)!.loading,
                sliver: SliverFadeTransition(
                  opacity: _episodesReveal,
                  sliver: SliverEpisodeCardGrid(
                    key: const ValueKey('details-episode-loading-rows'),
                    itemCount: _episodeLoadingRowCount,
                    itemBuilder: (_, index) => EpisodeLoadingRow(index: index),
                  ),
                ),
              )
            : SliverToBoxAdapter(
                child: _episodeReveal(
                  ConstrainedBox(
                    // Preserve the empty-state space but allow the retry panel
                    // to grow with wrapping and the user's text scale.
                    constraints: const BoxConstraints(minHeight: 200),
                    child: Center(
                      child: _episodeLoadStatus(context, episodesState),
                    ),
                  ),
                ),
              ),
        transition: _episodesReveal,
        transitionOffset: const Offset(0, -0.045),
      ),
    ];
  }

  Widget _buildSelectionScaffold({
    required PreferredSizeWidget? appBar,
    required Widget body,
  }) {
    final details = detailsControllerProvider(
      detailsControllerKey(widget.item),
    );
    final interactiveBody = NotificationListener<ScrollStartNotification>(
      onNotification: (_) {
        _revealBelowFoldImmediately();
        return false;
      },
      child: body,
    );
    final scaffold = Consumer(
      child: interactiveBody,
      builder: (context, ref, body) {
        final count = ref.watch(
          details.select((state) => state.selectedEpisodeKeys.length),
        );
        // Episode selection updates the dock, without reconstructing the
        // details page or its above/below-viewport sections on each tap.
        return Scaffold(
          extendBodyBehindAppBar: true,
          appBar: appBar,
          bottomNavigationBar: count == 0
              ? null
              : _buildEpisodeSelectionBar(context, count),
          body: body,
        );
      },
    );
    // Keep route focus changes outside the hero's LayoutBuilder scopes.
    // This node is never a target; descendants still use the route's scope.
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      includeSemantics: false,
      child: scaffold,
    );
  }

  Widget _buildEpisodeSelectionBar(BuildContext context, int selectedCount) {
    final controller = ref.read(
      detailsControllerProvider(detailsControllerKey(widget.item)).notifier,
    );

    Future<void> downloadSelected() async {
      final provider = detailsControllerProvider(
        detailsControllerKey(widget.item),
      );
      final state = ref.read(provider);
      final episodes = ref.read(provider.notifier).selectedEpisodes();
      if (episodes.isEmpty) return;
      final item = state.item ?? widget.item;
      await ref
          .read(downloadLauncherProvider)
          .launchBatch(context, item, episodes);
    }

    return EpisodeSelectionDock(
      selectedCount: selectedCount,
      onClear: controller.clearEpisodeSelection,
      onDownload: downloadSelected,
      onSetWatched: (watched) =>
          controller.setSelectedEpisodesWatched(widget.item.url, watched),
      onSelectAll: controller.selectAllEpisodes,
    );
  }

  // ─────────────────────────────────────────────────────────────────
  //  DESKTOP / TV  — Immersive hero layout
  // ─────────────────────────────────────────────────────────────────

  MultimediaItem _inheritProvider(MultimediaItem parent, MultimediaItem child) {
    final childProvider = child.provider?.trim();
    if (childProvider != null && childProvider.isNotEmpty) {
      return child;
    }

    final parentProvider = parent.provider?.trim();
    if (parentProvider == null || parentProvider.isEmpty) {
      return child;
    }

    return child.copyWith(provider: parentProvider);
  }

  List<MultimediaItem> _uniqueMediaItems(
    List<MultimediaItem>? items,
    _ExtraMediaSeen seen,
  ) {
    if (items == null || items.isEmpty) return const <MultimediaItem>[];
    return items.where(seen.add).toList(growable: false);
  }

  void _openExtraAnime(
    MultimediaItem parent,
    MultimediaItem child, {
    BuildContext? navigationContext,
  }) {
    final target = _inheritProvider(parent, child);
    target.openDetails(navigationContext ?? context);
  }

  void _openCharacter(Actor actor, {BuildContext? navigationContext}) {
    final id = actor.id?.trim() ?? '';
    if (id.isEmpty) return;
    Navigator.of(navigationContext ?? context).push(
      CardFlight.route<void>(
        builder: (_) => CharacterDetailsScreen(
          characterId: id,
          initialName: actor.name,
          initialImageUrl: actor.image,
        ),
      ),
    );
  }

  void _openAnimeCharacters(
    MultimediaItem item, {
    String? characterType,
    BuildContext? navigationContext,
  }) {
    final animeId = animeWitcherAnimeCommentTarget(item)?.animeId;
    if (animeId == null || animeId.isEmpty) return;
    final origin = navigationContext ?? context;
    Navigator.of(origin).push(
      MaterialPageRoute<void>(
        builder: (_) => AnimeCharactersScreen(
          animeId: animeId,
          animeTitle: catalogDisplayTitle(origin, item),
          characterType: characterType,
        ),
      ),
    );
  }

  void _onExtraTabBecameVisible(int index) {
    final controller = ref.read(
      detailsControllerProvider(detailsControllerKey(widget.item)).notifier,
    );
    switch (index) {
      case detailsExtraCharactersTabIndex:
        controller.loadCastIfNeeded();
      case detailsExtraRelatedTabIndex:
        controller.loadRelatedIfNeeded();
      default:
        controller.loadRecommendationsIfNeeded();
    }
  }

  ({
    List<MultimediaItem>? sourceRelated,
    FranchiseWorkId? currentWork,
    bool sourceRelatedHasMore,
    ExtraTabGridPreview relatedPreview,
    AsyncValue<List<MultimediaItem>> sourceSimilar,
    List<MultimediaItem> related,
    AsyncValue<List<MultimediaItem>> similar,
  })?
  _extraMediaSnapshot;

  Widget _buildDetailsExtraTabs(
    MultimediaItem item, {
    bool overview = false,
    BuildContext? navigationContext,
  }) {
    final provider = detailsControllerProvider(
      detailsControllerKey(widget.item),
    );
    // These deferred sections do not change the hero, episodes or synopsis.
    // Subscribe beside the tabs so their progress doesn't rebuild the route.
    return Consumer(
      builder: (context, tabsRef, _) {
        final sections = tabsRef.watch(
          provider.select(
            (state) => (
              cast: state.cast,
              related: state.related,
              similar: state.recommendations,
              relatedHasMore: state.relatedHasMore,
              similarHasMore: state.similarHasMore,
            ),
          ),
        );
        return _buildExtraTabsContent(
          context,
          item,
          sections.cast,
          sections.related,
          sections.similar,
          relatedHasMore: sections.relatedHasMore,
          similarHasMore: sections.similarHasMore,
          controller: tabsRef.read(provider.notifier),
          overview: overview,
          navigationContext: navigationContext,
        );
      },
    );
  }

  Widget _buildExtraTabsContent(
    BuildContext context,
    MultimediaItem item,
    AsyncValue<List<Actor>> castState,
    AsyncValue<List<MultimediaItem>> relatedState,
    AsyncValue<List<MultimediaItem>> recommendationsState, {
    required bool relatedHasMore,
    required bool similarHasMore,
    required DetailsController controller,
    required bool overview,
    BuildContext? navigationContext,
  }) {
    // Related wins on an identity present in both tabs. Seed the set while
    // building that tab, then deduplicate Similar against it in one pass.
    final sourceRelated = relatedState.asData?.value ?? item.related;
    final currentWork = franchiseWorkId(item);
    var snapshot = _extraMediaSnapshot;
    if (snapshot == null ||
        !identical(sourceRelated, snapshot.sourceRelated) ||
        currentWork != snapshot.currentWork ||
        relatedHasMore != snapshot.sourceRelatedHasMore ||
        !identical(recommendationsState, snapshot.sourceSimilar)) {
      final related = sourceRelated == null || sourceRelated.isEmpty
          ? const <MultimediaItem>[]
          : orderFranchiseWorks([
              ...sourceRelated,
              if (currentWork != null &&
                  !sourceRelated.any(
                    (work) =>
                        franchiseWorkId(
                          work,
                          fallbackProvider: item.provider,
                        ) ==
                        currentWork,
                  ))
                item,
            ], fallbackProvider: item.provider);
      final seen = _ExtraMediaSeen();
      // Preserve Similar's existing exclusion even for old, non-navigable
      // legacy tokens that cannot be shown in the franchise grid.
      for (final work in sourceRelated ?? const <MultimediaItem>[]) {
        seen.add(work);
      }
      snapshot = (
        sourceRelated: sourceRelated,
        currentWork: currentWork,
        sourceRelatedHasMore: relatedHasMore,
        relatedPreview: franchiseGridPreview(
          related,
          item,
          hasMore: relatedHasMore,
        ),
        sourceSimilar: recommendationsState,
        related: related,
        similar: recommendationsState.whenData(
          (value) => _uniqueMediaItems(value, seen),
        ),
      );
      _extraMediaSnapshot = snapshot;
    }
    final related = snapshot.related;
    final similarState = snapshot.similar;
    return DetailsExtraTabs(
      key: overview ? null : _extraTabsKey,
      similar: similarState,
      related: relatedState.hasValue
          ? AsyncData<List<MultimediaItem>>(related)
          : relatedState,
      relatedHasMore: relatedHasMore,
      currentWork: item,
      relatedPreview: snapshot.relatedPreview,
      similarHasMore: similarHasMore,
      cast: castState,
      contentPadding: EdgeInsets.zero,
      initialIndex: overview
          ? detailsExtraRelatedTabIndex
          : detailsExtraSimilarTabIndex,
      compactEmpty: overview,
      onTabBecameVisible: _onExtraTabBecameVisible,
      onAnimeTap: (child) => _openExtraAnime(
        item,
        child,
        navigationContext: navigationContext,
      ),
      onCharacterTap: (actor) => _openCharacter(
        actor,
        navigationContext: navigationContext,
      ),
      onShowMoreSimilar: () {
        Navigator.of(navigationContext ?? context).push(
          MaterialPageRoute<void>(
            builder: (_) => SimilarAnimeScreen(source: item),
          ),
        );
      },
      onShowMoreRelated: () {
        Navigator.of(navigationContext ?? context).push(
          MaterialPageRoute<void>(
            builder: (_) => FranchiseWorksScreen(current: item, works: related),
          ),
        );
      },
      onShowMoreCharacters: (role) {
        _openAnimeCharacters(
          item,
          characterType: role,
          navigationContext: navigationContext,
        );
      },
      onRetrySimilar: controller.loadRecommendationsIfNeeded,
      onRetryRelated: controller.loadRelatedIfNeeded,
      onRetryCast: controller.loadCastIfNeeded,
    );
  }

  List<Widget> _buildDesktopDetailsContent(
    BuildContext context,
    MultimediaItem item,
    AsyncValue<MultimediaItem?> detailsState,
    AsyncValue<List<Episode>> episodesState,
  ) => [
    // The episodes follow the synopsis on the same page rather than
    // behind a tab. Picking one is the reason for the page, and a
    // viewer who has just read what the anime is about should not
    // have to go looking for a second screen to start it.
    _buildDesktopEpisodesContent(context, item, episodesState),
    const SizedBox(height: 44),
    ValueListenableBuilder<int>(
      valueListenable: _belowFoldStage,
      builder: (context, stage, _) {
        if (detailsState.hasError) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AnimeInformationSection(item: item),
              _buildDetailsErrorPanel(context),
            ],
          );
        }
        if (stage == 0) {
          return const SizedBox(height: 640);
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AnimeInformationSection(
              item: item,
              isLoading: detailsState.isLoading,
            ),
            if (!detailsState.isLoading) DetailsAnimeNews(item: item),
            if (!detailsState.isLoading && stage >= 2) ...[
              const SizedBox(height: 24),
              _buildDetailsExtraTabs(item),
            ],
            if (!detailsState.isLoading && stage >= 3) ...[
              const SizedBox(height: 32),
              DetailsCommentsPreview(item: item),
            ],
          ],
        );
      },
    ),
  ];

  Widget _episodeLoadStatus(
    BuildContext context,
    AsyncValue<List<Episode>> episodesState,
  ) {
    if (episodesState.hasError) {
      return _DetailsLoadFailure(
        onRetry: () => ref
            .read(
              detailsControllerProvider(detailsControllerKey(widget.item))
                  .notifier,
            )
            .retryEpisodes(),
        title: appText(
          context,
          english: 'Unable to load episodes',
          arabic: 'تعذر تحميل الحلقات',
        ),
        message: _detailsRecoveryMessage(context),
      );
    }

    return Text(
      appText(
        context,
        english: 'No episodes available',
        arabic: 'لا توجد حلقات متاحة',
      ),
      textAlign: TextAlign.center,
    );
  }

  String _detailsRecoveryMessage(BuildContext context) {
    return appText(
      context,
      english: 'Check your connection or watch a downloaded episode.',
      arabic: 'تحقق من اتصالك أو شاهد حلقة منزّلة.',
    );
  }

  List<String>? _lastGenreTags;
  List<String> _lastGenres = const <String>[];
  static final _genreSeparators = RegExp(r'[,،|/]');

  List<String> _normalizedGenres(MultimediaItem item) {
    final tags = item.tags;
    if (identical(tags, _lastGenreTags)) return _lastGenres;
    final seen = <String>{};
    final genres = <String>[];

    for (final rawTag in tags ?? const <String>[]) {
      for (final candidate in rawTag.split(_genreSeparators)) {
        final genre = candidate.trim();
        if (genre.isEmpty) continue;

        final key = genre.toLowerCase();
        if (seen.add(key)) genres.add(genre);
      }
    }

    _lastGenreTags = tags;
    return _lastGenres = genres;
  }

  void _openGenreResults(
    BuildContext context,
    MultimediaItem item,
    String genre,
  ) {
    final provider = ref.read(itemSourceProvider(item.provider));
    if (provider == null) return;

    final filters = ProviderSearchFilters(genres: <String>{genre});
    // The Navigator can rebuild this route on a nested Details push/pop.
    // Reuse the same loader so View All does not reset its source and scroll.
    final loadPage = (int offset) => provider.searchPage(
      '',
      filters,
      offset: offset,
      limit: provider.searchPageSize,
    );
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (catalogContext) => ViewAllScreen(
          title: appUsesEnglish(catalogContext)
              ? catalogEnglishLabel('genres', genre)
              : genre,
          initialMediaList: const <MultimediaItem>[],
          category: ViewAllCategory.providerContent,
          forcePortrait: true,
          loadPage: loadPage,
        ),
      ),
    );
  }

  /// The synopsis as it reads under the hero actions: the text itself and the
  /// genres, with nothing drawn around them.
  ///
  /// The card the page used further down had a panel and a border, which is
  /// right in a column of other cards and wrong as the first thing under a
  /// row of buttons on the artwork.
  Widget _buildHeroStory(
    BuildContext context,
    MultimediaItem item,
    MultimediaItem? resolved, {
    bool loading = false,
    bool unavailable = false,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final genres = _normalizedGenres(item);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!unavailable || item.description?.trim().isNotEmpty == true)
          DetailsHeroSynopsis(
            original: item.description,
            resolved: resolved,
            isLoading: loading,
          ),
        if (genres.isNotEmpty) ...[
          const SizedBox(height: 16),
          Wrap(
            spacing: 7,
            runSpacing: 7,
            children: [
              // The same glass as the buttons above them. Solid accent, a
              // row of them read as the loudest thing on the artwork while
              // saying the least.
              for (final genre in genres)
                Material(
                  color: kDetailsHeroGlassFallback,
                  shape: StadiumBorder(
                    side: BorderSide(
                      color: colors.onSurfaceVariant.withValues(alpha: 0.16),
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => _openGenreResults(context, item, genre),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 7,
                      ),
                      child: Text(
                        appUsesEnglish(context)
                            ? catalogEnglishLabel('genres', genre)
                            : genre,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colors.onSurface,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildDetailsErrorPanel(BuildContext context) {
    return SizedBox(
      height: 360,
      width: double.infinity,
      child: Center(
        child: _DetailsLoadFailure(
          onRetry: _refreshDetails,
          title: appText(
            context,
            english: 'Unable to load this anime',
            arabic: 'تعذر تحميل بيانات الأنمي',
          ),
          message: _detailsRecoveryMessage(context),
        ),
      ),
    );
  }

  Widget _buildDesktopEpisodesContent(
    BuildContext context,
    MultimediaItem item,
    AsyncValue<List<Episode>> episodesState,
  ) {
    final ready =
        episodesState.hasValue && (episodesState.value?.isNotEmpty ?? false);
    final itemUrl = detailsControllerKey(widget.item);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _episodesSectionHeader(context),
        if (_episodesVisible) ...<Widget>[
          const SizedBox(height: 12),
          _episodeReveal(
            DetailsDesktopEpisodeColumn(
              parentItem: item,
              itemUrl: itemUrl,
              isMovie: false,
              browseState: _episodeBrowse,
              search: _episodeSearch,
              showRangeMenu: false,
              seasonSelector: ready
                  ? DetailsSeasonListWrapper(itemUrl: itemUrl, bottomInset: 16)
                  : null,
              bodyPlaceholder: ready
                  ? null
                  : episodesState.isLoading
                  ? const DesktopEpisodeLoading()
                  : ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 280),
                      child: Center(
                        child: _episodeLoadStatus(context, episodesState),
                      ),
                    ),
            ),
          ),
        ],
      ],
    );
  }
}

// The common case stores provider URLs as-is, with no prefixed string for
// every row. The rare URL-less legacy token keeps its old equality rules.
final class _ExtraMediaSeen {
  final _urls = <String>{};
  Set<String>? _fallbacks;

  bool add(MultimediaItem item) {
    final url = item.url.trim();
    if (url.isNotEmpty) return _urls.add(url);
    final legacyKey = [
      item.provider ?? '',
      item.title.trim().toLowerCase(),
      item.year?.toString() ?? '',
      item.contentType.name,
    ].join('|');
    const prefix = 'url:';
    if (legacyKey.startsWith(prefix) && legacyKey.length > prefix.length) {
      return _urls.add(legacyKey.substring(prefix.length));
    }
    return (_fallbacks ??= <String>{}).add(legacyKey);
  }
}
