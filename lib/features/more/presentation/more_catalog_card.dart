import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/router/app_router.dart';
import '../../../core/utils/artwork_quality.dart';
import '../../../core/utils/catalog_label.dart';
import '../../../core/utils/responsive_breakpoints.dart';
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
    this.cardKey,
    this.timing = MultimediaCardTiming.catalog,
  });

  final String scope;
  final MultimediaItem item;
  final int index;
  final Key? cardKey;
  final MultimediaCardTiming timing;

  static final _plainSyncMap = <String, String>{}.runtimeType;
  static final _constantSyncMap = (const <String, String>{}).runtimeType;

  /// Other implementations may supply virtual getters or stateful maps.
  /// Ranking retains only the ordinary, fixed-input catalogue rows; all
  /// other items preserve its direct card-construction path.
  static bool canRetainRankingItem(MultimediaItem item) {
    if (item.runtimeType != MultimediaItem ||
        item.episodeBadge?.trim().isNotEmpty == true) {
      return false;
    }
    final data = item.syncData;
    return data == null ||
        data.runtimeType == _plainSyncMap ||
        data.runtimeType == _constantSyncMap;
  }

  @override
  State<MoreCatalogCard> createState() => _MoreCatalogCardState();
}

class _MoreCatalogCardState extends State<MoreCatalogCard> {
  MultimediaCard? _card;
  Object? _cardInputs;

  @override
  void didUpdateWidget(covariant MoreCatalogCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.item, widget.item) ||
        oldWidget.scope != widget.scope ||
        oldWidget.index != widget.index ||
        oldWidget.cardKey != widget.cardKey ||
        oldWidget.timing != widget.timing) {
      _card = null;
      _cardInputs = null;
    }
  }

  ProviderContainer? _container() {
    // NativeDetailsWarmup reads this owner without listening. An unchanged
    // item must not keep a card configured for a retired provider scope.
    try {
      return ProviderScope.containerOf(context, listen: false);
    } on StateError {
      return null;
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
    // Plain items keep their raw syncData identity, but that map can still
    // be enriched in place. Preserve both title keys, all rating/artwork
    // inputs and native manga preview eligibility, as well as environment
    // inputs used by the card itself. Inherited theme, locale and MediaQuery
    // changes continue to rebuild the card directly.
    final data = item.syncData;
    final inputs = (
      data?['malId'] ?? data?['mal_id'],
      data?['englishTitle'],
      data?['awEnglishTitle'],
      data?['awMalScore'],
      data?['awImdbScore'] ?? data?['imdbRate'] ?? data?['imdb_rate'],
      data?['awScore'],
      data?['mangaId'],
      artworkUsesLowRamAndroid,
      defaultTargetPlatform,
      ResponsiveBreakpoints.isDesktopPlatform(),
      _container(),
    );
    if (_card case final card? when _cardInputs == inputs) return card;
    _cardInputs = inputs;
    return _card = _buildCard(item);
  }

  MultimediaCard _buildCard(MultimediaItem item) {
    final scope = widget.scope;
    return MultimediaCard.fromItem(
      key: widget.cardKey ?? ValueKey('$scope-${item.url}'),
      item: item,
      timing: widget.timing,
      heroTag: heroTagWithId(scope, item, widget.index, dashed: true),
      onTap: () => item.openDetails(context),
    );
  }
}
