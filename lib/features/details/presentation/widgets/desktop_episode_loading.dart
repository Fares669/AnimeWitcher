import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;

import '../../../../l10n/generated/app_localizations.dart';
import 'episode_card.dart';
import 'episode_view_mode.dart';

/// The desktop catalogue and its placeholder use the same tracks.
abstract final class DesktopEpisodeGeometry {
  static const spacing = 16.0;
  static const railCardWidth = 300.0;
  static const railExtent = railCardWidth + spacing;
  static const railPadding = EdgeInsets.only(right: spacing);

  // On wide lists keep each button near its caption without reducing the
  // whole-row hit area. Larger text gets proportionally more space.
  static double listContentWidth(BuildContext context) =>
      480.0 *
      (MediaQuery.textScalerOf(context).scale(13) / 13).clamp(
        1.0,
        double.infinity,
      );

  static int crossAxisCount(EpisodeViewMode mode, double width) =>
      mode == EpisodeViewMode.grid && width.isFinite
      ? (width / 330).ceil().clamp(1, 6)
      : 1;

  static EdgeInsets gridCardPadding(int index, int columns) => EdgeInsets.only(
    left: index == 0 ? 0 : spacing / 2,
    right: index == columns - 1 ? 0 : spacing / 2,
  );
}

const _rowsKey = ValueKey<String>('details-episode-loading-rows');
const _cardBudget = 10;

/// An inert desktop loading catalogue which follows the live layout toggle.
class DesktopEpisodeLoading extends ConsumerWidget {
  const DesktopEpisodeLoading({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(episodeViewModeProvider);
    final maxContentWidth = mode == EpisodeViewMode.list
        ? DesktopEpisodeGeometry.listContentWidth(context)
        : null;
    return Semantics(
      container: true,
      liveRegion: true,
      excludeSemantics: true,
      label: AppLocalizations.of(context)!.loading,
      child: switch (mode) {
        EpisodeViewMode.list => Column(
          key: _rowsKey,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: DesktopEpisodeGeometry.spacing,
          children: [
            for (var index = 0; index < _cardBudget; index++)
              EpisodeLoadingRow(index: index, maxContentWidth: maxContentWidth),
          ],
        ),
        EpisodeViewMode.rail => const _DesktopLoadingRail(),
        EpisodeViewMode.grid => const _DesktopLoadingGrid(),
      },
    );
  }
}

class _DesktopLoadingRail extends StatelessWidget {
  const _DesktopLoadingRail();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: _rowsKey,
      height: EpisodeCard.railHeight(
        context,
        width: DesktopEpisodeGeometry.railCardWidth,
      ),
      child: LayoutBuilder(
        builder: (_, constraints) {
          // Loading is inert: no snap controller and no shimmer tickers for
          // offscreen cards. The visible tracks still line up with PagedRail.
          final width = constraints.hasBoundedWidth
              ? constraints.maxWidth
              : MediaQuery.sizeOf(context).width;
          final visibleCount = (width / DesktopEpisodeGeometry.railExtent)
              .ceil();
          return ListView.builder(
            primary: false,
            physics: const NeverScrollableScrollPhysics(),
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.zero,
            scrollCacheExtent: const ScrollCacheExtent.pixels(0),
            itemExtent: DesktopEpisodeGeometry.railExtent,
            itemCount: visibleCount,
            itemBuilder: (_, index) => Padding(
              padding: DesktopEpisodeGeometry.railPadding,
              child: EpisodeLoadingRow(index: index, vertical: true),
            ),
          );
        },
      ),
    );
  }
}

class _DesktopLoadingGrid extends StatelessWidget {
  const _DesktopLoadingGrid();

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (_, constraints) {
        final columns = DesktopEpisodeGeometry.crossAxisCount(
          EpisodeViewMode.grid,
          constraints.maxWidth,
        );
        // Use whole rows rather than ending the placeholders with odd holes.
        final rows = (_cardBudget / columns).ceil();
        return Column(
          key: _rowsKey,
          spacing: DesktopEpisodeGeometry.spacing,
          children: [
            for (var row = 0; row < rows; row++)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var index = 0; index < columns; index++)
                    Expanded(
                      child: Padding(
                        padding: DesktopEpisodeGeometry.gridCardPadding(
                          index,
                          columns,
                        ),
                        child: EpisodeLoadingRow(
                          index: row * columns + index,
                          vertical: true,
                        ),
                      ),
                    ),
                ],
              ),
          ],
        );
      },
    );
  }
}
