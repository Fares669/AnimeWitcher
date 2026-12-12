import 'package:flutter/material.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/router/app_router.dart';
import '../../../core/utils/catalog_label.dart';
import '../../../shared/widgets/multimedia_card.dart';

// A pending page changes the grid's footer, not the existing rows. Keep each
// immutable row's card configuration in its own lazy viewport lifetime rather
// than rebuilding its artwork and title subtree or caching the entire day.
class MoreCatalogCard extends StatefulWidget {
  const MoreCatalogCard({
    required super.key,
    required this.scope,
    required this.item,
    required this.index,
    this.timing = MultimediaCardTiming.catalog,
  });

  final String scope;
  final MultimediaItem item;
  final int index;
  final MultimediaCardTiming timing;

  @override
  State<MoreCatalogCard> createState() => _MoreCatalogCardState();
}

class _MoreCatalogCardState extends State<MoreCatalogCard> {
  MultimediaCard? _card;
  (String?, String?, String?, String?, String?)? _artAndRatingInputs;

  @override
  void didUpdateWidget(covariant MoreCatalogCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.item, widget.item) ||
        oldWidget.scope != widget.scope ||
        oldWidget.index != widget.index ||
        oldWidget.timing != widget.timing) {
      _card = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    // Subtypes may override getters, and an episode caption uses wall time.
    if (item.runtimeType != MultimediaItem ||
        item.episodeBadge?.trim().isNotEmpty == true) {
      return _buildCard(item);
    }
    // These are the artwork lookup and rating inputs read by fromItem.
    // syncData can be provider-owned and mutable, even on a plain item.
    final data = item.syncData;
    final inputs = data == null
        ? null
        : (
            data['malId'] ?? data['mal_id'],
            data['englishTitle'],
            data['awMalScore'],
            data['awImdbScore'] ?? data['imdbRate'] ?? data['imdb_rate'],
            data['awScore'],
          );
    if (_card case final card? when _artAndRatingInputs == inputs) return card;
    _artAndRatingInputs = inputs;
    return _card = _buildCard(item);
  }

  MultimediaCard _buildCard(MultimediaItem item) {
    final scope = widget.scope;
    return MultimediaCard.fromItem(
      key: ValueKey('$scope-${item.url}'),
      item: item,
      timing: widget.timing,
      heroTag: heroTagWithId(scope, item, widget.index, dashed: true),
      onTap: () => item.openDetails(context),
    );
  }
}
