import 'package:flutter/material.dart';

import '../../core/services/notification_service.dart';
import '../../core/widgets/m3_feedback_pill.dart';

import '../../core/utils/localized_text.dart';
import '../../core/utils/responsive_breakpoints.dart';
import 'anime_catalog_shimmer.dart';
import 'app_page_header.dart';
import 'catalog_direction.dart';
import 'mouse_drag_refresh_indicator.dart';
import 'multimedia_card.dart';

/// The shell every catalogue page shares: a transparent app bar over a
/// body, with the header inset computed once and handed to the body
/// builder. Content built from [topInset] can never start up behind
/// the header — the mistake this replaces was each page remembering
/// (or forgetting) the offset on its own.
class CatalogPage extends StatelessWidget {
  const CatalogPage({
    super.key,
    required this.title,
    required this.builder,
    this.onBack,
    this.canPop = true,
    this.adaptiveHeader = false,
    this.fitHeaderTitle = false,
    this.background,
  });

  final String title;
  final Widget Function(BuildContext context, double topInset) builder;
  final VoidCallback? onBack;
  final bool canPop;
  final bool adaptiveHeader;

  /// Opt in when a page title should reflow without getting smaller.
  final bool fitHeaderTitle;

  /// Painted behind the body, edge to edge (a page gradient, say).
  final Widget? background;

  @override
  Widget build(BuildContext context) {
    if (fitHeaderTitle) {
      return LayoutBuilder(
        builder: (context, pane) => _buildPage(
          context,
          AppPageAppBar.fittingTitle(
            context,
            title: title,
            paneWidth: pane.maxWidth,
            canPop: canPop,
            onBack: onBack,
          ),
        ),
      );
    }
    final appBar = adaptiveHeader
        ? AppPageAppBar.adaptive(
            context,
            title: title,
            canPop: canPop,
            onBack: onBack,
          )
        : AppPageAppBar(title: title, canPop: canPop, onBack: onBack);
    return _buildPage(context, appBar);
  }

  Widget _buildPage(BuildContext context, AppPageAppBar appBar) {
    // Use the preferred height already measured by the bar, so it and the
    // feed always agree without laying out the accessibility title twice.
    final topInset =
        MediaQuery.paddingOf(context).top + appBar.preferredSize.height;
    final body = builder(context, topInset);
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: appBar,
      body: background == null
          ? body
          : Stack(fit: StackFit.expand, children: [background!, body]),
    );
  }
}

/// The trailing cells a catalogue grid can grow while paging.
enum CatalogFooter { none, loading, retry, continuation }

/// The body of a catalogue page: first-load shimmer, an error with a
/// retry, an empty note, and the poster grid — every state placed
/// below [topInset], the grid itself at the catalogue's standard
/// paddings and delegate unless a page overrides its geometry.
class CatalogBody extends StatelessWidget {
  const CatalogBody({
    super.key,
    required this.topInset,
    required this.itemCount,
    required this.itemBuilder,
    this.isLoading = false,
    this.errorMessage,
    this.errorWidget,
    this.onRetry,
    this.emptyMessage,
    this.emptyWidget,
    this.onRefresh,
    this.scrollController,
    this.footer = CatalogFooter.none,
    this.footerCount,
    this.footerBuilder,
    this.characterTiles = false,
    this.isPortrait = true,
    this.maxCrossAxisExtent,
    this.childAspectRatio,
    this.horizontalPadding,
    this.crossAxisSpacing,
    this.mainAxisSpacing,
    this.crossAxisSpacingFallback,
    this.mainAxisSpacingFallback,
    this.handsetPortraitColumns =
        MultimediaCardLayout.handsetPortraitGridColumns,
    this.bottomPadding = 110,
    this.itemsHaveRepaintBoundaries = false,
  });

  /// Distance from the top of the screen to below the header.
  final double topInset;

  final int itemCount;
  final Widget Function(BuildContext context, int index) itemBuilder;

  /// First load in flight with nothing to show yet: the shimmer grid.
  final bool isLoading;

  /// First-page failure, shown with [onRetry] when there are no items.
  final String? errorMessage;

  /// A page's own error view, replacing the shared one (it is placed
  /// below the inset; give it no top padding of its own).
  final Widget? errorWidget;
  final Future<void> Function()? onRetry;

  /// Shown when there are no items and nothing failed.
  final String? emptyMessage;
  final Widget? emptyWidget;

  /// Pull-to-refresh for the grid and the empty state.
  final Future<void> Function()? onRefresh;

  final ScrollController? scrollController;

  /// Extra cells after the last item while more pages load or fail.
  final CatalogFooter footer;
  final int? footerCount;

  /// Custom footer cell (the index is 0-based within the footer),
  /// taking precedence over [footer]'s built-in cells.
  final Widget Function(BuildContext context, int footerIndex)? footerBuilder;

  /// Character grids: caption-space shimmer and character aspect.
  final bool characterTiles;
  final bool isPortrait;

  /// Grid geometry overrides; null keeps the catalogue standard.
  final double? maxCrossAxisExtent;
  final double? childAspectRatio;
  final double? horizontalPadding;

  /// Precomputed spacings, taking precedence over the fallback-based
  /// catalogue helpers below.
  final double? crossAxisSpacing;
  final double? mainAxisSpacing;
  final double? crossAxisSpacingFallback;
  final double? mainAxisSpacingFallback;
  final int? handsetPortraitColumns;
  final double bottomPadding;

  /// Avoid an extra grid boundary for cells that already isolate their paint.
  final bool itemsHaveRepaintBoundaries;

