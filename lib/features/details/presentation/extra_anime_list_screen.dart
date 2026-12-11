import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/animewitcher_character_models.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/item_provider_resolution.dart';
import '../../../core/router/app_router.dart';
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
      emptyMessage: animeWitcherRelatedEmptyMessage,
      keyPrefix: 'related-all',
      showRelationBadge: true,
      load: (provider) async {
        final page = await provider.getRelatedPage(
          source.url,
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
      emptyMessage: animeWitcherSimilarEmptyMessage,
      keyPrefix: 'similar-all',
      load: (provider) async {
        final page = await provider.getRecommendationsPage(
          source.url,
          includeAll: true,
        );
        return page.items;
      },
    );
  }

  final MultimediaItem source;
  final String title;
  final String emptyMessage;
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

class _ExtraAnimeListScreenState extends ConsumerState<ExtraAnimeListScreen> {
  final List<MultimediaItem> _items = <MultimediaItem>[];
  bool _failed = false;
  bool _loading = true;
  bool _requestPending = false;
  int _generation = 0;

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
    if (oldWidget.source.url != widget.source.url ||
        oldWidget.source.provider != widget.source.provider ||
        oldWidget.keyPrefix != widget.keyPrefix) {
      ++_generation;
      _items.clear();
      _failed = false;
      _loading = true;
      _requestPending = false;
      _scheduleLoad();
    }
  }

  Future<void> _load() async {
    if (!mounted || _requestPending) return;
    final generation = ++_generation;
    final provider = ref.read(itemSourceProvider(widget.source.provider));
    if (provider == null) {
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
      final items = await widget.load(provider);
      if (!mounted || generation != _generation) return;
      setState(() {
        _items
          ..clear()
          ..addAll(items);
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

  MultimediaItem _inheritProvider(MultimediaItem child) {
    final childProvider = child.provider?.trim();
    if (childProvider != null && childProvider.isNotEmpty) return child;
    final parentProvider = widget.source.provider?.trim();
    if (parentProvider == null || parentProvider.isEmpty) return child;
    return child.copyWith(provider: parentProvider);
  }

  @override
  Widget build(BuildContext context) {
    return CatalogPage(
      title: widget.title,
      onBack: () => Navigator.of(context).pop(),
      builder: (context, topInset) => CatalogBody(
        topInset: topInset,
        isLoading: _loading,
        errorMessage: _failed ? 'تعذر تحميل النتائج' : null,
        footer: _failed && _items.isNotEmpty
            ? CatalogFooter.retry
            : CatalogFooter.none,
        footerBuilder: _failed && _items.isNotEmpty
            ? (_, _) => Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'تعذر تحديث النتائج',
                      textAlign: TextAlign.center,
                    ),
                    IconButton(
                      tooltip: 'إعادة محاولة تحديث النتائج',
                      onPressed: _load,
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                  ],
                ),
              )
            : null,
        onRetry: _load,
        emptyMessage: widget.emptyMessage,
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
            onTap: () {
              final target = _inheritProvider(item);
              DetailsRoute($extra: DetailsRouteExtra(item: target))
                  .push<void>(context);
            },
          );
        },
      ),
    );
  }
}
