import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/animewitcher_character_models.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/item_provider_resolution.dart';
import '../../../core/router/app_router.dart';
import '../../../core/utils/catalog_request_window.dart';
import '../../../core/utils/franchise_works.dart';
import '../../../core/utils/localized_text.dart';
import '../../../shared/widgets/catalog_page.dart';
import '../../../shared/widgets/multimedia_card.dart';
import 'widgets/details_poster_grid.dart';

typedef ExtraAnimeListLoader = Future<List<MultimediaItem>> Function(
  AnimeWitcherProvider provider,
);

class ExtraAnimeListScreen extends ConsumerStatefulWidget {
  const ExtraAnimeListScreen({
    super.key,
    required this.source,
    required this.title,
    required this.emptyMessage,
    this.englishTitle,
    this.englishEmptyMessage,
    required this.keyPrefix,
    required this.load,
    this.showRelationBadge = false,
  });

  factory ExtraAnimeListScreen.related({
    Key? key,
    required MultimediaItem source,
  }) {
    return ExtraAnimeListScreen(
      key: key,
      source: source,
      title: animeWitcherRelatedTabLabel,
      englishTitle: 'Related works',
      englishEmptyMessage: 'No related works.',
      emptyMessage: animeWitcherRelatedEmptyMessage,
      keyPrefix: 'related-all',
      showRelationBadge: true,
      load: (provider) async {
        final page = await provider.getRelatedPage(
          source.url.trim(),
          includeAll: true,
        );
        return page.items;
      },
    );
  }

  factory ExtraAnimeListScreen.similar({
    Key? key,
    required MultimediaItem source,
  }) {
    return ExtraAnimeListScreen(
      key: key,
      source: source,
      title: animeWitcherSimilarTabLabel,
      englishTitle: 'Similar anime',
      englishEmptyMessage: 'No similar anime found.',
      emptyMessage: animeWitcherSimilarEmptyMessage,
      keyPrefix: 'similar-all',
      load: (provider) async {
        final page = await provider.getRecommendationsPage(
          source.url.trim(),
          includeAll: true,
        );
        return page.items;
      },
    );
  }

  final MultimediaItem source;
  final String title;
  final String emptyMessage;
  final String? englishTitle;
  final String? englishEmptyMessage;
  final String keyPrefix;
  final ExtraAnimeListLoader load;
  final bool showRelationBadge;

  @override
  ConsumerState<ExtraAnimeListScreen> createState() =>
      _ExtraAnimeListScreenState();
}

class RelatedAnimeScreen extends StatelessWidget {
  const RelatedAnimeScreen({super.key, required this.source});

  final MultimediaItem source;

  @override
  Widget build(BuildContext context) {
    return ExtraAnimeListScreen.related(source: source);
  }
}

class SimilarAnimeScreen extends StatelessWidget {
  const SimilarAnimeScreen({super.key, required this.source});

  final MultimediaItem source;

  @override
  Widget build(BuildContext context) {
    return ExtraAnimeListScreen.similar(source: source);
  }
}

/// Reuses the full ordered snapshot that produced the Details preview. More
/// does not fetch another page or recompute where the current work belongs.
class FranchiseWorksScreen extends StatefulWidget {
  const FranchiseWorksScreen({
    super.key,
    required this.current,
    required this.works,
  });

  final MultimediaItem current;
  final List<MultimediaItem> works;

  @override
  State<FranchiseWorksScreen> createState() => _FranchiseWorksScreenState();
}

class _FranchiseWorksScreenState extends State<FranchiseWorksScreen> {
  bool _opening = false;

  Future<void> _open(MultimediaItem item) async {
    if (_opening || ModalRoute.of(context)?.isCurrent == false) return;
    final ownProvider = item.provider?.trim() ?? '';
    final provider = franchiseProviderId(
      ownProvider.isEmpty ? widget.current.provider : ownProvider,
    );
    _opening = true;
    try {
      final url = item.url.trim();
      final target = url == item.url && provider == item.provider
          ? item
          : item.copyWith(url: url, provider: provider);
      await target.openDetails(context);
    } finally {
      _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final currentId = franchiseWorkId(widget.current);
    return CatalogPage(
      title: appText(
        context,
        english: 'Related works',
        arabic: animeWitcherRelatedTabLabel,
      ),
      adaptiveHeader: true,
      onBack: () => Navigator.of(context).pop(),
      builder: (context, topInset) => CatalogBody(
        topInset: topInset,
        itemsHaveRepaintBoundaries: true,
        crossAxisSpacingFallback: detailsExtraTabCrossAxisSpacing,
        mainAxisSpacingFallback: detailsExtraTabMainAxisSpacing,
        itemCount: widget.works.length,
        itemBuilder: (context, index) {
          final item = widget.works[index];
          final id = franchiseWorkId(
            item,
            fallbackProvider: widget.current.provider,
          );
          return MultimediaCard.fromItem(
            key: ValueKey(('franchise-all', id)),
            item: item,
            heroTag: heroTagWithUrl('franchise-all', item, index),
            showRelationBadge: true,
            isCurrentWork: id != null && id == currentId,
            onTap: () => unawaited(_open(item)),
          );
        },
      ),
    );
  }
}

class _ExtraAnimeListScreenState extends ConsumerState<ExtraAnimeListScreen> {
  final List<MultimediaItem> _items = <MultimediaItem>[];
  bool _failed = false;
  bool _loading = true;
  bool _requestPending = false;
  int _generation = 0;
  bool _openingTitle = false;
  final _pageWindow = CatalogRequestWindow();
  ({String id, String name})? _loadedProvider;

