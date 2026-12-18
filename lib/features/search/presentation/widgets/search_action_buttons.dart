import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:animewitcher/core/utils/localized_text.dart';

import 'search_glass_surface.dart';

import '../../../../shared/widgets/apple_liquid_glass.dart';
import '../../../../shared/widgets/animated_sort_menu_button.dart';

Color _searchActionInk(ColorScheme colors, [Color? tint]) {
  final ink = tint ?? colors.primary;
  // The light theme's gold is for fills. Use its darker accent on cream.
  return colors.brightness == Brightness.light && ink == colors.primary
      ? colors.onPrimaryFixedVariant
      : ink;
}

/// Plain sort + filter controls matching the library header.
/// Layout is always [sort | filter] left-to-right.
class SearchActionButtons extends StatefulWidget {
  const SearchActionButtons({
    super.key,
    required this.sortValue,
    required this.sortItems,
    required this.onSortSelected,
    required this.onFilterPressed,
    required this.sortTooltip,
    required this.filterTooltip,
    required this.sortIcon,
    required this.sortSystemImage,
    this.showSort = true,
    this.isolateSortInk = false,
    this.showFilter = true,
    this.filterCount = 0,
    this.isFilterLoading = false,
    this.filterLoading,
    this.height = SearchGlassSurface.height,
    this.tintColor,
  });

  final String sortValue;
  final List<AppleNativeMenuItem> sortItems;
  final ValueChanged<String> onSortSelected;
  final VoidCallback onFilterPressed;
  final String sortTooltip;
  final String filterTooltip;
  final IconData sortIcon;
  final String sortSystemImage;
  final bool showSort;

  /// Only for a foreground toolbar. In the wide layout the ink belongs
  /// behind the header blur, so moving it forward would change the ripple.
  final bool isolateSortInk;
  final bool showFilter;
  final int filterCount;
  final bool isFilterLoading;
  final ValueListenable<bool>? filterLoading;
  final double height;
  final Color? tintColor;

  /// Visible square tap targets. The search category is picked in the
  /// filter sheet, so hidden actions give their width back to search.
  static double groupWidthForHeight(double height, {int visibleControls = 2}) =>
      height * visibleControls;

  @override
  State<SearchActionButtons> createState() => _SearchActionButtonsState();
}

