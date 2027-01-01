import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:animewitcher/core/utils/localized_text.dart';
import 'package:animewitcher/core/utils/catalog_title.dart';

import '../../../../core/account/animewitcher_comment_models.dart';
import '../../../../core/account/animewitcher_sync_ids.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/extensions/base_provider.dart';
import '../../../../core/extensions/item_provider_resolution.dart';
import '../../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../../core/utils/catalog_request_window.dart';
import '../../../../shared/widgets/taskbar_visibility.dart';
import '../../../home/presentation/widgets/news_section.dart';
import '../../../news/presentation/news_list_screen.dart';
import '../../../news/presentation/news_utils.dart';
import 'details_section_visibility.dart';

/// The Algolia news index uses Anime Witcher's own catalog IDs, not MAL IDs,
/// display titles, or another source's identifiers.
class DetailsAnimeNews extends ConsumerWidget {
  const DetailsAnimeNews({
    super.key,
    required this.item,
    this.showEmptyState = false,
  });

  final MultimediaItem item;
  final bool showEmptyState;

  Widget _unavailable(BuildContext context) => showEmptyState
      ? _AnimeNewsNotice(
          message: appText(
            context,
            english: 'This source has no news feed for this anime.',
            arabic: 'هذا المصدر لا يوفر أخباراً لهذا الأنمي.',
          ),
        )
      : const SizedBox.shrink();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!isAnimeWitcherAccountItem(item)) return _unavailable(context);
    final id = AnimeWitcherSyncIds.animeIdFromUrl(item.url);
    if (id == null) return _unavailable(context);
    final provider = ref.watch(
      itemSourceProvider(animeWitcherNativeProviderId),
    );
    if (provider is! AnimeWitcherNativeProvider) return _unavailable(context);
    return DetailsAnimeNewsSection(
      key: ValueKey((provider, id)),
      animeId: id,
      animeTitle: catalogDisplayTitle(context, item),
      loadPage: (offset) => provider.getAnimeNewsPage(id, offset: offset),
      showEmptyState: showEmptyState,
    );
  }
}

class DetailsAnimeNewsSection extends StatefulWidget {
  const DetailsAnimeNewsSection({
    super.key,
    required this.animeId,
    required this.animeTitle,
    required this.loadPage,
    this.showEmptyState = false,
  });

  final String animeId;
  final String animeTitle;
  final Future<ProviderNewsPage> Function(int offset) loadPage;
  final bool showEmptyState;

  @override
  State<DetailsAnimeNewsSection> createState() =>
      _DetailsAnimeNewsSectionState();
}

class _DetailsAnimeNewsSectionState extends State<DetailsAnimeNewsSection> {
  static const _previewLimit = 10;
  // A filtered feed can legitimately have sparse pages. Probe far enough
  // for even one story per page, but never let a broken source poll forever.
  static const _lookupBudget = 12;
  final _pageWindow = CatalogRequestWindow();
  final _articleOpener = NewsArticleOpener();

