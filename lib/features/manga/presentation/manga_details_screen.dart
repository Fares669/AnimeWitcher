import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/account/animewitcher_account_service.dart';
import '../../../core/account/animewitcher_comment_models.dart';
import '../../../core/account/animewitcher_title_report.dart';
import '../../../core/domain/entity/manga.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/router/app_router.dart';
import '../../../core/services/download_v2/download_v2_models.dart';
import '../../../core/services/notification_service.dart';
import '../../../core/storage/library_category.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/storage/manga_reading_repository.dart';
import '../../../core/utils/localized_text.dart';
import '../../../core/utils/responsive_breakpoints.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../shared/widgets/app_page_header.dart';
import '../../../shared/widgets/apple_liquid_glass.dart';
import '../../../shared/widgets/expandable_text.dart';
import '../../../shared/widgets/loading_indicator.dart';
import '../../comments/presentation/animewitcher_comments_screen.dart';
import '../../details/presentation/details_library_membership.dart';
import '../../details/presentation/widgets/details_desktop_hero.dart';
import '../../details/presentation/widgets/details_artwork_viewer.dart';
import '../../details/presentation/widgets/animewitcher_report_dialog.dart';
import '../../details/presentation/widgets/details_hero_actions.dart';
import '../../details/presentation/widgets/details_hero_library_actions.dart';
import '../../details/presentation/widgets/details_rating_actions.dart';
import '../../details/presentation/widgets/details_rotating_arrow.dart';
import '../../library/presentation/download_delete_confirmation.dart';
import '../../library/presentation/downloads_provider.dart';
import '../../library/presentation/history_provider.dart';
import '../../library/presentation/library_auth.dart';
import '../../library/presentation/library_provider.dart';
import '../../settings/presentation/account_screen.dart';
import '../reader/manga_reader_cover_provider.dart';
import 'manga_details_controller.dart';
import 'manga_details_state.dart';
import 'manga_resume_chapter.dart';
import 'widgets/manga_chapter_list.dart';
import 'widgets/manga_genre_chips.dart';
import 'widgets/manga_information_section.dart';
import 'widgets/manga_reference_section.dart';

// A video row never owns a manga chapter, even when its URLs happen to
// overlap. Project the complete ordered Manga subsequence for the alias
// index, without copying it on every unrelated episode progress update.
final class _ChapterDownloadProjection {
  List<DownloadItem> _rows = const [];

  List<DownloadItem> resolve(AsyncValue<List<DownloadItem>> state) {
    final before = _rows;
    List<DownloadItem>? changed;
    var index = 0;
    for (final item in state.value ?? const <DownloadItem>[]) {
      if (item.mediaKind != DownloadMediaKind.mangaChapter) continue;
      if (changed == null &&
          (index >= before.length || !identical(before[index], item))) {
        changed = before.sublist(0, index);
      }
      changed?.add(item);
      index++;
    }
    if (changed != null) return _rows = changed;
    if (index == before.length) return before;
    return _rows = index == 0 ? const [] : before.sublist(0, index);
  }
}

// Release the retained prefix when no mounted chapter list needs it.
final _chapterDownloadProjectionProvider = Provider.autoDispose(
  (_) => _ChapterDownloadProjection(),
);
final _chapterDownloadsProvider = Provider.autoDispose<List<DownloadItem>>((
  ref,
) {
  final projection = ref.watch(_chapterDownloadProjectionProvider);
  return ref.watch(downloadsProvider.select(projection.resolve));
});

/// Keep the same reading-order plan while the published catalog is current.
final _mangaDetailsResumeOrderProvider = Provider.autoDispose
    .family<MangaResumeChapterPlan?, String>((ref, itemUrl) {
      final chapters = ref.watch(
        mangaDetailsControllerProvider(itemUrl)
            .select((state) => state.chapters.asData?.value),
      );
      return chapters == null || chapters.isEmpty
          ? null
          : MangaResumeChapterPlan(chapters);
    });

/// The Read button should still react immediately to current saved progress.
final _mangaDetailsResumeTargetProvider = Provider.autoDispose
    .family<MangaResumeTarget?, String>((ref, itemUrl) {
      final order = ref.watch(_mangaDetailsResumeOrderProvider(itemUrl));
      if (order == null) return null;

      ref.watch(mangaReadingRevisionProvider);
      final repository = ref.watch(mangaReadingRepositoryProvider);
      return order.resolveState(
        (chapter) => repository.resumeState(chapter.mangaId, chapter.id),
      );
    });