  @override
  void initState() {
    super.initState();
    _scheduleLoad();
  }

  void _scheduleLoad() {
    final generation = _generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && generation == _generation) unawaited(_load());
    });
  }

  @override
  void didUpdateWidget(covariant ExtraAnimeListScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source.url.trim() != widget.source.url.trim() ||
        oldWidget.source.provider?.trim() != widget.source.provider?.trim() ||
        oldWidget.keyPrefix != widget.keyPrefix) {
      _resetSource();
    }
  }

  void _resetSource() {
    ++_generation;
    _pageWindow.cancel();
    _items.clear();
    _loadedProvider = null;
    _failed = false;
    _loading = true;
    _requestPending = false;
    _scheduleLoad();
  }

  @override
  void dispose() {
    _pageWindow.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (!mounted || _requestPending) return;
    final generation = ++_generation;
    final provider = ref.read(itemSourceProvider(widget.source.provider));
    if (provider == null || widget.source.url.trim().isEmpty) {
      setState(() {
        _failed = true;
        _loading = false;
      });
      return;
    }
    setState(() {
      _requestPending = true;
      _loading = true;
      _failed = false;
    });
    try {
      final items = await _pageWindow.run(() => widget.load(provider));
      if (!mounted || generation != _generation) return;
      final package = provider.packageName.trim();
      final catalogue = (
        id: package.isNotEmpty ? package : provider.name.trim(),
        name: provider.name.trim(),
      );

      // The list is a set of navigable works, not raw search records. Keep
      // distinct provider identities and the first credit of a repeated URL.
      final seen = <(String, String)>{(catalogue.id, widget.source.url.trim())};
      final unique = <MultimediaItem>[
        for (final item in items)
          if (item.url.trim().isNotEmpty &&
              seen.add((_recordProvider(item, catalogue), item.url.trim())))
            item,
      ];
      setState(() {
        _loadedProvider = catalogue;
        _items
          ..clear()
          ..addAll(unique);
        _loading = false;
        _requestPending = false;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _requestPending = false;
        _failed = true;
      });
    }
  }

  // itemSourceProvider accepts both the display name and the package ID.
  // The typed details route, however, recognizes resume metadata by ID.
  static String _recordProvider(
    MultimediaItem item,
    ({String id, String name}) catalogue,
  ) {
    final provider = item.provider?.trim() ?? '';
    return provider.isEmpty || provider == catalogue.name
        ? catalogue.id
        : provider;
  }

  Future<void> _open(MultimediaItem item) async {
    if (_openingTitle || ModalRoute.of(context)?.isCurrent == false) return;
    final catalogue = _loadedProvider;
    if (catalogue == null) return;
    _openingTitle = true;
    final provider = _recordProvider(item, catalogue);
    final url = item.url.trim();
    final target = url == item.url && provider == item.provider
        ? item
        : item.copyWith(url: url, provider: provider);
    try {
      await target.openDetails(context);
    } finally {
      _openingTitle = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(itemSourceProvider(widget.source.provider), (previous, next) {
      // Rotation of a resolved instance invalidates even a matching package
      // ID. Changing an unrelated active catalogue does not affect a pin.
      if (!identical(previous, next)) setState(_resetSource);
    });
    return CatalogPage(
      title: appText(
        context,
        english: widget.englishTitle ?? widget.title,
        arabic: widget.title,
      ),
      adaptiveHeader: true,
      onBack: () => Navigator.of(context).pop(),
      builder: (context, topInset) => CatalogBody(
        topInset: topInset,
        isLoading: _loading,
        errorMessage: _failed
            ? appText(
                context,
                english: 'Could not load results',
                arabic: 'تعذر تحميل النتائج',
              )
            : null,
        footer: _failed && _items.isNotEmpty
            ? CatalogFooter.retry
            : CatalogFooter.none,
        footerBuilder: _failed && _items.isNotEmpty
            ? (_, _) => Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        appText(
                          context,
                          english: 'Could not refresh results',
                          arabic: 'تعذر تحديث النتائج',
                        ),
                        textAlign: TextAlign.center,
                        overflow: TextOverflow.ellipsis,
                        maxLines: 3,
                      ),
                    ),
                    IconButton(
                      tooltip: appText(
                        context,
                        english: 'Retry refreshing results',
                        arabic: 'إعادة محاولة تحديث النتائج',
                      ),
                      onPressed: _load,
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                  ],
                ),
              )
            : null,
        onRetry: _load,
        emptyMessage: appText(
          context,
          english: widget.englishEmptyMessage ?? widget.emptyMessage,
          arabic: widget.emptyMessage,
        ),
        onRefresh: _load,
        crossAxisSpacingFallback: detailsExtraTabCrossAxisSpacing,
        mainAxisSpacingFallback: detailsExtraTabMainAxisSpacing,
        itemCount: _items.length,
        itemBuilder: (context, index) {
          final item = _items[index];
          return MultimediaCard.fromItem(
            key: ValueKey('${widget.keyPrefix}-$index'),
            item: item,
            heroTag: heroTagWithUrl(widget.keyPrefix, item, index),
            showRelationBadge: widget.showRelationBadge,
            onTap: () => unawaited(_open(item)),
          );
        },
      ),
    );
  }
}
