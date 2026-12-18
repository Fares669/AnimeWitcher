import 'package:flutter/material.dart';
import 'package:animewitcher/core/utils/localized_text.dart';

import '../../../../core/account/animewitcher_character_models.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/utils/responsive_breakpoints.dart';
import '../../../../core/utils/franchise_works.dart';
import '../../../../shared/widgets/cards_wrapper.dart';
import '../../../../shared/widgets/embedded_poster_grid.dart';
import '../../../../shared/widgets/multimedia_card.dart';

const int detailsExtraTabGridColumns = 3;
const double detailsExtraTabCrossAxisSpacing =
    embeddedPosterGridCrossAxisSpacing;
const double detailsExtraTabMainAxisSpacing = embeddedPosterGridMainAxisSpacing;

/// How many cards the grid lays across its actual [width], which can
/// differ from the window width. Keep height measurement in step with
/// [ResponsiveBreakpoints.animeGridDelegate].
int detailsExtraTabRenderedColumns(BuildContext context, double width) {
  if (ResponsiveBreakpoints.isDesktopLandscape(context)) {
    return ResponsiveBreakpoints.desktopLandscapeColumnsForViewport(context);
  }
  if (ResponsiveBreakpoints.isHandsetLandscape(context)) {
    return ResponsiveBreakpoints.handsetLandscapeAnimeColumns;
  }
  if (ResponsiveBreakpoints.isHandset(context)) {
    return MultimediaCardLayout.handsetPortraitGridColumns;
  }

  // SliverGridDelegateWithMaxCrossAxisExtent's own arithmetic.
  final spacing = MultimediaCardLayout.catalogGridCrossAxisSpacing(
    context,
    fallback: detailsExtraTabCrossAxisSpacing,
  );
  final maxExtent = context.isDesktop ? 240.0 : 150.0;
  if (width <= 0) return 1;
  return (width / (maxExtent + spacing)).ceil().clamp(1, 40);
}

/// Height of two poster-card rows in the extra-tabs body.
double detailsExtraTabBodyHeight(
  BuildContext context,
  double width, {

  /// How many rows of cards to leave room for.
  ///
  /// Two is the most any of these tabs shows, but a title with five similar
  /// anime fills one — and reserving the second regardless left half a
  /// screen of nothing under it, with everything below pushed off the page.
  int rows = 2,
}) {
  final isDesktop = context.isDesktop;
  final columns = detailsExtraTabRenderedColumns(context, width);
  final crossSpacing = MultimediaCardLayout.catalogGridCrossAxisSpacing(
    context,
    fallback: detailsExtraTabCrossAxisSpacing,
  );
  final mainSpacing = MultimediaCardLayout.catalogGridMainAxisSpacing(
    context,
    fallback: detailsExtraTabMainAxisSpacing,
  );
  final childWidth = (width - crossSpacing * (columns - 1)) / columns;
  final childHeight =
      childWidth /
      MultimediaCardLayout.gridAspectRatio(
        isPortrait: true,
        isDesktop: isDesktop,
      );
  final rowCount = rows.clamp(1, 2);
  return childHeight * rowCount + (rowCount > 1 ? mainSpacing : 0);
}

class ExtraTabGridPreview {
  const ExtraTabGridPreview({required this.items, required this.showMore});

  final List<MultimediaItem> items;
  final bool showMore;
}

/// Caps similar/related extra-tab grids at 6 slots: 5 posters + المزيد
/// when there are more than 6 works.
ExtraTabGridPreview extraTabGridPreview(
  List<MultimediaItem> items, {
  required bool hasMore,
}) {
  final showMore = hasMore || items.length > animeWitcherExtraTabPreviewSlots;
  if (!showMore) {
    return ExtraTabGridPreview(items: items, showMore: false);
  }
  return ExtraTabGridPreview(
    items: items
        .take(animeWitcherExtraTabPreviewItemsWhenMore)
        .toList(growable: false),
    showMore: true,
  );
}

/// Show the nearest two works on each side when the collection needs More.
/// At either end there are no placeholders and no backfilling from the far
/// side. A complete grid of six works or fewer remains fully visible.
ExtraTabGridPreview franchiseGridPreview(
  List<MultimediaItem> items,
  MultimediaItem current, {
  required bool hasMore,
}) {
  if (!hasMore && items.length <= animeWitcherExtraTabPreviewSlots) {
    return ExtraTabGridPreview(items: items, showMore: false);
  }
  final currentId = franchiseWorkId(current);
  final index = currentId == null
      ? -1
      : items.indexWhere(
          (item) =>
              franchiseWorkId(item, fallbackProvider: current.provider) ==
              currentId,
        );
  if (index < 0) return extraTabGridPreview(items, hasMore: hasMore);
  final start = (index - 2).clamp(0, items.length);
  final end = (index + 3).clamp(0, items.length);
  return ExtraTabGridPreview(items: items.sublist(start, end), showMore: true);
}

class DetailsPosterGrid extends StatelessWidget {
  const DetailsPosterGrid({
    super.key,
    required this.items,
    required this.onItemTap,
    this.showRelationBadge = false,
    this.hasMore = false,
    this.onShowMore,
    this.keyPrefix = 'details-poster-grid',
    this.currentWork,
  });

  final List<MultimediaItem> items;
  final void Function(MultimediaItem) onItemTap;
  final bool showRelationBadge;
  final bool hasMore;
  final VoidCallback? onShowMore;
  final String keyPrefix;
  final MultimediaItem? currentWork;

  @override
  Widget build(BuildContext context) {
    final extra = hasMore && onShowMore != null ? 1 : 0;
    final current = currentWork;
    final currentId = current == null ? null : franchiseWorkId(current);
    return buildEmbeddedPosterGrid(
      context,
      key: ValueKey('$keyPrefix-grid'),
      itemCount: items.length + extra,
      itemBuilder: (context, index) {
        if (index >= items.length) {
          return DetailsShowMoreTile(
            key: ValueKey('$keyPrefix-more'),
            onTap: onShowMore!,
          );
        }
        final item = items[index];
        final workId = current == null
            ? null
            : franchiseWorkId(item, fallbackProvider: current.provider);
        return MultimediaCard.fromItem(
          key: workId == null
              ? ValueKey('$keyPrefix-$index')
              : ValueKey((keyPrefix, workId)),
          item: item,
          heroTag: heroTagWithUrl(keyPrefix, item, index),
          showRelationBadge: showRelationBadge,
          isCurrentWork: workId != null && workId == currentId,
          onTap: () => onItemTap(item),
        );
      },
    );
  }
}

class DetailsShowMoreTile extends StatelessWidget {
  const DetailsShowMoreTile({
    super.key,
    required this.onTap,
    this.compact = false,
  });

  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return CardsWrapper(
      onTap: onTap,
      borderRadius: BorderRadius.circular(MultimediaCardLayout.posterRadius),
      child: SizedBox.expand(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(
              MultimediaCardLayout.posterRadius,
            ),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.more_horiz_rounded,
                size: compact ? 28 : 36,
                color: colors.primary,
              ),
              const SizedBox(height: 8),
              Text(
                appText(
                  context,
                  english: 'Show more',
                  arabic: animeWitcherShowMoreLabel,
                ),
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