  @override
  Widget build(BuildContext context) {
    if (isLoading && itemCount == 0) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: AnimeCatalogShimmer(characterCaptionSpace: characterTiles),
      );
    }
    if (errorMessage != null && itemCount == 0) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child:
            errorWidget ??
            _CatalogError(message: errorMessage!, onRetry: onRetry),
      );
    }
    // No empty content declared: the grid itself is the empty state
    // (a page still paging its first results in, say).
    if (itemCount == 0 && (emptyMessage != null || emptyWidget != null)) {
      return _empty(context);
    }

    final isDesktop = context.isDesktop;
    final hPad =
        horizontalPadding ??
        MultimediaCardLayout.catalogGridHorizontalPadding(context);
    final grid = CatalogDirection(
      child: GridView.builder(
        controller: scrollController,
        addRepaintBoundaries: !itemsHaveRepaintBoundaries,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(hPad, topInset + 16, hPad, bottomPadding),
        gridDelegate: ResponsiveBreakpoints.animeGridDelegate(
          context,
          maxCrossAxisExtent: maxCrossAxisExtent ?? (isDesktop ? 240 : 150),
          childAspectRatio:
              childAspectRatio ??
              (characterTiles
                  ? MultimediaCardLayout.characterGridAspectRatio
                  : MultimediaCardLayout.gridAspectRatio(
                      isPortrait: isPortrait,
                      isDesktop: isDesktop,
                    )),
          crossAxisSpacing:
              crossAxisSpacing ??
              MultimediaCardLayout.catalogGridCrossAxisSpacing(
                context,
                fallback: crossAxisSpacingFallback ?? 16,
              ),
          mainAxisSpacing:
              mainAxisSpacing ??
              MultimediaCardLayout.catalogGridMainAxisSpacing(
                context,
                fallback: mainAxisSpacingFallback ?? 16,
              ),
          handsetPortraitCrossAxisCount: handsetPortraitColumns,
          horizontalPadding: hPad,
        ),
        itemCount:
            itemCount +
            switch (footer) {
              CatalogFooter.none => 0,
              CatalogFooter.loading =>
                footerCount ?? AnimeCatalogShimmer.loadMoreCount,
              CatalogFooter.retry ||
              CatalogFooter.continuation => footerCount ?? 1,
            },
        itemBuilder: (context, index) {
          if (index < itemCount) return itemBuilder(context, index);
          final footerIndex = index - itemCount;
          final child =
              footerBuilder?.call(context, footerIndex) ??
              switch (footer) {
                CatalogFooter.loading => AnimePosterShimmer(
                  isPortrait: isPortrait,
                  characterCaptionSpace: characterTiles,
                ),
                CatalogFooter.retry => _CatalogRetryIcon(onRetry: onRetry),
                CatalogFooter.none ||
                CatalogFooter.continuation => const SizedBox.shrink(),
              };
          return itemsHaveRepaintBoundaries
              ? RepaintBoundary(child: child)
              : child;
        },
      ),
    );
    if (onRefresh == null) return grid;
    return MouseDragRefreshIndicator(onRefresh: onRefresh!, child: grid);
  }

  Widget _empty(BuildContext context) {
    final content =
        emptyWidget ??
        (emptyMessage == null ? const SizedBox.shrink() : Text(emptyMessage!));
    if (onRefresh == null) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: Center(child: content),
      );
    }
    return MouseDragRefreshIndicator(
      onRefresh: onRefresh!,
      child: ListView(
        padding: EdgeInsets.only(top: topInset),
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          SizedBox(
            height: MediaQuery.sizeOf(context).height * 0.65,
            child: Center(child: content),
          ),
        ],
      ),
    );
  }
}

/// A centered, localized retry for a failed sliver in a scrolling catalogue.
Widget buildCatalogRetrySliver(
  BuildContext context, {
  required VoidCallback onRetry,
}) => SliverToBoxAdapter(
  child: _CatalogError(
    message: appText(
      context,
      english: 'Could not load content.',
      arabic: 'تعذّر تحميل المحتوى.',
    ),
    onRetry: () async => onRetry(),
  ),
);

/// The standard filled tonal Retry button for catalogue errors.
FilledButton buildCatalogRetryButton(
  BuildContext context,
  VoidCallback onRetry,
) => FilledButton.tonalIcon(
  onPressed: onRetry,
  icon: const Icon(Icons.refresh_rounded),
  label: Text(_retryLabel(context)),
);

/// A failed first page with the shared feedback pill and a persistent Retry.
class _CatalogError extends StatelessWidget {
  const _CatalogError({required this.message, required this.onRetry});

  final String message;
  final Future<void> Function()? onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        primary: false,
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                liveRegion: true,
                child: M3FeedbackPill(
                  message: message,
                  type: ToastType.error,
                  icon: Icons.cloud_off_rounded,
                  blurBackdrop: false,
                ),
              ),
              if (onRetry != null) ...[
                const SizedBox(height: 12),
                buildCatalogRetryButton(context, () => onRetry!()),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// Let the realized cell depend on locale itself; a retained sliver can keep
// the same item-builder delegate across a language switch.
class _CatalogRetryIcon extends StatelessWidget {
  const _CatalogRetryIcon({required this.onRetry});

  final Future<void> Function()? onRetry;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: _retryLabel(context),
    onPressed: onRetry,
    icon: const Icon(Icons.refresh_rounded),
  );
}

String _retryLabel(BuildContext context) =>
    appText(context, english: 'Retry', arabic: 'إعادة المحاولة');