@visibleForTesting
MultimediaItem mangaDetailsItemWithCustomCover(
  MultimediaItem baseItem,
  String customCover,
) {
  final cover = customCover.trim();
  return cover.isEmpty
      ? baseItem
      : baseItem.copyWith(posterUrl: cover, fullPosterUrl: cover);
}

class MangaDetailsScreen extends ConsumerStatefulWidget {
  const MangaDetailsScreen({
    super.key,
    required this.item,
    this.onOpenChapter,
    this.onDownloadChapter,
  });

  final MultimediaItem item;
  final ValueChanged<MangaChapter>? onOpenChapter;
  final ValueChanged<MangaChapter>? onDownloadChapter;

  @override
  ConsumerState<MangaDetailsScreen> createState() => _MangaDetailsScreenState();
}

class _MangaDetailsScreenState extends ConsumerState<MangaDetailsScreen>
    with
        SingleTickerProviderStateMixin,
        DetailsLibraryMembership<MangaDetailsScreen> {
  static const String _removeLibraryAction = '__remove_from_library__';

  @override
  MultimediaItem get libraryItem => widget.item;

  int? _userRating;
  bool _loadingUserRating = false;
  bool _loadedUserRatingSignedIn = false;
  String? _loadedUserRatingMangaId;
  ({MultimediaItem base, String url, MultimediaItem item})? _coverProjection;
  final _chapterSelectionBar = ValueNotifier<Widget?>(null);
  bool _openingChapter = false;
  bool _chaptersExpanded = false;
  bool _chaptersVisible = false;
  late final AnimationController _chaptersRevealController;
  late final Animation<double> _chaptersReveal;

  @override
  void initState() {
    super.initState();
    scheduleLibraryRead();
    _chaptersRevealController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
      reverseDuration: const Duration(milliseconds: 190),
    );
    _chaptersReveal = CurvedAnimation(
      parent: _chaptersRevealController,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref
          .read(mangaDetailsControllerProvider(widget.item.url).notifier)
          .load(widget.item);
    });
  }

  @override
  void dispose() {
    _chapterSelectionBar.dispose();
    _chaptersRevealController.dispose();
    super.dispose();
  }

  String _categoryLabel(BuildContext context, LibraryCategory category) {
    return switch (category) {
      LibraryCategory.favorite => 'المفضلة',
      LibraryCategory.watching => 'أقرأها حاليًا',
      LibraryCategory.continueLater => 'أكملها لاحقًا',
      LibraryCategory.planToWatch => 'أرغب بقراءتها',
      LibraryCategory.completed => 'تمت قراءتها',
      LibraryCategory.notInterested => 'لا أرغب بقراءتها',
    };
  }

  IconData _categoryIcon(LibraryCategory category) => switch (category) {
    LibraryCategory.favorite => Icons.favorite_rounded,
    LibraryCategory.watching => Icons.menu_book_rounded,
    LibraryCategory.continueLater => Icons.pause_circle_filled_rounded,
    LibraryCategory.planToWatch => Icons.schedule_rounded,
    LibraryCategory.completed => Icons.check_circle_rounded,
    LibraryCategory.notInterested => Icons.block_rounded,
  };

  String _categorySystemImage(LibraryCategory category) => switch (category) {
    LibraryCategory.favorite => 'heart.fill',
    LibraryCategory.watching => 'book.fill',
    LibraryCategory.continueLater => 'pause.circle.fill',
    LibraryCategory.planToWatch => 'clock',
    LibraryCategory.completed => 'checkmark.circle.fill',
    LibraryCategory.notInterested => 'xmark.circle.fill',
  };

  List<AppleNativeMenuItem> _categoryMenuItems(
    BuildContext context,
    MultimediaItem item,
    LibraryCategory? current,
  ) {
    final items = <AppleNativeMenuItem>[
      for (final category in LibraryCategory.primaryValues)
        AppleNativeMenuItem(
          value: category.storageKey,
          label: _categoryLabel(context, category),
          systemImage: _categorySystemImage(category),
          icon: _categoryIcon(category),
        ),
    ];
    if (current != null) {
      items.add(
        AppleNativeMenuItem(
          value: _removeLibraryAction,
          label: 'إزالة من القائمة',
          systemImage: 'trash',
          icon: Icons.delete_outline_rounded,
          destructive: true,
        ),
      );
    }
    return items;
  }

  Future<void> _setLibraryCategory(
    Library? libraryNotifier,
    MultimediaItem item,
    String value,
  ) async {
    if (libraryNotifier == null) return;
    if (!await _ensureSignedInForLibrary(context) || !mounted) return;
    final current = libraryMembership;
    if (value == _removeLibraryAction) {
      await editLibrary(
        (category: null, favorite: current.favorite),
        () => libraryNotifier.clearItemCategory(
          item.url,
          manga: true,
          previousCategory: current.category,
        ),
        favorite: false,
      );
      return;
    }
    for (final category in LibraryCategory.primaryValues) {
      if (category.storageKey == value) {
        await editLibrary(
          (category: category, favorite: current.favorite),
          () => libraryNotifier.addItem(
            item,
            category: category,
            membership: current,
          ),
          favorite: false,
        );
        return;
      }
    }
  }

  Future<void> _toggleFavorite(
    Library? libraryNotifier,
    MultimediaItem item,
  ) async {
    if (libraryNotifier == null) return;
    if (!await _ensureSignedInForLibrary(context) || !mounted) return;
    final current = libraryMembership;
    await editLibrary(
      (category: current.category, favorite: !current.favorite),
      () => libraryNotifier.setFavorite(
        item,
        !current.favorite,
        membership: current,
      ),
      favorite: true,
    );
  }

  AnimeWitcherAccountService? _accountServiceOrNull() {
    try {
      return ref.read(animeWitcherAccountServiceProvider);
    } catch (_) {
      return null;
    }
  }

  Future<void> _loadUserRatingFor(MultimediaItem item) async {
    final service = _accountServiceOrNull();
    if (service == null) {
      if (!mounted) return;
      setState(() {
        _userRating = null;
        _loadingUserRating = false;
        _loadedUserRatingMangaId = animeWitcherMangaIdFromItem(item);
        _loadedUserRatingSignedIn = false;
      });
      return;
    }
    final mangaId = animeWitcherMangaIdFromItem(item);
    if (mangaId.isEmpty || !service.isSignedIn) {
      if (!mounted) return;
      setState(() {
        _userRating = null;
        _loadingUserRating = false;
        _loadedUserRatingMangaId = mangaId;
        _loadedUserRatingSignedIn = service.isSignedIn;
      });
      return;
    }
    if (_loadingUserRating ||
        (_loadedUserRatingMangaId == mangaId &&
            _loadedUserRatingSignedIn == service.isSignedIn)) {
      return;
    }

    setState(() => _loadingUserRating = true);
    try {
      final rating = await service.loadMangaUserRating(mangaId);
      if (!mounted) return;
      setState(() {
        _userRating = rating;
        _loadedUserRatingMangaId = mangaId;
        _loadedUserRatingSignedIn = true;
        _loadingUserRating = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadedUserRatingMangaId = mangaId;
        _loadedUserRatingSignedIn = service.isSignedIn;
        _loadingUserRating = false;
      });
    }
  }

  void _ensureUserRatingLoaded(MultimediaItem item) {
    final mangaId = animeWitcherMangaIdFromItem(item);
    final signedIn = _accountServiceOrNull()?.isSignedIn ?? false;
    if (_loadingUserRating ||
        (_loadedUserRatingMangaId == mangaId &&
            _loadedUserRatingSignedIn == signedIn)) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadUserRatingFor(item);
    });
  }

  Future<bool> _ensureSignedInForLibrary(BuildContext context) async {
    if (ref.read(animeWitcherAccountServiceProvider).isSignedIn) {
      return true;
    }

    ref
        .read(notificationServiceProvider)
        .showInfo(
          librarySignInRequiredMessage(),
          icon: Icons.lock_outline_rounded,
          duration: const Duration(seconds: 3),
        );
    if (!context.mounted) return false;
    await Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        builder: (_) => const AnimeWitcherAccountScreen(),
      ),
    );
    return ref.read(animeWitcherAccountServiceProvider).isSignedIn;
  }

  Future<void> _rateManga(MultimediaItem item) async {
    final service = _accountServiceOrNull();
    if (service == null || !service.isSignedIn) {
      ref.read(notificationServiceProvider).showInfo('يجب تسجيل الدخول');
      return;
    }

    final mangaId = animeWitcherMangaIdFromItem(item);
    if (mangaId.isEmpty) return;
    if (_loadedUserRatingMangaId != mangaId || !_loadedUserRatingSignedIn) {
      await _loadUserRatingFor(item);
    }
    if (!mounted) return;

    final selected = await showAnimeRatingDialog(
      context,
      initialRating: _userRating ?? 0,
    );
    if (selected == null) return;
    try {
      if (selected == 0) {
        await service.clearMangaUserRating(mangaId);
        if (!mounted) return;
        setState(() {
          _userRating = null;
          _loadedUserRatingMangaId = mangaId;
          _loadedUserRatingSignedIn = true;
        });
      } else {
        final saved = await service.saveMangaUserRating(mangaId, selected);
        if (!mounted) return;
        setState(() {
          _userRating = saved;
          _loadedUserRatingMangaId = mangaId;
          _loadedUserRatingSignedIn = true;
        });
      }
    } catch (_) {
      ref.read(notificationServiceProvider).showError('تعذر حفظ التقييم');
    }
  }

  Future<void> _openChapter(
    MultimediaItem item,
    MangaChapter chapter,
    List<MangaChapter> chapters,
  ) async {
    if (_openingChapter || ModalRoute.of(context)?.isCurrent == false) return;
    _openingChapter = true;
    final origin = widget.item;
    try {
      List<DownloadItem> downloads;
      try {
        downloads = await ref.read(downloadsProvider.future);
      } catch (_) {
        downloads = const <DownloadItem>[];
      }
      // A file lookup can outlive the current page or immediate second tap.
      // Never use the completed lookup to push over a different screen.
      if (!mounted ||
          ModalRoute.of(context)?.isCurrent == false ||
          origin.url != widget.item.url ||
          origin.provider != widget.item.provider ||
          origin.contentType != widget.item.contentType) {
        return;
      }

      final completedDownload = completedMangaChapterDownload(
        downloads,
        chapter,
      );
      try {
        unawaited(
          ref
              .read(watchHistoryProvider.notifier)
              .recordOpened(
                item,
                lastEpisodeUrl: chapter.url,
                episodeTitle: chapter.name,
              )
              .catchError((Object _) {}),
        );
      } catch (_) {}
      await MangaReaderRoute(
        $extra: MangaReaderRouteExtra(
          manga: item,
          chapter: chapter,
          chapters: chapters,
          localChapterDirectory: completedDownload?.destinationPath,
        ),
      ).push<void>(context);
    } finally {
      _openingChapter = false;
    }
  }

  Future<void> _showPoster(MultimediaItem item) =>
      showDetailsArtworkViewer(context, item, fade: false);

  /// The white read pill: the chapter the reader is up to, named.
  Widget _readPill(
    BuildContext context,
    MangaResumeTarget? target,
    ValueChanged<MangaChapter> open,
  ) {
    final chapterName = target?.chapter.name ?? '';
    final label = switch (target?.kind) {
      null => appText(context, english: 'Read', arabic: 'اقرأ'),
      MangaResumeKind.start => appText(
        context,
        english: 'Start reading',
        arabic: 'ابدأ القراءة',
      ),
      MangaResumeKind.resume => appText(
        context,
        english: 'Continue · $chapterName',
        arabic: 'تابع · $chapterName',
      ),
      MangaResumeKind.next => appText(
        context,
        english: 'Read · $chapterName',
        arabic: 'اقرأ · $chapterName',
      ),
    };

    final colors = Theme.of(context).colorScheme;
    final foreground = colors.onPrimary;
    return buildDetailsHeroPrimaryPill(
      label: label,
      background: colors.primary,
      materialKey: const ValueKey<String>('manga-read-pill'),
      onTap: target == null ? null : () => open(target.chapter),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(Icons.menu_book_rounded, size: 22, color: foreground),
          const SizedBox(width: 8),
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 320),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: foreground,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _heroActions(
    BuildContext context,
    MultimediaItem item, {
    required Library? libraryNotifier,
    required bool isFavorite,
    required LibraryCategory? currentCategory,
  }) {
    final colors = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fallback = isDark ? Colors.black45 : Colors.white54;
    return DetailsHeroActionRow(
      children: <Widget>[
        DetailsHeroLibraryMenu(
          label: currentCategory == null
              ? appText(context, english: 'Add to list', arabic: 'أضف لقائمة')
              : _categoryLabel(context, currentCategory),
          icon: currentCategory == null
              ? Icons.bookmark_border_rounded
              : _categoryIcon(currentCategory),
          selectedList: currentCategory?.storageKey,
          menuItems: () => _categoryMenuItems(context, item, currentCategory),
          onPick: libraryNotifier == null
              ? null
              : (value) => _setLibraryCategory(libraryNotifier, item, value),
          fallbackColor: fallback,
        ),
        DetailsHeroFavoriteButton(
          favorite: isFavorite,
          fallbackColor: fallback,
          onPressed: () => _toggleFavorite(libraryNotifier, item),
        ),
        DetailsHeroIconButton(
          icon: (_userRating ?? 0) > 0
              ? Icons.star_rounded
              : Icons.star_outline_rounded,
          tooltip: appText(context, english: 'Rate this', arabic: 'قيّم'),
          foregroundColor: (_userRating ?? 0) > 0
              ? AppTheme.animeWitcherAccent
              : colors.onSurface,
          fallbackColor: fallback,
          ratingCaption: _userRating == null ? null : '${_userRating!}/10',
          onPressed: () => _rateManga(item),
        ),
        if (animeWitcherMangaCommentTarget(item) case final target?)
          DetailsHeroIconButton(
            key: const ValueKey('manga-comments-action'),
            icon: Icons.chat_bubble_outline_rounded,
            tooltip: appText(
              context,
              english: 'Manga comments',
              arabic: 'تعليقات المانجا',
            ),
            fallbackColor: fallback,
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute<void>(
                builder: (_) => AnimeWitcherCommentsScreen(
                  target: target,
                  showMangaTag: false,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget? _topReportAction(BuildContext context, MultimediaItem item) {
    final target = AnimeWitcherTitleReportTarget.fromItem(item);
    if (target == null) return null;
    final foregroundColor = Theme.of(context).colorScheme.onSurface;
    return SizedBox.square(
      dimension: 46,
      child: IconButton(
        tooltip: animeWitcherReportLabel,
        onPressed: () => showAnimeWitcherReportDialog(
          context,
          ref,
          target: target,
          title: item.title,
        ),
        style: IconButton.styleFrom(
          backgroundColor: Colors.transparent,
          foregroundColor: foregroundColor,
          padding: EdgeInsets.zero,
        ),
        icon: Icon(
          Icons.flag_outlined,
          size: 24,
          color: foregroundColor,
          shadows: const <Shadow>[
            Shadow(color: Color(0x66000000), blurRadius: 6),
          ],
        ),
      ),
    );
  }

  /// The synopsis and genres as they read under the hero's buttons: no card
  /// around them, the genres in the same glass as the buttons.
  Widget _heroStory(BuildContext context, MultimediaItem item) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final description = (item.description ?? '').trim();
    final genres = mangaGenreLabels(item.tags);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ExpandableText(
          text: description.isEmpty
              ? (l10n?.noDescription ??
                    appText(
                      context,
                      english: 'No description',
                      arabic: 'لا يوجد وصف',
                    ))
              : description,
          maxLines: 4,
          toggleColor: colors.onSurface,
          style: theme.textTheme.bodyLarge?.copyWith(
            color: colors.onSurface.withValues(alpha: 0.86),
            height: 1.6,
          ),
        ),
        if (genres.isNotEmpty) ...<Widget>[
          const SizedBox(height: 16),
          MangaGenreChips(genres: genres, sourceId: item.provider),
        ],
      ],
    );
  }

  void _toggleChapters() {
    if (!_chaptersExpanded) {
      setState(() {
        _chaptersExpanded = true;
        _chaptersVisible = true;
      });
      unawaited(
        ref
            .read(mangaDetailsControllerProvider(widget.item.url).notifier)
            .loadChaptersOnDemand(),
      );
      unawaited(_chaptersRevealController.forward());
      return;
    }

    setState(() {
      _chaptersExpanded = false;
      // The selection bar belongs to the chapter section; it disappears as
      // soon as the section starts folding away.
      _chapterSelectionBar.value = null;
    });
    unawaited(
      _chaptersRevealController.reverse().then((_) {
        if (!mounted || _chaptersExpanded) return;
        setState(() => _chaptersVisible = false);
      }),
    );
  }

  Widget _chapterReveal(Widget child) {
    return FadeTransition(
      key: const ValueKey<String>('manga-chapters-reveal'),
      opacity: _chaptersReveal,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, -0.045),
          end: Offset.zero,
        ).animate(_chaptersReveal),
        child: child,
      ),
    );
  }

  /// A wide window gets the anime page's layout: the artwork across the top
  /// with the title, the buttons and the synopsis on it, then the chapters
  /// on the same page, then the particulars.
  Widget _wideScaffold(
    BuildContext context, {
    required MultimediaItem item,
    required MangaDetailsState state,
    required Library? libraryNotifier,
    required bool isFavorite,
    required LibraryCategory? currentCategory,
  }) {
    final controller = ref.read(
      mangaDetailsControllerProvider(widget.item.url).notifier,
    );
    final chapters = state.chapters.asData?.value;
    void open(MangaChapter chapter) {
      final onOpen = widget.onOpenChapter;
      if (onOpen != null) {
        onOpen(chapter);
      } else {
        unawaited(_openChapter(item, chapter, chapters ?? <MangaChapter>[]));
      }
    }

    final l10n = AppLocalizations.of(context);
    final chapterTitle = chapters == null || chapters.isEmpty
        ? l10n?.chapters ??
              appText(context, english: 'Chapters', arabic: 'الفصول')
        : '${l10n?.chapters ?? appText(context, english: 'Chapters', arabic: 'الفصول')} (${chapters.length})';

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: buildDesktopArtworkBackBar(context),
      bottomNavigationBar: ValueListenableBuilder<Widget?>(
        valueListenable: _chapterSelectionBar,
        builder: (_, bar, _) => bar == null
            ? const SizedBox.shrink()
            : KeyedSubtree(
                key: const ValueKey<String>('manga-selection-bottom-bar'),
                child: bar,
              ),
      ),
      body: DetailsDesktopHero(
        displayItem: item,
        details: state.details.asData?.value,
        detailsState: state.details,
        isMovie: false,
        manga: true,
        showPoster: true,
        // A phone gets the same page with the header drawn smaller, as the
        // phone anime page has it.
        compact: !context.isTabletOrLarger,
        itemUrl: widget.item.url,
        onRefresh: controller.retry,
        onPosterTap: () => _showPoster(item),
        topTrailingAction: _topReportAction(context, item),
        heroActions: _heroActions(
          context,
          item,
          libraryNotifier: libraryNotifier,
          isFavorite: isFavorite,
          currentCategory: currentCategory,
        ),
        story: state.details.hasError ? null : _heroStory(context, item),
        child: Column(
          key: const ValueKey<String>('manga-details-wide'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Material(
              color: Colors.transparent,
              child: InkWell(
                key: const ValueKey<String>('manga-chapters-toggle'),
                onTap: _toggleChapters,
                borderRadius: BorderRadius.circular(14),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: <Widget>[
                      Flexible(
                        child: Text(
                          chapterTitle,
                          style: Theme.of(context).textTheme.titleLarge
                              ?.copyWith(fontWeight: FontWeight.bold),
                        ),
                      ),
                      const SizedBox(width: 6),
                      DetailsRotatingArrow(
                        icon: Icons.keyboard_arrow_down_rounded,
                        flipped: _chaptersExpanded,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
        ),
        // The chapters are built as they scroll into view.
        slivers: <Widget>[
          if (_chaptersVisible)
            state.chapters.when(
              loading: () => SliverToBoxAdapter(
                child: _chapterReveal(
                  const SizedBox(
                    height: 200,
                    child: Center(child: AppLoadingIndicator()),
                  ),
                ),
              ),
              error: (_, _) => SliverToBoxAdapter(
                child: _chapterReveal(
                  SizedBox(
                    height: 200,
                    child: _RetryPanel(onRetry: controller.retry),
                  ),
                ),
              ),
              // Subscribe only once the chapter list is mounted. Download
              // snapshots don't change the manga's hero or metadata.
              data: (chapters) => Consumer(
                builder: (_, chapterRef, _) => MangaChapterList(
                  embedded: true,
                  chapters: chapters,
                  transition: _chaptersReveal,
                  revealKey: const ValueKey<String>('manga-chapters-reveal'),
                  topAction: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Consumer(
                      builder: (context, ref, child) => _readPill(
                        context,
                        ref.watch(
                          _mangaDetailsResumeTargetProvider(widget.item.url),
                        ),
                        open,
                      ),
                    ),
                  ),
                  onSelectionBarChanged: (bar) {
                    if (mounted) _chapterSelectionBar.value = bar;
                  },
                  downloads: chapterRef.watch(_chapterDownloadsProvider),
                  onDeleteDownload: (download) => unawaited(
                    confirmAndRemoveDownload(context, ref, download),
                  ),
                  onOpen: open,
                  onDownload:
                      widget.onDownloadChapter ??
                      (chapter) =>
                          unawaited(controller.downloadChapter(chapter)),
                  onDownloadSelected: (selected) async {
                    final customDownload = widget.onDownloadChapter;
                    if (customDownload == null) {
                      return controller.downloadChapters(selected);
                    }
                    var failed = 0;
                    for (final chapter in selected) {
                      try {
                        customDownload(chapter);
                      } catch (_) {
                        failed++;
                      }
                    }
                    return failed;
                  },
                ),
              ),
            ),
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                const SizedBox(height: 44),
                if (state.details.hasError)
                  SizedBox(
                    height: 200,
                    child: _RetryPanel(onRetry: controller.retry),
                  )
                else ...[
                  MangaInformationSection(item: item),
                  MangaReferenceSection(item: item),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  MultimediaItem _projectCover(MultimediaItem base, String cover) {
    if (cover.isEmpty) {
      _coverProjection = null;
      return base;
    }
    if (base.runtimeType != MultimediaItem || base.episodes != null) {
      // A subtype can expose live getters and copyWith snapshots episodes.
      // The ordinary Manga record has neither dependency.
      _coverProjection = null;
      return mangaDetailsItemWithCustomCover(base, cover);
    }
    final previous = _coverProjection;
    // MultimediaItem equality does not cover every Details field. A new
    // authoritative item always needs a new projection, even for one URL.
    if (previous != null &&
        identical(previous.base, base) &&
        previous.url == cover) {
      return previous.item;
    }
    final item = mangaDetailsItemWithCustomCover(base, cover);
    _coverProjection = (base: base, url: cover, item: item);
    return item;
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(mangaDetailsControllerProvider(widget.item.url));
    final baseItem = state.details.asData?.value ?? state.item ?? widget.item;
    final customCover = ref.watch(
      mangaReaderCustomCoversProvider.select(
        (covers) => covers[baseItem.url]?.trim() ?? '',
      ),
    );
    final item = _projectCover(baseItem, customCover);
    _ensureUserRatingLoaded(item);

    Library? libraryNotifier;
    var isFavorite = false;
    LibraryCategory? currentCategory;
    try {
      ref.watch(libraryProvider);
      libraryNotifier = ref.read(libraryProvider.notifier);
      listenToLibraryAccount();
      final membership = libraryMembership;
      isFavorite = membership.favorite;
      currentCategory = membership.category;
    } catch (_) {
      // Isolated widget tests can intentionally omit persistent storage.
    }

    // Every size takes the anime page's layout: the artwork, the details
    // and the chapters on one page.
    final scaffold = _wideScaffold(
      context,
      item: item,
      state: state,
      libraryNotifier: libraryNotifier,
      isFavorite: isFavorite,
      currentCategory: currentCategory,
    );

    if (!appleUsesPersistentLiquidGlassHeader) return scaffold;
    return ApplePersistentGlassHeaderScope(
      onBack: () => Navigator.of(context).maybePop(),
      backForegroundColor: Theme.of(context).colorScheme.onSurface,
      backFallbackColor: Theme.of(context).colorScheme.surfaceContainerHigh,
      trailingButtons: const <AppleLiquidGlassToolbarButton>[],
      child: scaffold,
    );
  }
}

class _RetryPanel extends StatelessWidget {
  const _RetryPanel({required this.onRetry});

  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return Center(
      child: FilledButton.tonalIcon(
        onPressed: onRetry,
        icon: const Icon(Icons.refresh_rounded),
        label: Text(l10n?.retry ?? 'إعادة المحاولة'),
      ),
    );
  }
}