  ScrollPosition? _position;
  ProviderNewsPage? _preview;
  NewsSection? _visibleRail;
  bool? _railEnglish;
  Object? _request;
  ({int offset, bool failed})? _remaining;
  bool _openingList = false;
  bool _checkScheduled = false;
  bool _previewFailed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.maybeOf(context)?.position;
    if (identical(_position, position)) return;
    _position?.removeListener(_scheduleVisibilityCheck);
    _position = position;
    if (_request == null) _position?.addListener(_scheduleVisibilityCheck);
  }

  @override
  void didUpdateWidget(covariant DetailsAnimeNewsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animeId != widget.animeId) {
      final needsListener = _request != null;
      _request = null;
      _pageWindow.cancel();
      _remaining = null;
      _preview = null;
      _visibleRail = null;
      _previewFailed = false;
      if (needsListener) _position?.addListener(_scheduleVisibilityCheck);
    }
  }

  @override
  void dispose() {
    _pageWindow.cancel();
    _position?.removeListener(_scheduleVisibilityCheck);
    super.dispose();
  }

  void _scheduleVisibilityCheck() {
    if (_request != null || _checkScheduled) return;
    _checkScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkScheduled = false;
      if (!mounted || _request != null || !detailsSectionIsOnScreen(context)) {
        return;
      }
      _loadPreview();
    });
  }

  bool _sameNewsPayload(NewsItem? previous, NewsItem current) =>
      identical(previous, current) ||
      (previous != null &&
          previous.runtimeType == NewsItem &&
          current.runtimeType == NewsItem &&
          previous.title == current.title &&
          previous.imageUrl == current.imageUrl &&
          previous.newsUrl == current.newsUrl &&
          previous.animeId == current.animeId &&
          previous.docRef == current.docRef &&
          previous.publishedAt == current.publishedAt);

  Future<void> _loadPreview({int offset = 0}) async {
    final token = _request = Object();
    // Visibility matters only until the first request for this anime.
    _position?.removeListener(_scheduleVisibilityCheck);
    final load = widget.loadPage;
    final articles = <String, NewsItem>{
      if (offset > 0)
        for (final article in _preview?.items ?? const <NewsItem>[])
          article.id: article,
    };

    for (var reads = 1; ; reads++) {
      ProviderNewsPage page;
      try {
        page = await _pageWindow.run(() => load(offset));
      } catch (_) {
        if (!mounted || !identical(_request, token)) return;
        // A missing preview rail stays quiet, but failure to finish a
        // visible rail must not pretend that its continuation is exhausted.
        if (articles.isNotEmpty || _preview?.items.isNotEmpty == true) {
          setState(() => _remaining = (offset: offset, failed: true));
          return;
        }
        if (widget.showEmptyState) {
          setState(() {
            if (_preview == null) {
              _previewFailed = true;
            } else {
              _remaining = (offset: offset, failed: true);
            }
          });
          return;
        }
        page = ProviderNewsPage(
          items: const [],
          nextOffset: offset,
          hasMore: false,
        );
      }
      if (!mounted || !identical(_request, token)) return;
      var visibleChanged = false;
      for (final article in page.items) {
        final previous = articles[article.id];
        if (!visibleChanged && !_sameNewsPayload(previous, article)) {
          visibleChanged = true;
        }
        // View All receives the latest article objects and cursor, even when
        // repeated equivalent records did not force the visible rail to build.
        articles[article.id] = article;
      }
      final broken = page.hasMore && page.nextOffset <= offset;
      final cursor = broken ? offset : page.nextOffset;
      // This loop only continues while View All is still hidden. Empty
      // pages or equivalent copies can advance the cursor without republishing.
      if (_preview == null || visibleChanged || offset == 0) {
        setState(() {
          _visibleRail = null;
          _preview = ProviderNewsPage(
            items: articles.values.toList(growable: false),
            nextOffset: cursor,
            hasMore: page.hasMore,
          );
        });
      }
      // A full page (or a server continuation hint) is not proof of an
      // eleventh distinct story. Keep the first page visible while checking,
      // then reuse every checked article and its cursor in the full list.
      if (articles.length > _previewLimit || !page.hasMore) return;
      if (broken || reads >= _lookupBudget) {
        // A stuck cursor retries the exact failing page. A valid but long
        // chain resumes at the first unread page, on explicit request only.
        if (articles.isNotEmpty || widget.showEmptyState) {
          setState(() => _remaining = (offset: cursor, failed: broken));
        }
        return;
      }
      offset = cursor;
    }
  }

  void _resumeLookup() {
    final remaining = _remaining;
    if (remaining == null) return;
    setState(() => _remaining = null);
    unawaited(_loadPreview(offset: remaining.offset));
  }

  void _retryPreview() {
    setState(() => _previewFailed = false);
    unawaited(_loadPreview());
  }

  void _openArticle(NewsItem item) {
    unawaited(_articleOpener.open(context, item));
  }

  Future<void> _openList(ProviderNewsPage preview) async {
    if (!mounted ||
        _openingList ||
        !identical(preview, _preview) ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    final load = widget.loadPage;
    final title = widget.animeTitle.trim();
    final list = NewsListScreen(
      title: title.isEmpty
          ? appText(context, english: 'Anime News', arabic: 'أخبار الأنمي')
          : appText(context, english: '$title News', arabic: 'أخبار $title'),
      initialItems: preview.items,
      initialNextOffset: preview.nextOffset,
      initialHasMore: preview.hasMore,
      refreshReplacesPagination: true,
      loadPage: (offset, _) => load(offset),
    );
    _openingList = true;
    try {
      await pushOverTaskbar<void>(
        context,
        MaterialPageRoute<void>(builder: (_) => list),
      );
    } finally {
      _openingList = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    if (preview == null) {
      _scheduleVisibilityCheck();
      if (widget.showEmptyState) {
        return _AnimeNewsNotice(
          message: _previewFailed
              ? appText(
                  context,
                  english: 'News could not be loaded.',
                  arabic: 'تعذّر تحميل الأخبار.',
                )
              : appText(
                  context,
                  english: 'Loading news…',
                  arabic: 'جارٍ تحميل الأخبار…',
                ),
          onRetry: _previewFailed ? _retryPreview : null,
        );
      }
      // A non-zero anchor is needed for viewport intersection before the API
      // has told us whether there is even a section to show.
      return const SizedBox(width: double.infinity, height: 1);
    }
    if (preview.items.isEmpty) {
      final remaining = _remaining;
      return widget.showEmptyState
          ? _AnimeNewsNotice(
              message: switch (remaining) {
                (failed: true, offset: _) => appText(
                  context,
                  english: 'News could not be loaded.',
                  arabic: 'تعذّر تحميل الأخبار.',
                ),
                (failed: false, offset: _) => appText(
                  context,
                  english: 'No news found in the pages checked.',
                  arabic: 'لم تظهر أخبار في الصفحات التي تم فحصها.',
                ),
                null when preview.hasMore => appText(
                      context,
                      english: 'Loading news…',
                      arabic: 'جارٍ تحميل الأخبار…',
                    ),
                _ => appText(
                      context,
                      english: 'No news for this anime yet.',
                      arabic: 'لا توجد أخبار لهذا الأنمي بعد.',
                    ),
              },
              onRetry: remaining == null ? null : _resumeLookup,
              searchMore: remaining?.failed == false,
            )
          : const SizedBox.shrink();
    }
    final hasOverflow = preview.items.length > _previewLimit;
    // Heading metadata can replace the parent widget without changing any
    // rail input. The View All callback still reads the latest route title.
    final english = appUsesEnglish(context);
    if (_railEnglish != english) {
      _visibleRail = null;
      _railEnglish = english;
    }
    final rail = _visibleRail ??= NewsSection(
      title: appText(context, english: 'Anime News', arabic: 'أخبار الأنمي'),
      showTitleAccent: false,
      items: hasOverflow
          ? preview.items.take(_previewLimit).toList(growable: false)
          : preview.items,
      onOpen: _openArticle,
      canOpen: (item) => newsArticleUri(item) != null,
      onViewAll: hasOverflow ? () => unawaited(_openList(preview)) : null,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        rail,
        if (_remaining case final remaining?)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: _resumeLookup,
              icon: Icon(
                remaining.failed ? Icons.refresh_rounded : Icons.feed_outlined,
              ),
              label: Text(
                remaining.failed
                    ? appText(
                        context,
                        english: 'Retry loading more news',
                        arabic: 'إعادة محاولة تحميل بقية الأخبار',
                      )
                    : appText(
                        context,
                        english: 'Load more news',
                        arabic: 'متابعة تحميل الأخبار',
                      ),
                textAlign: TextAlign.center,
              ),
            ),
          ),
      ],
    );
  }
}

class _AnimeNewsNotice extends StatelessWidget {
  const _AnimeNewsNotice({
    required this.message,
    this.onRetry,
    this.searchMore = false,
  });

  final String message;
  final VoidCallback? onRetry;
  final bool searchMore;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(
            appText(context, english: 'Anime News', arabic: 'أخبار الأنمي'),
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        const SizedBox(height: 10),
        Text(
          message,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        if (onRetry case final retry?)
          TextButton.icon(
            onPressed: retry,
            icon: Icon(searchMore ? Icons.feed_outlined : Icons.refresh),
            label: Text(
              searchMore
                  ? appText(
                      context,
                      english: 'Load more news',
                      arabic: 'متابعة تحميل الأخبار',
                    )
                  : appText(
                      context,
                      english: 'Retry news',
                      arabic: 'إعادة تحميل الأخبار',
                    ),
            ),
          ),
      ],
    );
  }
}