class _SearchActionButtonsState extends State<SearchActionButtons> {
  @override
  Widget build(BuildContext context) {
    final tint = _searchActionInk(
      Theme.of(context).colorScheme,
      widget.tintColor,
    );
    final height = widget.height;
    final visibleControls =
        (widget.showSort ? 1 : 0) + (widget.showFilter ? 1 : 0);
    final width = SearchActionButtons.groupWidthForHeight(
      height,
      visibleControls: visibleControls,
    );

    Widget sortButton() {
      final button = AnimatedSortMenuButton(
        tooltip: widget.sortTooltip,
        selectedValue: widget.sortValue,
        items: widget.sortItems,
        onSelected: widget.onSortSelected,
        icon: widget.sortIcon,
        systemImage: widget.sortSystemImage,
        tintColor: tint,
        size: height,
      );
      if (!widget.isolateSortInk) return button;
      return RepaintBoundary(
        child: Material(
          type: MaterialType.transparency,
          textStyle: DefaultTextStyle.of(context).style,
          child: button,
        ),
      );
    }

    final loading = widget.filterLoading;
    // Scope the request spinner to its button; the sort control, query
    // field and committed grid have no dependency on option loading.
    Widget filterButton(bool busy) => _ActionIcon(
      tooltip: widget.filterTooltip,
      icon: Icons.tune_rounded,
      color: tint,
      size: height,
      onPressed: busy ? null : widget.onFilterPressed,
      isLoading: busy,
      badgeCount: widget.filterCount,
    );

    // AppBar leading slots impose a 48/56pt minimum height. Keep the slot's
    // horizontal constraint, but loosen only its vertical minimum so the
    // visible controls exactly match the library's 42pt search row.
    return UnconstrainedBox(
      constrainedAxis: Axis.horizontal,
      alignment: Alignment.center,
      child: SizedBox(
        key: const ValueKey('search-action-capsule'),
        width: width,
        height: height,
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (widget.showSort) Expanded(child: sortButton()),
              if (widget.showFilter)
                Expanded(
                  child: loading == null
                      ? filterButton(widget.isFilterLoading)
                      : ValueListenableBuilder<bool>(
                          valueListenable: loading,
                          builder: (_, busy, _) => filterButton(busy),
                        ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ActionIcon extends StatelessWidget {
  const _ActionIcon({
    required this.tooltip,
    required this.icon,
    required this.color,
    required this.size,
    required this.onPressed,
    this.isLoading = false,
    this.badgeCount = 0,
  });

  final String tooltip;
  final IconData icon;
  final Color color;
  final double size;
  final VoidCallback? onPressed;
  final bool isLoading;
  final int badgeCount;

  @override
  Widget build(BuildContext context) {
    final showBadge = badgeCount > 0 && !isLoading;

    return Tooltip(
      message: tooltip,
      excludeFromSemantics: true,
      child: Semantics(
        excludeSemantics: true,
        button: true,
        enabled: onPressed != null,
        label: tooltip,
        value: isLoading
            ? appText(
                context,
                english: 'Loading filters',
                arabic: 'جارٍ تحميل الفلاتر',
              )
            : showBadge
            ? appText(
                context,
                english:
                    '$badgeCount active ${badgeCount == 1 ? 'filter' : 'filters'}',
                arabic: 'عدد الفلاتر المفعّلة: $badgeCount',
              )
            : null,
        onTap: onPressed,
        child: AbsorbPointer(
          absorbing: isLoading,
          child: InkWell(
            // Keep the whole square, including RTL AppBar corners, tappable.
            // InkWell also exposes Tab/Enter activation and visible focus.
            borderRadius: BorderRadius.circular(size / 2),
            excludeFromSemantics: true,
            onTap: onPressed,
            // Keep the node focusable when the real tap is disabled. The
            // absorber blocks pointer input; Enter still has no tap action.
            onTapDown: isLoading ? (_) {} : null,
            splashFactory: isLoading ? NoSplash.splashFactory : null,
            highlightColor: isLoading ? Colors.transparent : null,
            child: SizedBox(
              width: size,
              height: size,
              child: Center(
                child: isLoading
                    ? SizedBox.square(
                        dimension: 18,
                        // The live ring is the only changing paint while
                        // options load or the modal is above Search.
                        child: RepaintBoundary(
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: color,
                          ),
                        ),
                      )
                    : Stack(
                        clipBehavior: Clip.none,
                        alignment: Alignment.center,
                        children: [
                          Icon(icon, size: 22, color: color),
                          if (showBadge)
                            Positioned(
                              right: -6,
                              top: -6,
                              child: SearchFilterBadge(count: badgeCount),
                            ),
                        ],
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class SearchFilterBadge extends StatelessWidget {
  const SearchFilterBadge({super.key, required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      label: '$count',
      child: Container(
        width: 18,
        height: 18,
        alignment: Alignment.center,
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          color: colors.primary,
          shape: BoxShape.circle,
          border: Border.all(
            color: colors.onPrimary.withValues(alpha: 0.72),
            width: 1.5,
          ),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            count > 99 ? '99+' : '$count',
            style: TextStyle(
              color: colors.onPrimary,
              fontSize: 10,
              fontWeight: FontWeight.w800,
              height: 1,
            ),
          ),
        ),
      ),
    );
  }
}

/// Keeps cancellation reachable even when a submitted search is still busy.
/// The progress ring occupies the same trailing slot as the clear action.
class SearchFieldClearButton extends StatelessWidget {
  const SearchFieldClearButton({
    super.key,
    required this.focusNode,
    required this.searching,
    required this.onPressed,
  });

  final FocusNode focusNode;
  final bool searching;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    // Expose the busy state on the same accessible action. The visual
    // indicator must not create another stop or hide the clear command.
    final button = MergeSemantics(
      child: Semantics(
        liveRegion: searching,
        value: searching
            ? appText(context, english: 'Searching', arabic: 'جارٍ البحث')
            : null,
        child: IconButton(
          focusNode: focusNode,
          tooltip: appText(context, english: 'Clear', arabic: 'مسح'),
          icon: const Icon(Icons.close_rounded, size: 18),
          onPressed: onPressed,
        ),
      ),
    );
    if (!searching) return button;
    return Stack(
      alignment: Alignment.center,
      children: [
        ExcludeSemantics(
          child: IgnorePointer(
            child: SizedBox.square(
              dimension: 26,
              child: CircularProgressIndicator(
                strokeWidth: 1.5,
                color: _searchActionInk(Theme.of(context).colorScheme),
              ),
            ),
          ),
        ),
        button,
      ],
    );
  }
}
