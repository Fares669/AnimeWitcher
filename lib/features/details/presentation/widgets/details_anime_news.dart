import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/account/animewitcher_comment_models.dart';
import '../../../../core/account/animewitcher_sync_ids.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/extensions/base_provider.dart';
import '../../../../core/extensions/item_provider_resolution.dart';
import '../../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../../shared/widgets/taskbar_visibility.dart';
import '../../../home/presentation/widgets/news_section.dart';
import '../../../news/presentation/news_list_screen.dart';
import '../../../news/presentation/news_utils.dart';
import 'details_section_visibility.dart';

/// The Algolia news index uses Anime Witcher's own catalog IDs, not MAL IDs,
/// display titles, or another source's identifiers.
class DetailsAnimeNews extends ConsumerWidget {
  const DetailsAnimeNews({super.key, required this.item});

  final MultimediaItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!isAnimeWitcherAccountItem(item)) return const SizedBox.shrink();
    final id = AnimeWitcherSyncIds.animeIdFromUrl(item.url);
    if (id == null) return const SizedBox.shrink();
    final provider = ref.watch(
      itemSourceProvider(animeWitcherNativeProviderId),
    );
    if (provider is! AnimeWitcherNativeProvider) return const SizedBox.shrink();
    return DetailsAnimeNewsSection(
      key: ValueKey((provider, id)),
      animeId: id,
      animeTitle: item.title,
      loadPage: (offset) => provider.getAnimeNewsPage(id, offset: offset),
    );
  }
}

class DetailsAnimeNewsSection extends StatefulWidget {
  const DetailsAnimeNewsSection({
    super.key,
    required this.animeId,
    required this.animeTitle,
    required this.loadPage,
  });

  final String animeId;
  final String animeTitle;
  final Future<ProviderNewsPage> Function(int offset) loadPage;

  @override
  State<DetailsAnimeNewsSection> createState() =>
      _DetailsAnimeNewsSectionState();
}

class _DetailsAnimeNewsSectionState extends State<DetailsAnimeNewsSection> {
  static const _previewLimit = 10;
  final _articleOpener = NewsArticleOpener();

  ScrollPosition? _position;
  ProviderNewsPage? _preview;
  NewsSection? _visibleRail;
  Object? _request;
  int? _failedLookahead;
  bool _checkScheduled = false;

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
      _failedLookahead = null;
      _preview = null;
      _visibleRail = null;
      if (needsListener) _position?.addListener(_scheduleVisibilityCheck);
    }
  }

  @override
  void dispose() {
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

    while (true) {
      ProviderNewsPage page;
      try {
        page = await load(offset);
      } catch (_) {
        if (!mounted || !identical(_request, token)) return;
        // A missing preview rail stays quiet, but failure to finish a
        // visible rail must not pretend that its continuation is exhausted.
        if (articles.isNotEmpty) {
          setState(() => _failedLookahead = offset);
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
      final canContinue = page.hasMore && page.nextOffset > offset;
      // This loop only continues while View All is still hidden. Empty
      // pages or equivalent copies can advance the cursor without republishing.
      if (_preview == null || visibleChanged) {
        setState(() {
          _visibleRail = null;
          _preview = ProviderNewsPage(
            items: articles.values.toList(growable: false),
            nextOffset: page.nextOffset,
            hasMore: canContinue,
          );
        });
      }
      // A full page (or a server continuation hint) is not proof of an
      // eleventh distinct story. Keep the first page visible while checking,
      // then reuse every checked article and its cursor in the full list.
      if (articles.length > _previewLimit || !canContinue) return;
      offset = page.nextOffset;
    }
  }

  void _retryLookahead() {
    final offset = _failedLookahead;
    if (offset == null) return;
    setState(() => _failedLookahead = null);
    unawaited(_loadPreview(offset: offset));
  }

  void _openArticle(NewsItem item) {
    unawaited(_articleOpener.open(context, item));
  }

  void _openList(ProviderNewsPage preview) {
    final load = widget.loadPage;
    final title = widget.animeTitle.trim();
    pushOverTaskbar<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) => NewsListScreen(
          title: title.isEmpty ? 'أخبار الأنمي' : 'أخبار $title',
          initialItems: preview.items,
          initialNextOffset: preview.nextOffset,
          initialHasMore: preview.hasMore,
          refreshReplacesPagination: true,
          loadPage: (offset, _) => load(offset),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    if (preview == null) {
      _scheduleVisibilityCheck();
      // A non-zero anchor is needed for viewport intersection before the API
      // has told us whether there is even a section to show.
      return const SizedBox(width: double.infinity, height: 1);
    }
    if (preview.items.isEmpty) return const SizedBox.shrink();
    final hasOverflow = preview.items.length > _previewLimit;
    // Heading metadata can replace the parent widget without changing any
    // rail input. The View All callback still reads the latest route title.
    final rail = _visibleRail ??= NewsSection(
      title: 'أخبار الأنمي',
      showTitleAccent: false,
      items: hasOverflow
          ? preview.items.take(_previewLimit).toList(growable: false)
          : preview.items,
      onOpen: _openArticle,
      canOpen: (item) => newsArticleUri(item) != null,
      onViewAll: hasOverflow ? () => _openList(preview) : null,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        rail,
        if (_failedLookahead != null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: _retryLookahead,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text(
                'إعادة محاولة تحميل بقية الأخبار',
                textAlign: TextAlign.center,
              ),
            ),
          ),
      ],
    );
  }
}
